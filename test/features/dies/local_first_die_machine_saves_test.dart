import 'dart:convert';
import 'dart:io';

import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/core/sync/queued_save.dart';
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
import 'package:paper/features/machines/domain/machine.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Docs/architecture/18-local-first-writes.md, Phase 1: a die or a machine
// made beside its part on the item sheet is saved on this computer and sent by
// the queue — the Save does not wait on the server for it.

/// Every direct network ask, across both fakes.
final List<Symbol> _asked = <Symbol>[];

/// Fails the test if anything asks the network directly.
class _NoDies implements DieRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) {
    _asked.add(invocation.memberName);
    throw const SocketException('Network is unreachable');
  }
}

class _NoMachines implements MachineRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) {
    _asked.add(invocation.memberName);
    throw const SocketException('Network is unreachable');
  }
}

Die _die(String id, String code, {int? clientId}) => Die(
  id: id,
  name: code,
  toolCode: code,
  photoUrls: const [],
  operationalNotes: '',
  compatibleMachineGroupIds: const [],
  clientId: clientId,
  status: DieStatus.ready,
  ownership: DieOwnership.inHouse,
  createdAt: DateTime(2026, 12, 1),
  updatedAt: DateTime(2026, 12, 1),
);

Machine _machine(String id, String asset, {int? groupId}) => Machine(
  id: id,
  name: asset,
  assetId: asset,
  primaryPhotoUrl: '',
  groupId: groupId ?? 60,
  makeModel: '',
  serialNumber: '',
  status: MachineStatus.active,
  createdAt: DateTime(2026, 12, 1),
  updatedAt: DateTime(2026, 12, 1),
);

/// The server's payload: its id as text, and its own dates — what a save
/// sends has neither.
Map<String, dynamic> _stamped(Map<String, dynamic> json) => {
  ...json,
  'id': '${json['id']}',
  'createdAt': '2026-12-01T00:00:00.000Z',
  'updatedAt': '2026-12-01T00:00:00.000Z',
};

void main() {
  late Database outboxDb;
  late Database replica;
  late OutboxSyncEngine engine;
  late ReplicaReader reader;
  late List<http.Request> received;
  late bool reachable;
  var nextId = 901;

  // Both answer with the id as text, as the real server does.
  final server = MockClient((request) async {
    if (!reachable) throw const SocketException('Network is unreachable');
    received.add(request);
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    final path = request.url.path;
    final field = switch (path) {
      '/api/clients' => 'client',
      '/api/groups' => 'group',
      '/api/dies' => 'die',
      '/api/machines' => 'machine',
      _ => null,
    };
    if (field == null) return http.Response('{"success":false}', 404);
    final id = body['id'] ?? nextId++;
    return http.Response(
      jsonEncode({
        'success': true,
        field: {...body, 'id': field == 'die' || field == 'machine' ? '$id' : id},
      }),
      200,
      headers: {'x-paper-change-id': '${nextId + 100}'},
    );
  });

  final api = ApiDieRepository(useMockResponses: false);
  final machines = ApiMachineRepository(useMockResponses: false);

  setUp(() async {
    sqfliteFfiInit();
    nextId = 901;
    reachable = false;
    received = <http.Request>[];
    outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final statement in OutboxStore.schemaStatements) {
      await outboxDb.execute(statement);
    }
    replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final table in const ['local_dies', 'local_machines']) {
      await replica.execute(
        'CREATE TABLE $table (id INTEGER PRIMARY KEY, name TEXT, '
        'is_archived INTEGER DEFAULT 0, raw_payload_json TEXT)',
      );
    }
    await replica.insert('local_dies', {
      'id': 4,
      'name': 'D-4',
      'raw_payload_json': jsonEncode(_stamped(api.dieToJson(_die('4', 'D-4')))),
    });
    await replica.insert('local_machines', {
      'id': 5,
      'name': 'J-1',
      'raw_payload_json': jsonEncode(_stamped(machines.machineToJson(_machine('5', 'J-1')))),
    });
    final store = OutboxStore(outboxDb);
    engine = OutboxSyncEngine(store: store, client: server, baseUrl: 'http://srv');
    reader = ReplicaReader(
      replica: () async => replica,
      isHydrated: () => true,
      freshness: ReplicaFreshness(),
      overlay: PendingOverlay(store: () async => store, replicaCursor: () async => 0),
    );
    _asked.clear();
  });

  tearDown(() async {
    engine.dispose();
    await outboxDb.close();
    await replica.close();
  });

  LocalFirstDieRepository dies() => LocalFirstDieRepository(
    remote: _NoDies(),
    replica: () async => replica,
    isHydrated: () => true,
    fromJson: api.dieFromJson,
    toJson: api.dieToJson,
    outbox: () => engine,
    reader: reader,
    clock: () => DateTime.utc(2026, 12, 8, 11),
  );

  LocalFirstMachineRepository machineRepo() => LocalFirstMachineRepository(
    remote: _NoMachines(),
    replica: () async => replica,
    isHydrated: () => true,
    fromJson: machines.machineFromJson,
    toJson: machines.machineToJson,
    outbox: () => engine,
    reader: reader,
    clock: () => DateTime.utc(2026, 12, 8, 11),
  );

  Future<int> waiting(String endpoint, String name) async => (await QueuedSave(engine).save(
    table: endpoint == '/api/clients' ? 'local_clients' : 'local_groups',
    operationType: 'test.create',
    method: 'POST',
    endpoint: endpoint,
    body: {'name': name},
    row: (_) => {'name': name},
    label: name,
  )).tempId;

  test('a new die saves with the line down, for a company still waiting, '
      'and is numbered from the server\'s text id', () async {
    final company = await waiting('/api/clients', 'Bharat');
    final saved = await dies().saveDie(_die('', 'D-9', clientId: company));
    expect(int.parse(saved.id), isNegative);
    expect(saved.toolCode, 'D-9');
    expect((await dies().fetchDies()).map((d) => d.toolCode), containsAll(['D-4', 'D-9']));
    await expectLater(
      dies().saveDie(_die('', 'd-4')),
      throwsA(isA<DieSaveException>().having(
        (e) => e.code, 'code', 'die_tool_code_duplicate',
      )),
    );
    expect(_asked, isEmpty);

    reachable = true;
    await engine.flushNow();
    expect([for (final r in received) r.url.path], ['/api/clients', '/api/dies']);
    final die = jsonDecode(received.last.body) as Map<String, dynamic>;
    expect(die['id'], isNull, reason: 'a new die');
    expect(die['clientId'], 901);
    expect(await QueuedSave(engine).ref(saved.id), 902,
        reason: 'a part linking it names the server\'s die');
  });

  test('an edit to a held die keeps its id; a machine saves the same way', () async {
    final edited = await dies().saveDie(_die('4', 'D-4A'));
    expect(edited.id, '4');
    expect((await dies().getDie('4')).toolCode, 'D-4A');

    final group = await waiting('/api/groups', 'Presses');
    final press = await machineRepo().saveMachine(_machine('', 'J-2', groupId: group));
    expect(int.parse(press.id), isNegative);
    await expectLater(
      machineRepo().saveMachine(_machine('', ' j-1 ')),
      throwsA(isA<MachineSaveException>().having(
        (e) => e.code, 'code', 'machine_asset_id_duplicate',
      )),
    );
    expect(_asked, isEmpty);

    reachable = true;
    await engine.flushNow();
    expect([for (final r in received) r.url.path],
        ['/api/dies', '/api/groups', '/api/machines']);
    expect((jsonDecode(received.first.body) as Map)['id'], 4);
    expect((jsonDecode(received.last.body) as Map)['groupId'], 901);
  });
}
