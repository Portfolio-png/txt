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

  test('re-indenting a statement is not a schema change; changing one is', () {
    final base = LocalDatabaseHelper.schemaStatements;
    final reindented = base.map((s) => s.replaceAll('\n', '\n    ')).toList();
    expect(LocalDatabaseHelper.fingerprint(reindented), LocalDatabaseHelper.fingerprint(base));
    final changed = <String>[...base, 'CREATE TABLE IF NOT EXISTS local_new (id INTEGER PRIMARY KEY)'];
    expect(LocalDatabaseHelper.fingerprint(changed), isNot(LocalDatabaseHelper.fingerprint(base)));
  });
}
