import 'dart:io';

import 'package:core_erp/core/database/local_database_helper.dart';
import 'package:core_erp/core/database/sync_metadata_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// The replica is a copy of the server, so a replica made by another build is
// thrown away and taken again — never patched. That is safe only because the
// outbox (the one place unsent work lives) is a different file in a different
// folder (Docs/architecture/14-offline-data-and-versions.md).

Future<Database> _legacyReplica(String path, {List<String>? statements}) async {
  await Directory(p.dirname(path)).create(recursive: true);
  // How every build before stamps opened it: version 1, tables on create.
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: 1,
      onCreate: (db, _) async {
        for (final statement in statements ?? LocalDatabaseHelper.schemaStatements) {
          await db.execute(statement);
        }
      },
    ),
  );
  await db.insert('local_items', <String, Object?>{'id': 7, 'name': 'MS patti', 'raw_payload_json': '{}'});
  await SyncMetadataStore(db).setLastChangelogId(420);
  return db;
}

Future<int> _items(Database db) async => (await db.rawQuery('SELECT COUNT(*) AS n FROM local_items')).first['n']! as int;

void main() {
  late Directory dir;
  late String path;

  setUpAll(sqfliteFfiInit);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('paper-replica-');
    path = p.join(dir.path, 'replica', 'ws', 'paper_local.db');
    LocalDatabaseHelper.lastRebuildReason = null;
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('a new replica is created with the stamp', () async {
    final db = await LocalDatabaseHelper.openAt(path, factory: databaseFactoryFfi);
    expect(await SyncMetadataStore(db).read(SyncMetadataStore.schemaVersionKey), LocalDatabaseHelper.schemaStamp);
    expect(LocalDatabaseHelper.lastRebuildReason, isNull);
    await db.close();
  });

  // Version 1 replicas with this build's tables used to be kept. Version 2
  // (doc 18) stores each part's FULL record, which a version-1 replica never
  // held — so it is taken again, once, rather than serving short rows that a
  // save would then start from.
  test('a replica from before stamps is taken again for version 2 — its parts were the short form', () async {
    await (await _legacyReplica(path)).close();
    final db = await LocalDatabaseHelper.openAt(path, factory: databaseFactoryFfi);
    expect(LocalDatabaseHelper.lastRebuildReason, isNotNull);
    expect(await _items(db), 0);
    expect(await SyncMetadataStore(db).lastChangelogId(), 0, reason: 'a fresh copy is taken');
    expect(await SyncMetadataStore(db).read(SyncMetadataStore.schemaVersionKey), LocalDatabaseHelper.schemaStamp);
    await db.close();
  });

  test('a replica stamped by another build is thrown away; the empty one has no cursor, so a fresh copy is taken', () async {
    final first = await LocalDatabaseHelper.openAt(path, factory: databaseFactoryFfi);
    await first.insert('local_items', <String, Object?>{'id': 7, 'name': 'MS patti', 'raw_payload_json': '{}'});
    await SyncMetadataStore(first).setLastChangelogId(420);
    await SyncMetadataStore(first).write(SyncMetadataStore.schemaVersionKey, 'v1:0badf00d');
    await first.close();

    final db = await LocalDatabaseHelper.openAt(path, factory: databaseFactoryFfi);
    expect(await _items(db), 0);
    expect(await SyncMetadataStore(db).lastChangelogId(), 0);
    expect(LocalDatabaseHelper.lastRebuildReason, contains('v1:0badf00d'));
    expect(await SyncMetadataStore(db).read(SyncMetadataStore.schemaVersionKey), LocalDatabaseHelper.schemaStamp);
    await db.close();
  });

  test('a replica from before stamps whose tables were different is thrown away', () async {
    final older = <String>[
      'CREATE TABLE IF NOT EXISTS sync_metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at TEXT NOT NULL)',
      'CREATE TABLE IF NOT EXISTS local_items (id INTEGER PRIMARY KEY, name TEXT, raw_payload_json TEXT NOT NULL)',
    ];
    await (await _legacyReplica(path, statements: older)).close();
    final db = await LocalDatabaseHelper.openAt(path, factory: databaseFactoryFfi);
    expect(LocalDatabaseHelper.lastRebuildReason, isNotNull);
    expect(await _items(db), 0);
    final columns = (await db.rawQuery('PRAGMA table_info(local_items)')).map((c) => c['name']).toSet();
    expect(columns, containsAll(<String>['display_name', 'short_code', 'group_id']), reason: "this build's table");
    await db.close();
  });

  test('the outbox lives outside the replica folder, so a rebuild cannot reach unsent work', () {
    // LocalDatabaseHelper: <support>/replica/<ns>/paper_local.db (deleted on a
    // rebuild, and its folder on resync). OutboxStore: <support>/outbox/<ns>/.
    const support = '/support';
    final replicaFolder = p.join(support, 'replica', 'ws');
    final outboxFile = p.join(support, 'outbox', 'ws', 'paper_outbox.db');
    expect(p.isWithin(replicaFolder, outboxFile), isFalse);
  });

  // ---- doc 19: a table for one kind of workspace must not cost the other
  // kind its copy. Owner, 2026-12-09: "when I push an update, will that local
  // DB ask for an update if it is running for Manufacturing when the update is
  // for CNC?"

  const quotes = AdditiveTable(
    name: 'local_quotes',
    serverTable: 'quotes',
    statements: <String>[
      'CREATE TABLE IF NOT EXISTS local_quotes (id INTEGER PRIMARY KEY, quote_no TEXT, raw_payload_json TEXT NOT NULL)',
      'CREATE INDEX IF NOT EXISTS idx_local_quotes_no ON local_quotes(quote_no)',
    ],
  );

  Future<Database> seeded({List<AdditiveTable> additive = const <AdditiveTable>[]}) async {
    final db = await LocalDatabaseHelper.openAt(path, factory: databaseFactoryFfi, additive: additive);
    await db.insert('local_items', <String, Object?>{'id': 7, 'name': 'MS patti', 'raw_payload_json': '{}'});
    await SyncMetadataStore(db).setLastChangelogId(420);
    return db;
  }

  Future<bool> hasTable(Database db, String name) async =>
      (await db.rawQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", <Object?>[name])).isNotEmpty;

  test('the core tables are pinned: editing them rebuilds every copy of every client', () {
    // If this fails you changed LocalDatabaseHelper.schemaStatements (a table,
    // an index, even a comment inside one). Every Mac, PC and phone of every
    // client then deletes its copy at the next open and downloads the
    // workspace again — offline, it has nothing until the server is back.
    // A NEW table goes in LocalDatabaseHelper.additiveTables instead. Change
    // these two values only when rebuilding every copy is what you mean.
    expect(LocalDatabaseHelper.schemaStatements.length, 37);
    expect(LocalDatabaseHelper.schemaStamp, 'v3:fb09d7f9');
  });

  test('this build adds no table to the core ones by another door', () {
    final core = LocalDatabaseHelper.schemaStatements.join('\n');
    for (final table in LocalDatabaseHelper.additiveTables) {
      expect(core.contains(' ${table.name} '), isFalse, reason: '${table.name} is additive, not core');
      expect(table.statements.every((s) => s.contains('IF NOT EXISTS')), isTrue,
          reason: '${table.name} must be safe to run at every open');
    }
  });

  test('a new table for another kind of workspace does not rebuild the copy', () async {
    await (await seeded()).close();
    final stampBefore = LocalDatabaseHelper.schemaStamp;

    final db = await LocalDatabaseHelper.openAt(path, factory: databaseFactoryFfi, additive: const <AdditiveTable>[quotes]);

    expect(LocalDatabaseHelper.lastRebuildReason, isNull, reason: 'nothing was thrown away');
    expect(await _items(db), 1, reason: 'the rows it held are still there');
    expect(await SyncMetadataStore(db).lastChangelogId(), 420, reason: 'and so is its place in the changelog');
    expect(await SyncMetadataStore(db).read(SyncMetadataStore.schemaVersionKey), stampBefore);
    expect(await hasTable(db, 'local_quotes'), isTrue, reason: 'made in place');
    expect(await SyncMetadataStore(db).pendingRefills(), <String>{'quotes'}, reason: 'only the new table waits to be filled');
    expect(await SyncMetadataStore(db).read(SyncMetadataStore.lastRebuildReasonKey), isNull);
    await db.close();
  });

  test('opening again with the same additive table marks nothing', () async {
    final first = await seeded(additive: const <AdditiveTable>[quotes]);
    await first.insert('local_quotes', <String, Object?>{'id': 1, 'quote_no': 'Q-1', 'raw_payload_json': '{}'});
    await SyncMetadataStore(first).clearRefillPending('quotes');
    await first.close();

    final db = await LocalDatabaseHelper.openAt(path, factory: databaseFactoryFfi, additive: const <AdditiveTable>[quotes]);
    expect(await SyncMetadataStore(db).pendingRefills(), isEmpty);
    expect((await db.query('local_quotes')).length, 1);
    await db.close();
  });

  test('a reshaped additive table is dropped and marked alone; the core rows stay', () async {
    final first = await seeded(additive: const <AdditiveTable>[quotes]);
    await first.insert('local_quotes', <String, Object?>{'id': 1, 'quote_no': 'Q-1', 'raw_payload_json': '{}'});
    await SyncMetadataStore(first).clearRefillPending('quotes');
    await first.close();

    const reshaped = AdditiveTable(
      name: 'local_quotes',
      serverTable: 'quotes',
      statements: <String>[
        'CREATE TABLE IF NOT EXISTS local_quotes (id INTEGER PRIMARY KEY, quote_no TEXT, status TEXT, raw_payload_json TEXT NOT NULL)',
      ],
    );
    final db = await LocalDatabaseHelper.openAt(path, factory: databaseFactoryFfi, additive: const <AdditiveTable>[reshaped]);

    expect(LocalDatabaseHelper.lastRebuildReason, isNull);
    expect(await _items(db), 1);
    expect(await SyncMetadataStore(db).lastChangelogId(), 420);
    expect(await db.query('local_quotes'), isEmpty, reason: 'rows of the old shape are gone');
    final columns = (await db.rawQuery('PRAGMA table_info(local_quotes)')).map((c) => c['name']).toSet();
    expect(columns, contains('status'));
    expect(await SyncMetadataStore(db).pendingRefills(), <String>{'quotes'});
    await db.close();
  });

  test("a table a newer build made is dropped by a build that does not know it", () async {
    // A rollback: this build would not keep local_quotes current, and the
    // newer build, coming back, would trust rows nobody had followed.
    final first = await seeded(additive: const <AdditiveTable>[quotes]);
    await first.insert('local_quotes', <String, Object?>{'id': 1, 'quote_no': 'Q-1', 'raw_payload_json': '{}'});
    await first.close();

    final older = await LocalDatabaseHelper.openAt(path, factory: databaseFactoryFfi, additive: const <AdditiveTable>[]);
    expect(await hasTable(older, 'local_quotes'), isFalse);
    expect(await _items(older), 1, reason: 'the core rows are not touched');
    expect(await SyncMetadataStore(older).lastChangelogId(), 420);
    await older.close();

    final again = await LocalDatabaseHelper.openAt(path, factory: databaseFactoryFfi, additive: const <AdditiveTable>[quotes]);
    expect(await again.query('local_quotes'), isEmpty);
    expect(await SyncMetadataStore(again).pendingRefills(), contains('quotes'), reason: 'made again, to be filled again');
    await again.close();
  });

  test('a rebuilt copy says why, in the copy itself', () async {
    final first = await seeded();
    await SyncMetadataStore(first).write(SyncMetadataStore.schemaVersionKey, 'v1:0badf00d');
    await first.close();

    final db = await LocalDatabaseHelper.openAt(path, factory: databaseFactoryFfi);
    expect(await SyncMetadataStore(db).read(SyncMetadataStore.lastRebuildReasonKey), contains('v1:0badf00d'));
    expect(DateTime.tryParse(await SyncMetadataStore(db).read(SyncMetadataStore.lastRebuildAtKey) ?? ''), isNotNull);
    await db.close();
  });

  test('re-indenting a statement is not a schema change; changing one is', () {
    final base = LocalDatabaseHelper.schemaStatements;
    final reindented = base.map((s) => s.replaceAll('\n', '\n    ')).toList();
    expect(LocalDatabaseHelper.fingerprint(reindented), LocalDatabaseHelper.fingerprint(base));
    final changed = <String>[...base, 'CREATE TABLE IF NOT EXISTS local_new (id INTEGER PRIMARY KEY)'];
    expect(LocalDatabaseHelper.fingerprint(changed), isNot(LocalDatabaseHelper.fingerprint(base)));
  });
}
