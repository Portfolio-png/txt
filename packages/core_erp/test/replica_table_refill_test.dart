import 'package:core_erp/core/database/local_database_helper.dart';
import 'package:core_erp/core/database/sync_metadata_store.dart';
import 'package:core_erp/core/sync/delta_sync_engine.dart';
import 'package:core_erp/core/sync/replica_bindings.dart';
import 'package:core_erp/core/sync/replica_catch_up.dart';
import 'package:core_erp/core/sync/replica_freshness.dart';
import 'package:core_erp/core/sync/replica_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Doc 19. One build, two kinds of workspace: a table only one of them uses
// (`ReplicaBinding.optIn`) is held only by the replica that asks for it.
//
// What must hold:
//  - a workspace that does not use the table never asks for it, never stores
//    it, and is not slowed or disturbed by it existing;
//  - a workspace that starts using it gets that table alone, beside the copy
//    it already has;
//  - while the build knows no such table (Milestone 1), the catch-up runs
//    exactly as it did before any of this existed.

const _quotes = AdditiveTable(
  name: 'local_quotes',
  serverTable: 'quotes',
  statements: <String>[
    'CREATE TABLE IF NOT EXISTS local_quotes (id INTEGER PRIMARY KEY, raw_payload_json TEXT NOT NULL)',
  ],
);

const Map<String, ReplicaBinding> _withQuotes = <String, ReplicaBinding>{
  ...kReplicaBindings,
  'quotes': ReplicaBinding(
    serverTable: 'quotes',
    localTable: 'local_quotes',
    strategy: DeltaStrategy.refetchList,
    optIn: true,
    why: 'test: a table only the CNC workspace uses',
  ),
};

class _Server {
  final List<String> calls = <String>[];
  final Map<String, List<Map<String, dynamic>>> lists = <String, List<Map<String, dynamic>>>{
    'vendors': <Map<String, dynamic>>[
      <String, dynamic>{'id': 7, 'name': 'Steel Co'},
    ],
    'quotes': <Map<String, dynamic>>[
      <String, dynamic>{'id': 1, 'quoteNo': 'Q-1'},
      <String, dynamic>{'id': 2, 'quoteNo': 'Q-2'},
    ],
  };
  final List<TableChange> log = <TableChange>[
    const TableChange(table: 'vendors', recordId: 7, action: 'INSERT', changelogId: 40),
  ];

  int get head => log.last.changelogId;

  Future<Map<String, dynamic>?> fetchRecord(String table, Object key) async {
    calls.add('record $table/$key');
    return lists[table]?.where((row) => '${row['id']}' == '$key').firstOrNull;
  }

  Future<List<Map<String, dynamic>>> fetchList(String table) async {
    calls.add('list $table');
    return lists[table] ?? const <Map<String, dynamic>>[];
  }

  Future<ChangesPage> fetchChangesPage(int since) async {
    calls.add('changes $since');
    return ChangesPage(
      changes: log.where((c) => c.changelogId > since).toList(),
      oldestAvailable: log.first.changelogId,
      head: head,
    );
  }

  Future<List<TableChange>> fetchChangesSince(int since) async => (await fetchChangesPage(since)).changes;

  /// What a real server does with no `?tables=`: every list it has.
  Future<ReplicaBootstrap?> fetchBootstrap() async {
    calls.add('bootstrap');
    return ReplicaBootstrap(head: head, lists: lists);
  }

  Future<ReplicaBootstrap?> fetchTables(Set<String> tables) async {
    calls.add('bootstrap ${(tables.toList()..sort()).join(',')}');
    return ReplicaBootstrap(
      head: head,
      lists: <String, List<Map<String, dynamic>>>{
        for (final table in tables) table: lists[table] ?? const <Map<String, dynamic>>[],
      },
    );
  }

  bool asked(String table) => calls.any(
        (call) => call == 'list $table' || (call.startsWith('bootstrap ') && call.substring(10).split(',').contains(table)),
      );
}

void main() {
  late Database db;
  late _Server server;

  setUpAll(sqfliteFfiInit);

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final statement in <String>[...LocalDatabaseHelper.schemaStatements, ..._quotes.statements]) {
      await db.execute(statement);
    }
    server = _Server();
    ReplicaFreshness.instance.reset();
  });

  tearDown(() => db.close());

  ReplicaSyncService service({
    Set<String> extraTables = const <String>{},
    Map<String, ReplicaBinding> bindings = _withQuotes,
  }) =>
      ReplicaSyncService(
        fetchRecord: server.fetchRecord,
        fetchList: server.fetchList,
        fetchChangesSince: server.fetchChangesSince,
        fetchChangesPage: server.fetchChangesPage,
        fetchBootstrap: server.fetchBootstrap,
        fetchTables: server.fetchTables,
        extraTables: extraTables,
        bindings: bindings,
        openReplica: (_) async => db,
      );

  Future<int> rows(String table) async => (await db.query(table)).length;

  test('while no table is opt-in, a full copy is asked for exactly as before', () async {
    final sync = service(bindings: kReplicaBindings);
    await sync.start('ws');
    await sync.catchUp();

    expect(server.calls, <String>['bootstrap'], reason: 'one request, no table names — the path the live client runs');
    expect(await rows('local_vendors'), 1);
    expect(await SyncMetadataStore(db).lastChangelogId(), 40);
  });

  test('a workspace that does not use the table never asks for it and never stores it', () async {
    final sync = service();
    await sync.start('ws');
    await sync.catchUp();

    expect(server.asked('quotes'), isFalse);
    expect(server.asked('vendors'), isTrue);
    expect(await rows('local_quotes'), 0);
    expect(await rows('local_vendors'), 1);

    // A quote is saved on the server. The change is skipped, and the cursor
    // passes it — it must not hold the replay back either.
    server.log.add(const TableChange(table: 'quotes', recordId: 3, action: 'INSERT', changelogId: 41));
    server.calls.clear();
    await sync.catchUp();

    expect(server.asked('quotes'), isFalse);
    expect(server.calls.where((c) => c.startsWith('record ')), isEmpty);
    expect(await SyncMetadataStore(db).lastChangelogId(), 41);
    expect(ReplicaFreshness.instance.isBehind('local_quotes'), isFalse);

    // And live: the event is not even queued.
    sync.onTableChange(const TableChange(table: 'quotes', recordId: 4, action: 'INSERT', changelogId: 42));
    expect(ReplicaFreshness.instance.isBehind('local_quotes'), isFalse);
  });

  test('a workspace that starts using the table gets that table alone', () async {
    // The copy as a manufacturing workspace left it.
    final before = service();
    await before.start('ws');
    await before.catchUp();
    await before.stop();
    server.calls.clear();

    // The super admin sets the workspace type to CNC.
    final sync = service(extraTables: const <String>{'quotes'});
    await sync.start('ws');

    expect(await SyncMetadataStore(db).pendingRefills(), <String>{'quotes'});
    expect(ReplicaFreshness.instance.isBehind('local_quotes'), isTrue, reason: 'read from the network until it is filled');
    expect(ReplicaFreshness.instance.isBehind('local_vendors'), isFalse);

    final announced = <Set<String>>[];
    final listening = sync.changedTables.listen(announced.add);
    await sync.catchUp();
    await Future<void>.delayed(Duration.zero);
    await listening.cancel();

    expect(server.calls, <String>['bootstrap quotes', 'changes 40'], reason: 'the one table; not the workspace again');
    expect(await rows('local_quotes'), 2);
    expect(await rows('local_vendors'), 1);
    expect(await SyncMetadataStore(db).lastChangelogId(), 40);
    expect(await SyncMetadataStore(db).pendingRefills(), isEmpty);
    expect(ReplicaFreshness.instance.isBehind('local_quotes'), isFalse);
    expect(announced.expand((tables) => tables), contains('local_quotes'), reason: 'whoever shows quotes re-reads');
    expect(sync.isHydrated, isTrue);
  });

  test('a table that left the scope and came back is filled again, not trusted', () async {
    final cnc = service(extraTables: const <String>{'quotes'});
    await cnc.start('ws');
    await cnc.catchUp();
    await cnc.stop();
    expect(await rows('local_quotes'), 2);

    // Manufacturing for a while: quote 2 is deleted, and nobody here follows it.
    final manufacturing = service();
    await manufacturing.start('ws');
    server.lists['quotes']!.removeLast();
    server.log.add(const TableChange(table: 'quotes', recordId: 2, action: 'DELETE', changelogId: 41));
    await manufacturing.catchUp();
    await manufacturing.stop();
    expect(await rows('local_quotes'), 2, reason: 'stale, and nobody reads it');

    final again = service(extraTables: const <String>{'quotes'});
    await again.start('ws');
    expect(ReplicaFreshness.instance.isBehind('local_quotes'), isTrue);
    await again.catchUp();
    expect(await rows('local_quotes'), 1);
  });

  test('a copy made before scopes were kept is not downloaded again', () async {
    // An existing client updating to this build: a cursor, rows, and no
    // record of what the replica held.
    await db.insert('local_vendors', <String, Object?>{'id': 7, 'name': 'Steel Co', 'raw_payload_json': '{}'});
    await SyncMetadataStore(db).setLastChangelogId(40);

    final sync = service(bindings: kReplicaBindings);
    await sync.start('ws');
    expect(await SyncMetadataStore(db).pendingRefills(), isEmpty);

    await sync.catchUp();
    expect(server.calls, <String>['changes 40'], reason: 'one small request, as on any other launch');
  });

  test('a table still waiting after the catch-up stays off the replica', () async {
    final before = service();
    await before.start('ws');
    await before.catchUp();
    await before.stop();

    // The server is older than the app: it answers nothing for quotes.
    final sync = ReplicaSyncService(
      fetchRecord: server.fetchRecord,
      fetchList: server.fetchList,
      fetchChangesSince: server.fetchChangesSince,
      fetchChangesPage: server.fetchChangesPage,
      fetchBootstrap: server.fetchBootstrap,
      fetchTables: (tables) async => ReplicaBootstrap(head: server.head, lists: const <String, List<Map<String, dynamic>>>{}, unknown: tables),
      extraTables: const <String>{'quotes'},
      bindings: _withQuotes,
      openReplica: (_) async => db,
    );
    await sync.start('ws');
    await sync.catchUp();

    expect(await SyncMetadataStore(db).pendingRefills(), <String>{'quotes'});
    expect(ReplicaFreshness.instance.isBehind('local_quotes'), isTrue);
    expect(sync.isHydrated, isTrue, reason: 'everything else is served from the copy');
    expect(ReplicaFreshness.instance.isBehind('local_vendors'), isFalse);
  });
}
