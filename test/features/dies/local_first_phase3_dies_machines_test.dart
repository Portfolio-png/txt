import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/core/media/file_cache.dart';
import 'package:core_erp/core/sync/generic_upload_step.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/core/sync/replica_freshness.dart';
import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:paper/features/dies/data/api_die_repository.dart';
import 'package:paper/features/dies/data/die_repository.dart';
import 'package:paper/features/dies/data/local_first_die_repository.dart';
import 'package:paper/features/dies/domain/die.dart';
import 'package:paper/features/machines/data/api_machine_repository.dart';
import 'package:paper/features/machines/data/local_first_machine_repository.dart';
import 'package:paper/features/machines/data/machine_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Docs/architecture/18-local-first-writes.md, Phase 3: machine/die deletes,
// die photos via GenericUploadStep, and die -> die maker {ref:} link.

class _NoDies implements DieRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Network is unreachable');
}

class _NoMachines implements MachineRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Network is unreachable');
}

void main() {
  late Database outboxDb;
  late Database replica;
  late OutboxSyncEngine engine;
  late ReplicaReader reader;
  late bool reachable;
  late bool refuseDieDelete;
  late List<http.Request> received;
  var nextId = 700;
  var changelog = 80;

  http.Response answer(Map<String, dynamic> json, [int status = 200]) {
    changelog += 1;
    return http.Response(
      jsonEncode(json),
      status,
      headers: {'x-paper-change-id': '$changelog'},
    );
  }

  late final MockClient api = MockClient((request) async {
    if (!reachable) throw const SocketException('Network is unreachable');
    received.add(request);
    final path = request.url.path;
    final body = request.body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(request.body) as Map<String, dynamic>;
    if (path == '/api/upload/generic') {
      return answer({
        'success': true,
        'intent': {
          'upload': {
            'uploadUrl': 'https://storage.test/k/die-photo',
            'headers': {'Content-Type': body['contentType']},
            'objectKey': 'k/die-photo',
            'viewUrl': 'https://files.test/k/die-photo',
          },
        },
      });
    }
    if (request.method == 'DELETE') {
      if (path.startsWith('/api/dies/') && refuseDieDelete) {
        return answer({'success': false, 'error': 'Die is in use.'}, 409);
      }
      return answer({'success': true});
    }
    if (path == '/api/die-makers') {
      return answer({'success': true, 'dieMaker': {...body, 'id': nextId++}});
    }
    if (path == '/api/groups') {
      return answer({'success': true, 'group': {...body, 'id': nextId++}});
    }
    if (path == '/api/dies') {
      final id = body['id'] ?? nextId++;
      return answer({'success': true, 'die': {...body, 'id': '$id'}});
    }
    return answer({'success': true});
  });

  late final MockClient storage = MockClient((request) async {
    if (!reachable) throw const SocketException('Network is unreachable');
    received.add(request);
    return http.Response('', 200);
  });

  setUp(() async {
    FileCache.instance.useDirectory(null);
    sqfliteFfiInit();
    reachable = false;
    refuseDieDelete = false;
    received = <http.Request>[];
    outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in OutboxStore.schemaStatements) {
      await outboxDb.execute(s);
    }
    replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await replica.execute(
      'CREATE TABLE local_dies (id INTEGER PRIMARY KEY, tool_code TEXT, raw_payload_json TEXT)',
    );
    await replica.execute(
      'CREATE TABLE local_machines (id INTEGER PRIMARY KEY, name TEXT, raw_payload_json TEXT)',
    );
    await replica.insert('local_dies', {
      'id': 50,
      'tool_code': 'D-50',
      'raw_payload_json': jsonEncode({
        'id': '50',
        'name': 'D-50',
        'toolCode': 'D-50',
        'status': 'ready',
        'ownership': 'inHouse',
        'createdAt': '2026-12-01T00:00:00.000Z',
        'updatedAt': '2026-12-01T00:00:00.000Z',
      }),
    });
    await replica.insert('local_machines', {
      'id': 60,
      'name': 'Press 1',
      'raw_payload_json': jsonEncode({
        'id': '60',
        'name': 'Press 1',
        'assetId': 'M-60',
        'status': 'active',
        'createdAt': '2026-12-01T00:00:00.000Z',
        'updatedAt': '2026-12-01T00:00:00.000Z',
      }),
    });

    final store = OutboxStore(outboxDb);
    engine = OutboxSyncEngine(
      store: store,
      client: api,
      uploadClient: storage,
      baseUrl: 'http://srv',
      runners: const {GenericUploadStep.operationType: GenericUploadStep.run},
    );
    reader = ReplicaReader(
      replica: () async => replica,
      isHydrated: () => true,
      freshness: ReplicaFreshness(),
      overlay: PendingOverlay(
        store: () async => store,
        replicaCursor: () async => 80,
      ),
    );
  });

  tearDown(() async {
    await engine.drain();
    engine.dispose();
    await outboxDb.close();
    await replica.close();
  });

  test('die photos and die-maker {ref:} queue and drain; delete machine/die queue and handle refusal', () async {
    final apiDies = ApiDieRepository(useMockResponses: false);
    final apiMachines = ApiMachineRepository(useMockResponses: false);
    final dies = LocalFirstDieRepository(
      remote: _NoDies(),
      replica: () async => replica,
      isHydrated: () => true,
      fromJson: apiDies.dieFromJson,
      toJson: apiDies.dieToJson,
      outbox: () => engine,
      reader: reader,
      clock: () => DateTime.utc(2026, 12, 9, 12),
    );
    final machines = LocalFirstMachineRepository(
      remote: _NoMachines(),
      replica: () async => replica,
      isHydrated: () => true,
      fromJson: apiMachines.machineFromJson,
      toJson: apiMachines.machineToJson,
      outbox: () => engine,
      reader: reader,
      clock: () => DateTime.utc(2026, 12, 9, 12),
    );

    final makerEntry = await engine.record(
      operationType: 'dieMakers.create',
      method: 'POST',
      endpoint: '/api/die-makers',
      body: const {'name': 'Offline Toolworks'},
    );
    // Q6: a machine group made here, not sent yet.
    final machineGroupEntry = await engine.record(
      operationType: 'groups.create',
      method: 'POST',
      endpoint: '/api/groups',
      body: const {'name': 'Presses', 'groupType': 'machine'},
    );
    final photoRef = await GenericUploadStep.queue(
      engine,
      bytes: Uint8List.fromList([1, 2, 3]),
      fileName: 'die.png',
      contentType: 'image/png',
      label: 'Die photo',
    );
    final savedDie = await dies.saveDie(
      Die(
        id: '',
        name: 'D-99',
        toolCode: 'D-99',
        photoUrls: [photoRef],
        operationalNotes: '',
        compatibleMachineGroupIds: [machineGroupEntry.tempId, 3],
        dieMakerId: makerEntry.tempId,
        status: DieStatus.ready,
        ownership: DieOwnership.inHouse,
        createdAt: DateTime(2026, 12, 9),
        updatedAt: DateTime(2026, 12, 9),
      ),
    );
    expect(savedDie.photoUrls, [photoRef]);

    refuseDieDelete = true;
    await dies.deleteDie('50');
    await machines.deleteMachine('60');
    expect((await dies.fetchDies()).any((d) => d.id == '50'), isFalse);
    expect((await machines.fetchMachines()).any((m) => m.id == '60'), isFalse);

    reachable = true;
    await engine.flushNow();
    expect(
      [for (final r in received) '${r.method} ${r.url.path}'],
      [
        'POST /api/die-makers',
        'POST /api/groups',
        'POST /api/upload/generic',
        'PUT /k/die-photo',
        'POST /api/dies',
        'DELETE /api/dies/50',
        'DELETE /api/machines/60',
      ],
    );
    final dieBody = jsonDecode(
      received.firstWhere((r) => '${r.method} ${r.url.path}' == 'POST /api/dies').body,
    ) as Map<String, dynamic>;
    expect(dieBody['photoUrls'], ['https://files.test/k/die-photo']);
    expect(dieBody['dieMakerId'], 700);
    expect(dieBody['compatibleMachineGroupIds'], [701, 3],
        reason: 'the group the server made, not the temp id (Q6)');
    // Refused die delete brings D-50 back into the list.
    expect((await dies.fetchDies()).any((d) => d.id == '50'), isTrue);
  });
}
