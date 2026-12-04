import 'dart:convert';
import 'dart:io';

import 'package:core_erp/core/network/authenticated_http_client.dart';
import 'package:core_erp/core/sync/api_version.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// The outbox holds the only copy of work nobody has sent. A new app build must
// never lose it: the file is upgraded by adding only, after a copy is taken,
// and each write keeps the request shape it was recorded in so an updated
// server can convert it (Docs/architecture/14-offline-data-and-versions.md).

/// The outbox table as version 1 of the file had it — before `api_version`.
const String _v1Table = '''
CREATE TABLE client_outbox (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  operation_type TEXT NOT NULL,
  endpoint TEXT NOT NULL,
  method TEXT NOT NULL,
  payload_json TEXT NOT NULL,
  preview_json TEXT,
  status TEXT NOT NULL CHECK (status IN ('pending', 'in_flight', 'synced', 'conflict')),
  created_at TEXT NOT NULL,
  retry_count INTEGER NOT NULL DEFAULT 0,
  next_attempt_at TEXT,
  last_error TEXT,
  server_response_json TEXT,
  server_id INTEGER
)''';

Future<void> _writeV1File(String path, {String status = 'pending'}) async {
  await Directory(p.dirname(path)).create(recursive: true);
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(version: 1, onCreate: (db, _) => db.execute(_v1Table)),
  );
  await db.insert('client_outbox', <String, Object?>{
    'id': 'unsent-challan-0001',
    'operation_type': 'create_challan',
    'endpoint': '/api/challans',
    'method': 'POST',
    'payload_json': jsonEncode(<String, dynamic>{'challanNo': 'DC-OFFLINE-1', 'qty': 4}),
    'status': status,
    'created_at': '2026-11-20T09:00:00.000Z',
  });
  await db.close();
}

Future<Set<String>> _columns(Database db) async =>
    (await db.rawQuery('PRAGMA table_info(client_outbox)')).map((c) => '${c['name']}').toSet();

void main() {
  late Directory dir;
  late String path;

  setUpAll(sqfliteFfiInit);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('paper-outbox-');
    path = p.join(dir.path, 'outbox', 'ws', 'paper_outbox.db');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('upgrading the outbox file', () {
    test('an unsent write made by the older build survives the upgrade, and is read as version 1', () async {
      await _writeV1File(path);

      final store = await OutboxStore.openAt(path, factory: databaseFactoryFfi);
      final entry = await store.entry('unsent-challan-0001');
      expect(entry, isNotNull, reason: 'the only copy of that challan');
      expect(entry!.status, OutboxStatus.pending);
      expect(entry.apiVersion, kApiVersionBeforeTagging);
      expect(jsonDecode(entry.payloadJson), <String, dynamic>{'challanNo': 'DC-OFFLINE-1', 'qty': 4},
          reason: 'stored as recorded — the server converts it, the app never rewrites it');
      expect(await _columns(store.db), contains('api_version'));
      expect((await store.db.rawQuery('PRAGMA user_version')).first.values.first, OutboxStore.schemaVersion);
      await store.db.close();
    });

    test('a copy of the file as it was is taken first, and it opens with the write in it', () async {
      await _writeV1File(path);
      final store = await OutboxStore.openAt(path,
          factory: databaseFactoryFfi, clock: () => DateTime.utc(2026, 12, 4, 10, 20, 30));
      await store.db.close();

      final backups = Directory(p.join(p.dirname(path), 'backups')).listSync().whereType<File>().toList();
      expect(backups.map((f) => p.basename(f.path)), <String>['paper_outbox.v1.20261204102030.db']);
      final copy = await databaseFactoryFfi.openDatabase(backups.single.path, options: OpenDatabaseOptions(readOnly: true));
      expect((await copy.rawQuery('PRAGMA user_version')).first.values.first, 1);
      expect(await copy.query('client_outbox'), hasLength(1));
      expect(await _columns(copy), isNot(contains('api_version')), reason: 'the file BEFORE the upgrade');
      await copy.close();
    });

    test('no copy when there is nothing to upgrade; only the newest three are kept', () async {
      final fresh = await OutboxStore.openAt(path, factory: databaseFactoryFfi);
      await fresh.db.close();
      expect(Directory(p.join(p.dirname(path), 'backups')).existsSync(), isFalse, reason: 'a new install');

      for (var i = 0; i < 5; i++) {
        File(path).deleteSync();
        await _writeV1File(path);
        final store = await OutboxStore.openAt(path,
            factory: databaseFactoryFfi, clock: () => DateTime.utc(2026, 12, 4, 10, 0, i));
        await store.db.close();
      }
      final names = Directory(p.join(p.dirname(path), 'backups'))
          .listSync()
          .map((f) => p.basename(f.path))
          .toList()
        ..sort();
      expect(names, <String>[
        'paper_outbox.v1.20261204100002.db',
        'paper_outbox.v1.20261204100003.db',
        'paper_outbox.v1.20261204100004.db',
      ]);
    });

    test('a file an older build reopened (version set back, columns still there) upgrades again without failing', () async {
      final store = await OutboxStore.openAt(path, factory: databaseFactoryFfi);
      await store.add(
        id: 'kept-0001', operationType: 'create_challan', method: 'POST', endpoint: '/api/challans',
        payloadJson: '{}', now: DateTime.utc(2026, 12, 4),
      );
      await store.db.execute('PRAGMA user_version = 1');
      await store.db.close();

      final again = await OutboxStore.openAt(path, factory: databaseFactoryFfi);
      expect(await again.entry('kept-0001'), isNotNull);
      expect((await again.db.rawQuery('PRAGMA user_version')).first.values.first, OutboxStore.schemaVersion);
      await again.db.close();
    });

    test('an older build opening a newer file keeps every row and column', () async {
      final store = await OutboxStore.openAt(path, factory: databaseFactoryFfi);
      await store.add(
        id: 'kept-0002', operationType: 'create_challan', method: 'POST', endpoint: '/api/challans',
        payloadJson: '{}', now: DateTime.utc(2026, 12, 4),
      );
      await store.db.execute('PRAGMA user_version = ${OutboxStore.schemaVersion + 3}');
      await store.db.close();

      final older = await OutboxStore.openAt(path, factory: databaseFactoryFfi);
      expect(await older.entry('kept-0002'), isNotNull);
      expect(await _columns(older.db), contains('api_version'));
      await older.db.close();
    });

    test('every upgrade step only adds', () {
      for (final steps in OutboxStore.upgrades.values) {
        for (final statement in steps) {
          expect(() => OutboxStore.checkAdditive(statement), returnsNormally, reason: statement);
        }
      }
      for (final bad in <String>[
        'DROP TABLE client_outbox',
        'DELETE FROM client_outbox',
        'ALTER TABLE client_outbox RENAME TO old_outbox',
        'ALTER TABLE client_outbox DROP COLUMN preview_json',
        'ALTER TABLE client_outbox RENAME COLUMN preview_json TO preview',
        'ALTER TABLE client_outbox ADD COLUMN x INTEGER; DELETE FROM client_outbox',
        'UPDATE client_outbox SET status = \'synced\'',
      ]) {
        expect(() => OutboxStore.checkAdditive(bad), throwsStateError, reason: bad);
      }
    });

    test('the steps lead to the same table a new install gets', () async {
      await _writeV1File(path);
      final upgraded = await OutboxStore.openAt(path, factory: databaseFactoryFfi);
      final viaSteps = await _columns(upgraded.db);
      await upgraded.db.close();

      final fresh = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      for (final statement in OutboxStore.schemaStatements) {
        await fresh.execute(statement);
      }
      expect(viaSteps, await _columns(fresh),
          reason: 'a column added by a step must also be in schemaStatements, and the other way round');
      expect(OutboxStore.upgrades.keys.reduce((a, b) => a > b ? a : b), OutboxStore.schemaVersion);
      await fresh.close();
    });
  });

  group('the version an entry is sent with', () {
    late Database db;
    late OutboxStore store;
    final sent = <Map<String, String>>[];
    late String nextAnswerCode;

    setUp(() async {
      sent.clear();
      nextAnswerCode = '';
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      for (final statement in OutboxStore.schemaStatements) {
        await db.execute(statement);
      }
      store = OutboxStore(db);
    });

    tearDown(() => db.close());

    OutboxSyncEngine engineWith(http.Client client) =>
        OutboxSyncEngine(store: store, client: client, baseUrl: 'http://srv', now: () => DateTime.utc(2026, 12, 4, 9));

    final server = MockClient((request) async {
      sent.add(request.headers);
      if (nextAnswerCode.isNotEmpty) {
        return http.Response(jsonEncode(<String, dynamic>{'success': false, 'code': nextAnswerCode, 'error': 'x'}), 409);
      }
      return http.Response('{"success":true,"challan":{"id":5}}', 201);
    });

    test('a new write is recorded at this build\'s version', () async {
      final engine = engineWith(server);
      final entry = await engine.submit(operationType: 'create_challan', method: 'POST', endpoint: '/api/challans', body: {});
      expect(entry.apiVersion, kPaperApiVersion);
      expect(sent.single[kApiVersionHeader], '$kPaperApiVersion');
      engine.dispose();
    });

    test('a queued write is sent with the version it was RECORDED at, through the app\'s own client too', () async {
      await store.add(
        id: 'old-shape-0001', operationType: 'create_challan', method: 'POST', endpoint: '/api/challans',
        payloadJson: '{"qty":4}', now: DateTime.utc(2026, 11, 20), apiVersion: 7,
      );
      // The app's client tags every request with this build's version — it
      // must not overwrite the entry's.
      final engine = engineWith(AuthenticatedHttpClient(tokenResolver: () => 't', inner: server));
      await engine.drain();
      expect(sent.single['X-Paper-Api-Version'] ?? sent.single['x-paper-api-version'], '7');
      expect((await store.entry('old-shape-0001'))!.status, OutboxStatus.synced);
      engine.dispose();
    });

    test('"the server is older than this app" keeps the write waiting in order — not a conflict', () async {
      final engine = engineWith(server);
      nextAnswerCode = 'api_version_ahead';
      final entry = await engine.submit(operationType: 'create_challan', method: 'POST', endpoint: '/api/challans', body: {});
      expect(entry.status, OutboxStatus.pending);
      expect(entry.retryCount, 1);
      expect(entry.lastError, contains('server to be updated'));
      engine.dispose();
    });

    test('"saved by an app too old to convert" goes to a person', () async {
      final engine = engineWith(server);
      nextAnswerCode = 'api_version_too_old';
      final entry = await engine.submit(operationType: 'create_challan', method: 'POST', endpoint: '/api/challans', body: {});
      expect(entry.status, OutboxStatus.conflict);
      engine.dispose();
    });

    test('every other request carries this build\'s version', () async {
      final client = AuthenticatedHttpClient(tokenResolver: () => null, inner: server);
      await client.get(Uri.parse('http://srv/api/challans'));
      expect(sent.single[kApiVersionHeader] ?? sent.single['x-paper-api-version'], '$kPaperApiVersion');
    });
  });
}
