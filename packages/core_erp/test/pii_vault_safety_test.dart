import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/core/database/local_database_helper.dart';
import 'package:core_erp/core/database/pii_vault.dart';
import 'package:core_erp/core/sync/delta_sync_engine.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Employee ID numbers are sealed on this Mac (PiiVault, doc 18). Owner,
// 2026-12-09: "keep the encryption but make it safe". Safe means a key this
// Mac does not have never turns a real Aadhar number into an empty one —
// on screen, or on the server.

Uint8List _key(int seed) =>
    Uint8List.fromList(List<int>.generate(32, (i) => (i * 7 + seed) & 0xff));

const _asha = <String, dynamic>{
  'id': 12,
  'name': 'Asha',
  'aadharNumber': '999988887777',
  'panNumber': 'ABCDE9999K',
  'bankAccountNumber': '445566778899',
  'createdAt': '2026-12-01T00:00:00.000Z',
  'updatedAt': '2026-12-01T00:00:00.000Z',
};

void main() {
  final vault = PiiVault.instance;

  setUp(sqfliteFfiInit);
  tearDown(() => vault.useTestKey(null));

  group('the key', () {
    test('a key store that fails seals nothing — no key made up for one run',
        () async {
      var reads = 0;
      vault.configureKeyStore(
        read: (_) async {
          reads++;
          throw Exception('-34018 A required entitlement isn\'t present.');
        },
        write: (_, _) async {},
      );
      expect(await vault.ensureKey(), isNull);
      expect(vault.sealing, isFalse);
      expect(vault.keyId, 'none');
      expect(vault.sealStringSync('999988887777'), '999988887777');
      await vault.ensureKey();
      expect(reads, 1, reason: 'not asked again this run');
    });

    test('a store that takes the key but cannot give it back is not trusted',
        () async {
      vault.configureKeyStore(read: (_) async => null, write: (_, _) async {});
      expect(await vault.ensureKey(), isNull);
      expect(vault.sealStringSync('ABCDE9999K'), 'ABCDE9999K');
    });

    test('a working store: made once, kept, the same key next launch',
        () async {
      final kept = <String, String>{};
      vault.configureKeyStore(
        read: (k) async => kept[k],
        write: (k, v) async => kept[k] = v,
      );
      expect(await vault.ensureKey(), isNotNull);
      final sealed = vault.sealStringSync('999988887777');
      final id = vault.keyId;
      // The next launch.
      vault.configureKeyStore(
        read: (k) async => kept[k],
        write: (k, v) async => kept[k] = v,
      );
      await vault.ensureKey();
      expect(vault.keyId, id);
      expect(vault.unsealStringSync(sealed), '999988887777');
    });

    test('a value sealed under another key is refused, never read as empty',
        () {
      vault.useTestKey(_key(1));
      final sealed = vault.sealStringSync('999988887777');
      vault.useTestKey(_key(2));
      expect(() => vault.unsealStringSync(sealed), throwsA(isA<PiiUnreadable>()));
      vault.useTestKey(null);
      expect(() => vault.unsealStringSync(sealed), throwsA(isA<PiiUnreadable>()));
    });
  });

  test('the queue never sends a person whose ID numbers it cannot read — '
      'it is refused, for a person to decide', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in OutboxStore.schemaStatements) {
      await db.execute(s);
    }
    final sent = <http.Request>[];
    final engine = OutboxSyncEngine(
      store: OutboxStore(db),
      client: MockClient((r) async {
        sent.add(r);
        return http.Response('{"success":true,"employee":{"id":12}}', 200);
      }),
      baseUrl: 'http://srv',
    );
    addTearDown(() async {
      engine.dispose();
      await db.close();
    });

    vault.useTestKey(_key(1));
    final edit = await engine.record(
      operationType: 'employees.update',
      method: 'PATCH',
      endpoint: '/api/employees/12',
      body: Map<String, dynamic>.of(_asha),
      preview: (_) => OutboxPreview.upsert(
        table: 'local_employees',
        key: 12,
        row: Map<String, dynamic>.of(_asha),
        label: 'Asha',
      ),
    );
    // The app restarts on a Mac without that key.
    vault.useTestKey(_key(2));
    await engine.drain();

    expect(sent, isEmpty, reason: 'blanks would wipe the real numbers');
    final after = (await engine.store.entry(edit.id))!;
    expect(after.status, OutboxStatus.conflict);
    expect(after.lastError, contains('Restart Paper and send it again'));

    // Nor shown blank: the overlay leaves it off (the server's copy shows).
    final overlay = PendingOverlay(store: () async => engine.store);
    expect((await overlay.rowsFor('local_employees'))['12'], isNull);
  });

  group('the copy on this Mac', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('paper-vault-');
    });
    tearDown(() async {
      await dir.delete(recursive: true);
    });

    Future<Database> filled(String path) async {
      final db = await LocalDatabaseHelper.openUnderThisKey(
        path,
        factory: databaseFactoryFfi,
      );
      await DeltaSyncEngine(
        database: db,
        fetchRecord: (_, _) async => null,
        fetchList: (_) async => const <Map<String, dynamic>>[],
      ).applyListRows(<String, List<Map<String, dynamic>>>{
        'employees': [Map<String, dynamic>.of(_asha)],
      });
      return db;
    }

    test('sealed under another key, it is taken again from the server — '
        'not read as blanks', () async {
      final path = p.join(dir.path, 'paper_local.db');
      vault.useTestKey(_key(1));
      await (await filled(path)).close();

      vault.useTestKey(_key(2));
      final again = await LocalDatabaseHelper.openUnderThisKey(
        path,
        factory: databaseFactoryFfi,
      );
      expect(await again.query('local_employees'), isEmpty);
      expect(LocalDatabaseHelper.lastRebuildReason, contains('another key'));
      await again.close();
    });

    test('under the same key it is kept', () async {
      final path = p.join(dir.path, 'paper_local.db');
      vault.useTestKey(_key(1));
      await (await filled(path)).close();
      final again = await LocalDatabaseHelper.openUnderThisKey(
        path,
        factory: databaseFactoryFfi,
      );
      expect(await again.query('local_employees'), hasLength(1));
      await again.close();
    });

    test('a row it cannot open makes the list ask the server, not show blanks',
        () async {
      final path = p.join(dir.path, 'paper_local.db');
      vault.useTestKey(_key(1));
      final db = await filled(path);
      addTearDown(db.close);
      vault.useTestKey(_key(2)); // (no reopen: the key changed underneath)
      final reader = ReplicaReader(
        replica: () async => db,
        isHydrated: () => true,
        overlay: PendingOverlay(store: () async => null),
      );
      final rows = await reader.readAll<Map<String, dynamic>>(
        'local_employees',
        orderBy: 'id',
        fromJson: (j) => j,
      );
      expect(rows, isNull, reason: 'null = go to the network');
      expect(
        await reader.readOne<Map<String, dynamic>>(
          'local_employees',
          keyColumn: 'id',
          key: 12,
          fromJson: (j) => j,
        ),
        isNull,
      );
    });
  });

  test('a sealed value read back unchanged keeps its numbers', () {
    vault.useTestKey(_key(3));
    final sealed = vault.sealEmployeePayloadSync(Map<String, dynamic>.of(_asha));
    expect(jsonEncode(sealed), isNot(contains('999988887777')));
    expect(vault.unsealEmployeePayloadSync(sealed)['aadharNumber'], '999988887777');
  });
}
