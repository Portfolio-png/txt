import 'dart:convert';

import 'package:core_erp/core/database/local_database_helper.dart';
import 'package:core_erp/core/database/sync_metadata_store.dart';
import 'package:core_erp/core/services/socket_service.dart';
import 'package:core_erp/core/sync/delta_sync_engine.dart';
import 'package:core_erp/core/sync/replica_catch_up.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// How a replica comes up to date (stage 2e, step 5).
//
// The replica's whole promise is that a second launch costs almost nothing.
// It did not keep it: a full copy recorded no head and live changes carried no
// changelog id, so the cursor never left 0 and every launch downloaded every
// list again (B41). These pin the cursor at every way into the replica.

Future<Database> _openReplica() async {
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
  for (final statement in LocalDatabaseHelper.schemaStatements) {
    await db.execute(statement);
  }
  return db;
}

Map<String, dynamic> _item(int id, String name) => <String, dynamic>{
      'id': id,
      'name': name,
      'variationTree': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': id * 10,
          'kind': 'property',
          'name': 'Finish',
          'children': <Map<String, dynamic>>[
            <String, dynamic>{'id': id * 10 + 1, 'kind': 'value', 'name': 'Zinc', 'children': <dynamic>[]},
          ],
        },
      ],
    };

class _Server {
  final List<String> calls = <String>[];
  final Map<String, List<Map<String, dynamic>>> lists = <String, List<Map<String, dynamic>>>{};
  final Map<String, Map<String, dynamic>> records = <String, Map<String, dynamic>>{};
  final List<TableChange> log = <TableChange>[];
  final Set<String> failingLists = <String>{};
  int oldest = 0;
  int pageSize = 1000;
  bool hasBootstrap = true;
  Set<String> bootstrapMissing = <String>{};

  int get head => log.isEmpty ? 0 : log.last.changelogId;

  Future<Map<String, dynamic>?> fetchRecord(String table, Object key) async {
    calls.add('record $table/$key');
    return records['$table/$key'];
  }

  Future<List<Map<String, dynamic>>> fetchList(String table) async {
    calls.add('list $table');
    if (failingLists.contains(table)) throw StateError('down');
    return lists[table] ?? const <Map<String, dynamic>>[];
  }

  Future<ChangesPage> fetchChangesPage(int since) async {
    calls.add('changes $since');
    final after = log.where((c) => c.changelogId > since).toList();
    final page = after.take(pageSize).toList();
    return ChangesPage(
      changes: page,
      hasMore: after.length > page.length,
      oldestAvailable: oldest > 0 ? oldest : (log.isEmpty ? 0 : log.first.changelogId),
      head: head,
    );
  }

  Future<ReplicaBootstrap?> fetchBootstrap() async {
    calls.add('bootstrap');
    if (!hasBootstrap) return null;
    return ReplicaBootstrap(
      head: head,
      lists: <String, List<Map<String, dynamic>>>{
        for (final entry in lists.entries)
          if (!bootstrapMissing.contains(entry.key)) entry.key: entry.value,
      },
      missing: bootstrapMissing,
    );
  }

  /// Tables this server has no list for: an older server, asked by a newer app.
  final Set<String> unserved = <String>{};

  /// Runs while the named lists are being read — a write landing mid-read.
  void Function()? duringTablesRead;

  Future<ReplicaBootstrap?> fetchTables(Set<String> tables) async {
    calls.add('bootstrap ${(tables.toList()..sort()).join(',')}');
    if (!hasBootstrap) return null;
    final answer = ReplicaBootstrap(
      head: head,
      lists: <String, List<Map<String, dynamic>>>{
        for (final table in tables)
          if (!unserved.contains(table) && !bootstrapMissing.contains(table))
            table: List<Map<String, dynamic>>.of(lists[table] ?? const <Map<String, dynamic>>[]),
      },
      missing: bootstrapMissing.intersection(tables),
      unknown: unserved.intersection(tables),
    );
    duringTablesRead?.call();
    return answer;
  }
}

void main() {
  late Database db;
  late _Server server;
  late DeltaSyncEngine engine;
  late SyncMetadataStore cursor;

  ReplicaCatchUp catchUp({bool bootstrap = true}) => ReplicaCatchUp(
        engine: engine,
        cursor: cursor,
        fetchChangesPage: server.fetchChangesPage,
        fetchBootstrap: bootstrap ? server.fetchBootstrap : null,
        fetchTables: bootstrap ? server.fetchTables : null,
        listTables: const <String>['items', 'vendors'],
      );

  setUp(() async {
    db = await _openReplica();
    server = _Server()
      ..lists['items'] = <Map<String, dynamic>>[_item(1, 'Patti'), _item(2, 'Bracket')]
      ..lists['vendors'] = <Map<String, dynamic>>[<String, dynamic>{'id': 7, 'name': 'Steel Co'}]
      ..log.addAll(<TableChange>[
        const TableChange(table: 'items', recordId: 1, action: 'INSERT', changelogId: 40),
        const TableChange(table: 'items', recordId: 2, action: 'INSERT', changelogId: 41),
      ]);
    engine = DeltaSyncEngine(database: db, fetchRecord: server.fetchRecord, fetchList: server.fetchList);
    cursor = SyncMetadataStore(db);
  });

  tearDown(() => db.close());

  test('a cold replica is one bootstrap request, and remembers where it is', () async {
    final result = await catchUp().run();

    expect(result.hydrated, isTrue);
    expect(server.calls, <String>['bootstrap'], reason: 'one request, not one per list');
    expect(await cursor.lastChangelogId(), 41, reason: 'the head it is a copy as of (B41)');
    expect((await db.query('local_items')).length, 2);
    expect((await db.query('local_vendors')).length, 1);
  });

  test('the second launch replays from the head instead of copying again', () async {
    await catchUp().run();
    server.calls.clear();

    final result = await catchUp().run();
    expect(result.hydrated, isFalse);
    expect(server.calls, <String>['changes 41'], reason: 'nothing changed, so one small request');
  });

  test('a first fill mirrors the item variation nodes (B40)', () async {
    await catchUp().run();
    final nodes = await db.query('local_item_variation_nodes', orderBy: 'id');
    expect(nodes.map((n) => n['id']), <Object?>[10, 11, 20, 21]);
    expect(nodes.firstWhere((n) => n['id'] == 21)['item_id'], 2);
  });

  test('without a bootstrap, the head is taken before the lists', () async {
    server.hasBootstrap = false;
    await catchUp(bootstrap: false).run();

    expect(server.calls.first, startsWith('changes '), reason: 'the head is asked for first');
    expect(server.calls.where((c) => c.startsWith('list ')).toSet(), <String>{'list items', 'list vendors'});
    expect(await cursor.lastChangelogId(), 41);
  });

  // It used to leave the cursor at 0 ("the copy is not complete, so it must
  // not say so"), and a list that kept failing then meant downloading the
  // whole workspace at every launch (doc 19, L3). The table is marked instead:
  // it is read from the network while marked, so it still never passes for a
  // complete one, and the next catch-up asks for it alone.
  test('a list that failed is marked to be filled alone; the rest of the copy is kept', () async {
    server.hasBootstrap = false;
    server.failingLists.add('vendors');
    await catchUp(bootstrap: false).run();

    expect(await cursor.lastChangelogId(), 41, reason: 'the lists that arrived are a copy as of the head');
    expect(await cursor.pendingRefills(), <String>{'vendors'});
    expect((await db.query('local_items')).length, 2);

    server.failingLists.clear();
    server.calls.clear();
    final result = await catchUp(bootstrap: false).run();
    expect(result.hydrated, isFalse, reason: 'not the whole workspace again');
    expect(result.refilled, <String>{'vendors'});
    expect(server.calls, <String>['list vendors', 'changes 41']);
    expect((await db.query('local_vendors')).length, 1);
    expect(await cursor.pendingRefills(), isEmpty);
  });

  test('a list the server keeps failing on never costs the whole workspace again', () async {
    server.bootstrapMissing = <String>{'vendors'};
    server.failingLists.add('vendors');
    await catchUp().run();
    expect(await cursor.lastChangelogId(), 41);

    for (var launch = 0; launch < 3; launch += 1) {
      server.calls.clear();
      final result = await catchUp().run();
      expect(result.hydrated, isFalse);
      expect(server.calls.where((c) => c == 'bootstrap'), isEmpty, reason: 'launch $launch: no full copy');
      expect(server.calls.where((c) => c.startsWith('list items')), isEmpty);
    }
    expect(await cursor.pendingRefills(), <String>{'vendors'});
  });

  // ---- doc 19: one table filled on its own, the cursor left where it is.

  test('a table waiting to be filled is asked for alone, and the cursor does not move', () async {
    await catchUp().run();
    await db.delete('local_vendors');
    await cursor.markRefillPending('vendors');
    server.calls.clear();

    final result = await catchUp().run();

    expect(result.hydrated, isFalse);
    expect(result.refilled, <String>{'vendors'});
    expect(server.calls, <String>['bootstrap vendors', 'changes 41'],
        reason: 'the one table, then the usual small request — never the item list');
    expect(await cursor.lastChangelogId(), 41);
    expect((await db.query('local_vendors')).length, 1);
    expect((await db.query('local_items')).length, 2);
    expect(await cursor.pendingRefills(), isEmpty);
  });

  test('a change that lands while the table is being read is still fetched by the replay', () async {
    await catchUp().run();
    await cursor.markRefillPending('vendors');
    // Vendor 8 is created after the server has read the vendor list for us.
    server.duringTablesRead = () {
      server.records['vendors/8'] = <String, dynamic>{'id': 8, 'name': 'Late Co'};
      server.log.add(const TableChange(table: 'vendors', recordId: 8, action: 'INSERT', changelogId: 42));
    };

    final result = await catchUp().run();

    expect(result.refilled, <String>{'vendors'});
    expect(result.replayed.map((c) => c.changelogId), <int>[42]);
    expect((await db.query('local_vendors', orderBy: 'id')).map((r) => r['id']), <Object?>[7, 8]);
    expect(await cursor.lastChangelogId(), 42);
  });

  test('a refill replaces the table: a row deleted on the server while it was not followed is gone', () async {
    await catchUp().run();
    await db.insert('local_vendors', <String, Object?>{'id': 99, 'name': 'Gone Co', 'raw_payload_json': '{}'});
    await cursor.markRefillPending('vendors');

    await catchUp().run();
    expect((await db.query('local_vendors')).map((r) => r['id']), <Object?>[7]);
  });

  test('a table the server does not serve waits; nothing else is disturbed', () async {
    // The app is newer than its server. Before, the name was ignored without a
    // word and the table sat empty behind a cursor that said "complete" (L4).
    await catchUp().run();
    await cursor.markRefillPending('vendors');
    server.unserved.add('vendors');
    server.calls.clear();

    final result = await catchUp().run();
    expect(result.refilled, isEmpty);
    expect(result.hydrated, isFalse);
    expect(await cursor.pendingRefills(), <String>{'vendors'}, reason: 'still waiting, for a server that has it');
    expect(await cursor.lastChangelogId(), 41);
    expect(server.calls.where((c) => c.startsWith('list ')), isEmpty);
  });

  test('a table marked but not held by this replica is not asked for', () async {
    await catchUp().run();
    await cursor.markRefillPending('quotes');
    server.calls.clear();

    await catchUp().run();
    expect(server.calls, <String>['changes 41']);
    expect(await cursor.pendingRefills(), <String>{'quotes'}, reason: 'kept for a replica that does hold it');
  });

  test('a fresh copy clears the mark of every table it filled', () async {
    await cursor.markRefillPending('vendors');
    await cursor.markRefillPending('items');
    await catchUp().run();
    expect(await cursor.pendingRefills(), isEmpty);
  });

  test('a fresh copy keeps only the lists this replica holds', () async {
    server.lists['machines'] = <Map<String, dynamic>>[<String, dynamic>{'id': 3, 'name': 'Press'}];
    await catchUp().run();
    expect(await db.query('local_machines'), isEmpty, reason: 'sent by the server, not held here');
  });

  test('a list the bootstrap could not load is fetched on its own', () async {
    server.bootstrapMissing = <String>{'vendors'};
    await catchUp().run();
    expect(server.calls, <String>['bootstrap', 'list vendors']);
    expect(await cursor.lastChangelogId(), 41);
    expect((await db.query('local_vendors')).length, 1);
  });

  test('a long gap is replayed page by page, not just the first page', () async {
    await catchUp().run();
    server.pageSize = 2;
    for (var i = 0; i < 5; i += 1) {
      server.records['vendors/${100 + i}'] = <String, dynamic>{'id': 100 + i, 'name': 'Vendor $i'};
      server.log.add(TableChange(table: 'vendors', recordId: 100 + i, action: 'INSERT', changelogId: 50 + i));
    }
    server.calls.clear();

    final result = await catchUp().run();
    expect(result.replayed.length, 5);
    expect(await cursor.lastChangelogId(), 54);
    expect(server.calls.where((c) => c.startsWith('changes ')), <String>['changes 41', 'changes 51', 'changes 53']);
    expect((await db.query('local_vendors')).length, 6);
  });

  test('a cursor the server has pruned past takes a fresh copy, not a partial replay', () async {
    await catchUp().run();
    server.log.add(const TableChange(table: 'vendors', recordId: 7, action: 'UPDATE', changelogId: 900));
    server.oldest = 500;
    server.calls.clear();

    final result = await catchUp().run();
    expect(result.hydrated, isTrue);
    expect(server.calls, <String>['changes 41', 'bootstrap']);
    expect(await cursor.lastChangelogId(), 900);
  });

  test('after a Clear Data the copy is replaced, and what was deleted is gone', () async {
    // Owner, 2026-12-02: the dies and machines stayed in every dropdown after
    // Clear Data. The server wipes its changelog and leaves its marker at
    // head + 2 (backend writeWorkspaceResetMarker), then re-seeds its default
    // groups after it. Without the hole the replay was just those groups.
    await catchUp().run();
    expect((await db.query('local_vendors')).length, 1);
    server
      ..lists['items'] = <Map<String, dynamic>>[]
      ..lists['vendors'] = <Map<String, dynamic>>[]
      ..log.clear()
      ..log.addAll(<TableChange>[
        const TableChange(table: 'workspace', recordId: 0, action: 'DELETE', changelogId: 43),
        const TableChange(table: 'groups', recordId: 1, action: 'INSERT', changelogId: 44),
      ]);
    server.calls.clear();

    final result = await catchUp().run();
    expect(result.hydrated, isTrue);
    expect(server.calls, <String>['changes 41', 'bootstrap']);
    expect(await db.query('local_items'), isEmpty);
    expect(await db.query('local_vendors'), isEmpty);
    expect(await cursor.lastChangelogId(), 44);
  });

  test('a cursor past the end of the server\'s log takes a fresh copy', () async {
    // The copy was made on another log: a server restored from a backup, or
    // another server altogether. Its cursor is ahead, so nothing ever replays.
    await catchUp().run();
    await cursor.setLastChangelogId(8989);
    server.lists['items'] = <Map<String, dynamic>>[_item(4, 'Primary')];
    server.calls.clear();

    final result = await catchUp().run();
    expect(result.hydrated, isTrue);
    expect(server.calls, <String>['changes 8989', 'bootstrap']);
    expect(await cursor.lastChangelogId(), server.head);
  });

  test('a replica of some tables skips the rest, and still moves past them', () async {
    await catchUp().run();
    server.records['vendors/7'] = <String, dynamic>{'id': 7, 'name': 'Steel Co'};
    server.log.addAll(const <TableChange>[
      TableChange(table: 'machines', recordId: 3, action: 'UPDATE', changelogId: 60),
      TableChange(table: 'vendors', recordId: 7, action: 'UPDATE', changelogId: 61),
      TableChange(table: 'dies', recordId: 4, action: 'UPDATE', changelogId: 62),
    ]);
    server.calls.clear();

    final scoped = ReplicaCatchUp(
      engine: engine,
      cursor: cursor,
      fetchChangesPage: server.fetchChangesPage,
      fetchBootstrap: server.fetchBootstrap,
      listTables: const <String>['items', 'vendors'],
      inScope: (change) => const <String>{'items', 'vendors'}.contains(change.table),
    );
    final result = await scoped.run();

    expect(result.replayed.map((c) => c.table), <String>['vendors']);
    expect(server.calls.where((c) => c.startsWith('record ')), <String>['record vendors/7'],
        reason: 'no request for a machine or a die it does not keep');
    expect(await cursor.lastChangelogId(), 62, reason: 'past the skipped die at the end of the page');
  });

  test("a live change carries its changelog id to whoever listens (B41)", () async {
    final seen = <Map<dynamic, dynamic>>[];
    void listener(dynamic data) => seen.add(data as Map);
    SocketService.instance.on('table-change', listener);
    addTearDown(() => SocketService.instance.off('table-change', listener));

    final data = jsonEncode(<String, dynamic>{'table_name': 'vendors', 'record_id': 7, 'event_type': 'UPDATE'});
    SocketService.instance.processEventForTest('id: 77\nevent: table-change\ndata: $data');
    SocketService.instance.processEventForTest('event: table-change\ndata: $data');

    expect(seen.first['changelogId'], 77);
    expect(seen.last.containsKey('changelogId'), isFalse,
        reason: 'a block without an id does not borrow the previous one');
  });
}
