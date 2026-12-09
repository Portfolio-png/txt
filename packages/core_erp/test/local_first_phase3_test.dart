import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/core/media/file_cache.dart';
import 'package:core_erp/core/sync/generic_upload_step.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/core/sync/replica_freshness.dart';
import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:core_erp/features/die_makers/data/die_maker_repository.dart';
import 'package:core_erp/features/die_makers/data/local_first_die_maker_repository.dart';
import 'package:core_erp/features/die_makers/domain/die_maker.dart';
import 'package:core_erp/features/items/data/repositories/item_repository.dart';
import 'package:core_erp/features/items/data/repositories/local_first_item_repository.dart';
import 'package:core_erp/features/process_routes/data/local_process_route_store.dart';
import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/process_routes/domain/part_route.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Docs/architecture/18-local-first-writes.md, Phase 3: die makers and
// process stages/routes open and save from this computer.

class _NoDieMakers implements DieMakerRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Network is unreachable');
}

class _NoItems implements ItemRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Network is unreachable');
}

class _Server {
  bool reachable = false;
  int changelog = 60;
  int nextId = 800;
  final List<http.Request> received = <http.Request>[];

  http.Response _answer(Map<String, dynamic> json, [int status = 200]) {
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
    final method = request.method;
    final body = request.body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(request.body) as Map<String, dynamic>;

    if (path == '/api/upload/generic') {
      return _answer({
        'success': true,
        'intent': {
          'upload': {
            'uploadUrl': 'https://storage.test/k/maker-logo',
            'headers': {'Content-Type': body['contentType']},
            'objectKey': 'k/maker-logo',
            'viewUrl': 'https://files.test/k/maker-logo',
          },
        },
      });
    }
    if (method == 'DELETE') return _answer({'success': true});
    if (path == '/api/die-makers') {
      final id = nextId++;
      return _answer({'success': true, 'dieMaker': {...body, 'id': id}});
    }
    if (path.startsWith('/api/die-makers/')) {
      final id = int.parse(path.split('/').last);
      return _answer({'success': true, 'dieMaker': {...body, 'id': id}});
    }
    if (path == '/api/process-stages') {
      final id = nextId++;
      return _answer({
        'success': true,
        'stage': {
          'id': id,
          'code': 'bending',
          'name': body['name'],
          'position': 2,
          'active': 1,
        },
      }, 201);
    }
    if (RegExp(r'^/api/items/\d+/routes$').hasMatch(path)) {
      return _answer({'success': true, 'routes': const []});
    }
    return _answer({'success': true});
  });

  late final MockClient storage = MockClient((request) async {
    if (!reachable) throw const SocketException('Network is unreachable');
    received.add(request);
    return http.Response('', 200);
  });

  List<String> get calls => [for (final r in received) '${r.method} ${r.url.path}'];

  Map<String, dynamic> sent(String call) =>
      jsonDecode(
            received.firstWhere((r) => '${r.method} ${r.url.path}' == call).body,
          )
          as Map<String, dynamic>;
}

void main() {
  late Database outboxDb;
  late Database replica;
  late _Server server;
  late OutboxSyncEngine engine;
  late ReplicaReader reader;
  late LocalFirstDieMakerRepository dieMakers;
  late LocalFirstItemRepository items;
  late ProcessRouteService routes;

  setUp(() async {
    FileCache.instance.useDirectory(null);
    sqfliteFfiInit();
    outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in OutboxStore.schemaStatements) {
      await outboxDb.execute(s);
    }
    replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await replica.execute(
      'CREATE TABLE local_die_makers (id INTEGER PRIMARY KEY, name TEXT, is_archived INTEGER DEFAULT 0, raw_payload_json TEXT)',
    );
    await replica.execute(
      'CREATE TABLE local_dies (id INTEGER PRIMARY KEY, tool_code TEXT, raw_payload_json TEXT)',
    );
    await replica.execute(
      'CREATE TABLE local_process_stages (id INTEGER PRIMARY KEY, name TEXT, position INTEGER DEFAULT 0, active INTEGER DEFAULT 1, raw_payload_json TEXT)',
    );
    await replica.execute(
      'CREATE TABLE local_items (id INTEGER PRIMARY KEY, name TEXT, is_archived INTEGER DEFAULT 0, raw_payload_json TEXT)',
    );

    await replica.insert('local_die_makers', {
      'id': 5,
      'name': 'Sharma Tools',
      'is_archived': 0,
      'raw_payload_json': jsonEncode({
        'id': 5,
        'name': 'Sharma Tools',
        'isArchived': false,
        'usageCount': 0,
      }),
    });
    await replica.insert('local_die_makers', {
      'id': 6,
      'name': 'Old Tools',
      'is_archived': 1,
      'raw_payload_json': jsonEncode({
        'id': 6,
        'name': 'Old Tools',
        'isArchived': true,
        'usageCount': 1,
      }),
    });
    await replica.insert('local_dies', {
      'id': 70,
      'tool_code': 'D-70',
      'raw_payload_json': jsonEncode({
        'id': 70,
        'toolCode': 'D-70',
        'dieMakerId': 6,
      }),
    });
    await replica.insert('local_process_stages', {
      'id': 1,
      'name': 'Cutting',
      'position': 1,
      'active': 1,
      'raw_payload_json': jsonEncode({
        'id': 1,
        'code': 'cutting',
        'name': 'Cutting',
        'position': 1,
        'repeatable': false,
        'active': true,
        'uses': 1,
      }),
    });
    await replica.insert('local_process_stages', {
      'id': 2,
      'name': 'Unused Stage',
      'position': 2,
      'active': 1,
      'raw_payload_json': jsonEncode({
        'id': 2,
        'code': 'unused',
        'name': 'Unused Stage',
        'position': 2,
        'repeatable': false,
        'active': true,
        'uses': 0,
      }),
    });
    await replica.insert('local_items', {
      'id': 101,
      'name': 'Bracket',
      'is_archived': 0,
      'raw_payload_json': jsonEncode({
        'id': 101,
        'name': 'Bracket',
        'dieRawPlans': const <Object>[],
        'routes': [
          {
            'id': 11,
            'partId': 101,
            'version': 1,
            'status': 'active',
            'name': 'Bracket pipeline',
            'note': '',
            // The server's own shape (modules/process_routes/service.js
            // stepsFor): stage_id, which the in-use count missed (Q2).
            'steps': [
              {
                'seq': 1,
                'stage_id': 1,
                'stage_code': 'cutting',
                'stage_name': 'Cutting',
              },
            ],
          },
        ],
      }),
    });
    await replica.insert('local_items', {
      'id': 102,
      'name': 'Washer',
      'is_archived': 0,
      'raw_payload_json': jsonEncode({
        'id': 102,
        'name': 'Washer',
        'dieRawPlans': const <Object>[],
        'routes': const <Object>[],
      }),
    });

    server = _Server();
    final store = OutboxStore(outboxDb);
    engine = OutboxSyncEngine(
      store: store,
      client: server.api,
      uploadClient: server.storage,
      baseUrl: 'http://srv',
      runners: const {GenericUploadStep.operationType: GenericUploadStep.run},
    );
    reader = ReplicaReader(
      replica: () async => replica,
      isHydrated: () => true,
      freshness: ReplicaFreshness(),
      overlay: PendingOverlay(
        store: () async => store,
        replicaCursor: () async => 60,
      ),
    );
    dieMakers = LocalFirstDieMakerRepository(
      remote: _NoDieMakers(),
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      reader: reader,
      clock: () => DateTime.utc(2026, 12, 9, 12),
    );
    items = LocalFirstItemRepository(
      remote: _NoItems(),
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      reader: reader,
      clock: () => DateTime.utc(2026, 12, 9, 12),
    );
    final routeStore = LocalProcessRouteStore(
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      reader: reader,
    );
    routes = ProcessRouteService(
      client: server.api,
      baseUrl: 'http://srv',
      localRoutes: items.localRoutes,
      recordRoutes: items.recordRoutes,
      localStages: routeStore.stages,
      recordStageCreate: routeStore.createStage,
      recordStageRetire: routeStore.retireStage,
      localStandingRoutes: routeStore.standingRoutes,
    );
  });

  tearDown(() async {
    await engine.drain();
    engine.dispose();
    await outboxDb.close();
    await replica.close();
  });

  test('Die makers: local list, duplicate guard, queued create/edit with logo, archive vs delete', () async {
    expect((await dieMakers.list()).map((m) => m.name), ['Sharma Tools']);
    expect((await dieMakers.list(includeArchived: true)).length, 2);

    await expectLater(
      dieMakers.create(const DieMakerInput(name: 'sharma tools')),
      throwsA(isA<DieMakerException>().having((e) => e.isDuplicate, 'dup', isTrue)),
    );

    final logoRef = await GenericUploadStep.queue(
      engine,
      bytes: Uint8List.fromList([9, 8, 7]),
      fileName: 'logo.png',
      contentType: 'image/png',
      label: 'Maker logo',
    );
    final made = await dieMakers.create(
      DieMakerInput(name: 'Apex Dies', logoUrl: logoRef),
    );
    expect(made.id, isNegative);

    final edited = await dieMakers.update(
      DieMakerInput(id: made.id, phone: '900099'),
    );
    expect(edited.phone, '900099');

    // Maker 6 is used by die 70 -> archive (restored here then removed -> archived).
    expect(await dieMakers.remove(6), isTrue);
    // Maker 5 is unused -> deleted.
    expect(await dieMakers.remove(5), isFalse);
    expect(
      (await dieMakers.list()).map((m) => m.name),
      ['Apex Dies'],
    );

    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, [
      'POST /api/upload/generic',
      'PUT /k/maker-logo',
      'POST /api/die-makers',
      'PATCH /api/die-makers/800',
      'DELETE /api/die-makers/6',
      'DELETE /api/die-makers/5',
    ]);
    expect(
      server.sent('POST /api/die-makers')['logoUrl'],
      'https://files.test/k/maker-logo',
    );
  });

  test('Process routes & stages: offline reads, stage add/retire guards, route save with {ref:} stage', () async {
    expect((await routes.stages()).map((s) => s.name), ['Cutting', 'Unused Stage']);
    expect((await routes.activeRoute(101))?.steps.first.stageName, 'Cutting');
    expect((await routes.standingRoutes()).map((r) => r.partId), [101]);

    // Duplicate existing active stage returns it without queueing a duplicate.
    final same = await routes.createStage('  cutting ');
    expect(same.id, 1);

    // Stage used by item 101's active route cannot be retired offline.
    await expectLater(
      routes.retireStage(1),
      throwsA(isA<ProcessRouteException>().having((e) => e.code, 'code', 'stage_in_use')),
    );

    await routes.retireStage(2);
    expect((await routes.stages()).map((s) => s.name), ['Cutting']);

    final addedStage = await routes.createStage('Bending');
    expect(addedStage.id, isNegative);

    final savedRoutes = await routes.save(102, [
      RouteStep(stageId: addedStage.id, seq: 1, stageName: 'Bending'),
    ]);
    expect(savedRoutes.single.steps.single.stageId, addedStage.id);
    expect((await routes.activeRoute(102))?.steps.single.stageName, 'Bending');

    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, [
      'DELETE /api/process-stages/2',
      'POST /api/process-stages',
      'POST /api/items/102/routes',
    ]);
    expect(
      (server.sent('POST /api/items/102/routes')['steps'] as List).first['stageId'],
      800,
    );
  });
}
