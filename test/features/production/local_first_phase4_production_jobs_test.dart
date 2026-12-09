import 'dart:convert';
import 'dart:io';

import 'package:core_erp/core/database/local_database_helper.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:paper/features/jobs/data/jobs_repository.dart';
import 'package:paper/features/jobs/data/local_first_jobs_repository.dart';
import 'package:paper/features/production_pipelines/data/repositories/local_first_pipeline_run_repository.dart';
import 'package:paper/features/production_pipelines/data/repositories/pipeline_run_repository.dart';
import 'package:paper/features/production_pipelines/domain/material_batch.dart';
import 'package:paper/features/production_pipelines/domain/material_flow.dart';
import 'package:paper/features/production_pipelines/domain/node_run_status.dart';
import 'package:paper/features/production_pipelines/domain/pipeline_template.dart';
import 'package:paper/features/production_pipelines/domain/process_node.dart';
import 'package:paper/features/production_pipelines/domain/stock_source.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _OfflinePipelineRemote implements PipelineRunRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Network is unreachable');
}

class _OfflineJobsRemote implements JobsRepository {
  @override
  String get baseUrl => 'http://srv';

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Network is unreachable');
}

void main() {
  late Database replica;
  late Database outboxDb;
  late OutboxSyncEngine engine;
  late PendingOverlay overlay;
  late LocalFirstPipelineRunRepository pipelines;
  late LocalFirstJobsRepository jobsRepo;
  late List<http.Request> received;
  var reachable = false;
  var changelog = 300;

  http.Response jsonResponse(Map<String, dynamic> body, [int status = 200]) {
    changelog += 1;
    return http.Response(
      jsonEncode(body),
      status,
      headers: <String, String>{'X-Paper-Change-Id': '$changelog'},
    );
  }

  setUp(() async {
    sqfliteFfiInit();
    replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in LocalDatabaseHelper.schemaStatements) {
      await replica.execute(s);
    }
    outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in OutboxStore.schemaStatements) {
      await outboxDb.execute(s);
    }
    received = <http.Request>[];
    reachable = false;

    await replica.insert('local_pipeline_templates', <String, Object?>{
      'id': 'tpl-1',
      'name': 'Existing Flow',
      'status': 'active',
      'raw_payload_json': jsonEncode(<String, dynamic>{
        'id': 'tpl-1',
        'name': 'Existing Flow',
        'description': '',
        'stageLabels': <String>['Cut'],
        'laneLabels': <String>['Main'],
        'nodes': <dynamic>[
          <String, dynamic>{
            'id': 'n-1',
            'stageIndex': 0,
            'laneIndex': 0,
            'name': 'Cutting',
            'machine': 'Press 1',
            'dieId': '',
            'processType': 'Cut',
            'inputs': <String>[],
            'outputs': <String>[],
            'durationHours': 1.0,
          },
        ],
        'flows': <dynamic>[],
        'status': 'active',
      }),
    });
    await replica.insert('local_freelancer_jobs', <String, Object?>{
      'id': 11,
      'batch_id': null,
      'status': 'pending',
      'raw_payload_json': jsonEncode(<String, dynamic>{
        'id': 11,
        'batch_id': null,
        'item_id': 5,
        'quantity': 100,
        'status': 'pending',
        'payout_balance': 0.0,
        'created_at': '2026-12-01T00:00:00.000Z',
        'rejected_quantity': 0.0,
        'rejection_note': '',
      }),
    });

    var clock = DateTime.utc(2026, 12, 9, 10);
    String createdRunId = '';
    final client = MockClient((request) async {
      if (!reachable) throw const SocketException('offline');
      received.add(request);
      final key = '${request.method} ${request.url.path}';
      if (key == 'POST /runs') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        createdRunId = '${body['id']}';
        return jsonResponse(<String, dynamic>{
          'success': true,
          'run': <String, dynamic>{
            'id': createdRunId,
            'templateId': body['templateId'],
            'templateVersion': 1,
            'name': body['name'],
            'status': 'planned',
            'overrides': <String, dynamic>{},
            'nodeStatuses': <String, dynamic>{'n-1': 'pending'},
            'attachedBarcodeInputs': <String, dynamic>{},
            'createdAt': '2026-12-09T10:00:00.000Z',
          },
        }, 201);
      }
      if (key == 'PUT /runs/$createdRunId/node-status' ||
          key == 'POST /runs/$createdRunId/barcodes' ||
          key == 'PUT /runs/$createdRunId/node-metrics' ||
          key == 'PUT /runs/$createdRunId/batches') {
        return jsonResponse(<String, dynamic>{
          'success': true,
          'run': <String, dynamic>{
            'id': createdRunId,
            'templateId': 'tpl-1',
            'templateVersion': 1,
            'name': 'Shift A',
            'status': 'in_progress',
            'overrides': <String, dynamic>{},
            'nodeStatuses': <String, dynamic>{'n-1': 'running'},
            'attachedBarcodeInputs': <String, dynamic>{},
            'createdAt': '2026-12-09T10:00:00.000Z',
          },
        });
      }
      if (key == 'DELETE /runs/$createdRunId') {
        return jsonResponse(<String, dynamic>{'success': true});
      }
      return switch (key) {
        'POST /templates' => jsonResponse(<String, dynamic>{
          'success': true,
          'template': <String, dynamic>{'id': 'tpl-offline', 'name': 'Offline Flow', 'status': 'draft'},
        }, 201),
        'POST /api/production-scrap' => jsonResponse(<String, dynamic>{'success': true}),
        'POST /api/employees' => jsonResponse(<String, dynamic>{'success': true, 'employee': <String, dynamic>{'id': 901, 'name': 'Ramesh'}}, 201),
        'POST /api/freelancer-jobs' => jsonResponse(<String, dynamic>{
          'success': true,
          'job': <String, dynamic>{
            'id': 911, 'batch_id': null, 'item_id': 5, 'quantity': 50, 'status': 'pending',
            'payout_balance': 0.0, 'created_at': '2026-12-09T10:00:00.000Z',
          },
        }),
        'POST /api/freelancer-jobs/batches' => jsonResponse(<String, dynamic>{
          'success': true,
          'batch': <String, dynamic>{
            'id': 921, 'freelancer_id': 901, 'batch_number': 'BATCH-921',
            'status': 'assigned', 'created_at': '2026-12-09T10:00:00.000Z', 'updated_at': '2026-12-09T10:00:00.000Z',
          },
        }),
        'PUT /api/freelancer-jobs/911' => jsonResponse(<String, dynamic>{
          'success': true,
          'job': <String, dynamic>{
            'id': 911, 'batch_id': 921, 'item_id': 5, 'quantity': 50, 'status': 'completed',
            'payout_balance': 0.0, 'created_at': '2026-12-09T10:00:00.000Z',
          },
        }),
        'DELETE /api/freelancer-jobs/11' => jsonResponse(<String, dynamic>{'success': true}),
        _ => throw UnimplementedError('Unexpected request: $key'),
      };
    });

    engine = OutboxSyncEngine(
      store: OutboxStore(outboxDb),
      client: client,
      baseUrl: 'http://srv',
      now: () => clock = clock.add(const Duration(seconds: 1)),
    );
    overlay = PendingOverlay(store: () async => engine.store);
    pipelines = LocalFirstPipelineRunRepository(
      remote: _OfflinePipelineRemote(),
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      overlay: overlay,
      clock: () => clock,
    );
    jobsRepo = LocalFirstJobsRepository(
      remote: _OfflineJobsRemote(),
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      overlay: overlay,
      clock: () => clock,
    );
  });

  tearDown(() async {
    engine.dispose();
    await replica.close();
    await outboxDb.close();
  });

  test('pipeline templates & runs read from replica and queue start/status/barcodes/metrics/batches/scrap/delete offline', () async {
    expect((await pipelines.getTemplates()).single.name, 'Existing Flow');

    await pipelines.createTemplate(
      const PipelineTemplate(
        id: 'tpl-offline',
        name: 'Offline Flow',
        description: '',
        stageLabels: <String>['Stage 1'],
        laneLabels: <String>['Main'],
        nodes: <ProcessNode>[],
        flows: <MaterialFlow>[],
      ),
    );
    expect((await pipelines.getTemplates()).map((t) => t.id), containsAll(<String>['tpl-1', 'tpl-offline']));

    final run = await pipelines.createRun('tpl-1', name: 'Shift A', orderNo: 'ORD-1');
    expect(run.id, startsWith('run-'));
    expect(run.nodeStatuses['n-1'], NodeRunStatus.pending);

    final running = await pipelines.updateNodeStatus(
      runId: run.id,
      nodeId: 'n-1',
      status: NodeRunStatus.active,
    );
    expect(running.status, 'in_progress');
    expect(running.nodeStatuses['n-1'], NodeRunStatus.active);

    final attached = await pipelines.attachQuantityToRunNode(
      runId: run.id,
      nodeId: 'n-1',
      itemId: 5,
      variationLeafNodeId: 0,
      quantity: 12,
      allocations: const <StockAllocation>[StockAllocation(barcode: 'MAT-1', quantity: 12)],
    );
    expect(attached.attachedBarcodeInputs['n-1']!.single.barcode, 'MAT-1');

    await pipelines.updateNodeMetrics(
      runId: run.id,
      nodeId: 'n-1',
      metrics: const <String, dynamic>{'output': 10},
    );
    await pipelines.saveBatches(
      runId: run.id,
      batches: const <MaterialBatch>[],
    );
    await pipelines.logProductionScrap(
      runId: run.id,
      nodeId: 'n-1',
      materialBarcode: 'MAT-1',
      scrapQty: 2,
    );
    expect((await pipelines.getRun(run.id))!.nodeMetrics['n-1']?['output'], 10);

    await pipelines.deleteRun(run.id);
    expect(await pipelines.getRun(run.id), isNull);

    reachable = true;
    await engine.flushNow();
    expect(
      [for (final r in received) '${r.method} ${r.url.path}'],
      <String>[
        'POST /templates',
        'POST /runs',
        'PUT /runs/${run.id}/node-status',
        'POST /runs/${run.id}/barcodes',
        'PUT /runs/${run.id}/node-metrics',
        'PUT /runs/${run.id}/batches',
        'POST /api/production-scrap',
        'DELETE /runs/${run.id}',
      ],
    );
  });

  test('jobs & batches read from replica, queue create/assign/status/delete with {ref:} and OutboxPreview.also', () async {
    final empEntry = await engine.record(
      operationType: 'departments.employees.create',
      method: 'POST',
      endpoint: '/api/employees',
      body: const <String, dynamic>{'name': 'Ramesh'},
    );

    final createdJob = await jobsRepo.createJob(5, 50);
    expect(createdJob.id, isNegative);

    final batch = await jobsRepo.createBatch(empEntry.tempId, <int>[createdJob.id]);
    expect(batch.id, isNegative);

    // OutboxPreview.also updated the job's batchId locally right away.
    var board = await jobsRepo.getJobsData();
    final assignedJob = board.jobs.firstWhere((j) => j.id == createdJob.id);
    expect(assignedJob.batchId, batch.id);

    await jobsRepo.updateJobStatus(createdJob.id, 'completed');
    await jobsRepo.deleteJob(11);

    board = await jobsRepo.getJobsData();
    expect(board.jobs.any((j) => j.id == 11), isFalse);
    expect(board.jobs.firstWhere((j) => j.id == createdJob.id).status, 'completed');

    reachable = true;
    await engine.flushNow();
    expect(
      [for (final r in received) '${r.method} ${r.url.path}'],
      const <String>[
        'POST /api/employees',
        'POST /api/freelancer-jobs',
        'POST /api/freelancer-jobs/batches',
        'PUT /api/freelancer-jobs/911',
        'DELETE /api/freelancer-jobs/11',
      ],
    );
    final batchBody = jsonDecode(
      received.firstWhere((r) => r.url.path == '/api/freelancer-jobs/batches').body,
    ) as Map<String, dynamic>;
    expect(batchBody['freelancer_id'], 901);
    expect(batchBody['job_ids'], <int>[911]);
  });
}
