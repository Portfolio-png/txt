import 'dart:convert';
import 'dart:io';

import 'package:core_erp/core/database/local_database_helper.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/process_routes/domain/stage_pipeline.dart';
import 'package:core_erp/features/work_orders/data/work_order_repository.dart';
import 'package:core_erp/features/work_orders/domain/work_order_models.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/cnc_order_part_panel.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/job_pipeline.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/order_pipeline_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final StagePipeline _standard = StagePipeline(
  id: 1,
  name: 'Standard',
  isDefault: true,
  stages: [
    for (final (i, name) in const [
      'Material processing',
      'Pre-processing',
      'Turning',
      'Milling',
      'Drilling',
      'Polishing',
      'Post-processing',
    ].indexed)
      PipelineStage(
        seq: i + 1,
        stageId: 10 + i,
        code: name.toLowerCase().replaceAll(' ', '-'),
        name: name,
      ),
  ],
);

const WorkOrderRecord _bare = WorkOrderRecord(
  id: 21,
  woNo: 'WO-21',
  orderItemId: 9,
  orderNo: 'ORD-9',
  itemId: 4,
  itemName: 'Flange',
  targetQty: 10,
);

/// The ids of the stages named.
Set<int> _ids(List<String> names) => {
  for (final s in _standard.stages)
    if (names.contains(s.name)) s.stageId,
};

/// d = done, i = where it is, w = to come, s = left out: as the server's own
/// test says it.
String _at(WorkOrderRecord job) => [
  for (final s in job.stages)
    s.isDone
        ? 'd'
        : s.isCurrent
        ? 'i'
        : s.isSkipped
        ? 's'
        : 'w',
].join();

Finder _key(String key) => find.byKey(ValueKey<String>(key));

/// One job kept in memory, moved by the model's own rules.
class _Repo implements WorkOrderRepository {
  _Repo(this.job);

  WorkOrderRecord job;
  final List<int> moves = <int>[];

  @override
  Future<List<WorkOrderRecord>> listWorkOrders({
    String status = '',
    int? machineId,
    String search = '',
  }) async => [job];

  @override
  Future<WorkOrderRecord> moveToStage(int id, int seq) async {
    moves.add(seq);
    return job = job.withStage(seq, updatedAt: '2026-12-14T09:00:00Z');
  }

  @override
  Future<WorkOrderRecord> skipStages(int id, Set<int> stageIds) async =>
      job = job.withSkipped(stageIds, updatedAt: '2026-12-14T09:00:00Z');

  @override
  Future<WorkOrderRecord> setPipeline(int id, StagePipeline pipeline) async =>
      job = job.withPipeline(pipeline, updatedAt: '2026-12-14T09:00:00Z');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('a job in its pipeline, as the server works it out', () {
    final started = _bare.withPipeline(_standard, updatedAt: 'T1');

    test('it starts at the first stage, and a draft waits', () {
      expect(_at(started), 'iwwwwww');
      expect(started.currentStage!.startedAt, 'T1');
      expect(started.hasStarted, isTrue);
      final draft = _bare.withPipeline(_standard, start: false);
      expect(_at(draft), 'wwwwwww');
      expect(draft.hasStarted, isFalse);
    });

    test('it is moved on, back, and to the end', () {
      final second = started.withStage(2, updatedAt: 'T2');
      expect(_at(second), 'diwwwww');
      expect(second.stages.first.completedAt, 'T2');
      expect(_at(second.withStage(2, updatedAt: 'T3')), 'diwwwww');
      expect(
        second.withStage(2, updatedAt: 'T3').currentStage!.startedAt,
        'T2',
      );
      expect(_at(second.withStage(1, updatedAt: 'T3')), 'iwwwwww');
      final over = second.withStage(8, updatedAt: 'T3');
      expect(_at(over), 'ddddddd');
      expect(over.isFinished, isTrue);
      expect(over.currentStage, isNull);
      for (final bad in [0, 9]) {
        expect(() => started.withStage(bad), throwsStateError);
      }
    });

    test('a machine starting takes it to Turning, its last piece past it, '
        'and the floor never pulls it back', () {
      final onMachine = started.withMachinePieces(
        1,
        machineName: 'VMC 1',
        quantity: 10,
      );
      final cutting = onMachine.withProgress(
        machineId: 1,
        completedDelta: 4,
        updatedAt: 'T2',
      );
      expect(_at(cutting), 'ddiwwww');
      // Passed without being entered: no times, so it is never read as a
      // stage that took none.
      expect(cutting.stages[1].startedAt, isNull);
      expect(cutting.stages[1].completedAt, isNull);
      final made = cutting.withProgress(
        machineId: 1,
        completedDelta: 6,
        updatedAt: 'T3',
      );
      expect(_at(made), 'dddiwww');
      expect(made.isFinished, isFalse, reason: 'made is not sent');
      final polished = made.withStage(6, updatedAt: 'T4');
      expect(
        _at(polished.withProgress(machineId: 1, completedDelta: -1)),
        'dddddiw',
      );
    });

    test('gone or with no pipeline, it does not move', () {
      expect(() => _bare.withStage(1), throwsStateError);
      final gone = started
          .copyWith(status: WorkOrderStatus.dispatched)
          .withPipelineOver(updatedAt: 'T2');
      expect(_at(gone), 'ddddddd');
      expect(() => gone.withStage(1), throwsStateError);
      // A job with none is over when its pieces are made, as before.
      expect(_bare.copyWith(status: WorkOrderStatus.done).isFinished, isTrue);
    });

    test('a stage left out is passed over, and never counted', () {
      final some = _bare.withPipeline(
        _standard,
        skip: _ids(['Material processing', 'Turning', 'Drilling']),
        updatedAt: 'T1',
      );
      expect(_at(some), 'siswsww');
      expect(_at(some.withStage(3, updatedAt: 'T2')), 'sdsisww');
      expect(_at(some.withStage(5, updatedAt: 'T2')), 'sdsdsiw');
      final cutting = some
          .withMachinePieces(1, machineName: 'Lathe', quantity: 10)
          .withProgress(machineId: 1, completedDelta: 4, updatedAt: 'T2');
      expect(_at(cutting), 'sdsisww', reason: 'Milling is its first cut');
      expect(
        _at(cutting.withProgress(machineId: 1, completedDelta: 6)),
        'sdsdsiw',
      );
      final over = some.withStage(8, updatedAt: 'T3');
      expect(_at(over), 'sdsdsdd');
      expect(over.isFinished, isTrue);
    });

    test('a stage is left out or put back only while it is still to come', () {
      final at = started.withStage(3, updatedAt: 'T2');
      final some = at.withSkipped(_ids(['Milling', 'Drilling']));
      expect(_at(some), 'ddissww');
      expect(_at(some.withSkipped(_ids(['Drilling']))), 'ddiwsww');
      for (final (names, why) in [
        (['Turning'], 'already at or past Turning'),
        (['Pre-processing'], 'already at or past Pre-processing'),
        ([for (final s in _standard.stages) s.name], 'at least one stage'),
      ]) {
        expect(
          () => at.withSkipped(_ids(names)),
          throwsA(
            isA<StateError>().having((e) => e.message, 'why', contains(why)),
          ),
        );
      }
      expect(() => _bare.withSkipped(const {}), throwsStateError);
    });

    test('it survives being kept on this computer', () {
      final kept = WorkOrderRecord.fromJson(
        (jsonDecode(
                  jsonEncode(
                    started
                        .withStage(3)
                        .withSkipped(_ids(['Polishing']))
                        .toJson(),
                  ),
                )
                as Map)
            .cast<String, dynamic>(),
      );
      expect(_at(kept), 'ddiwwsw');
      expect(kept.pipelineName, 'Standard');
      expect(kept.pipelineId, 1);
    });
  });

  test('a stage finished with no connection waits in the queue', () async {
    sqfliteFfiInit();
    final replicaDb = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    for (final t in LocalDatabaseHelper.additiveTables) {
      for (final s in t.statements) {
        await replicaDb.execute(s);
      }
    }
    await replicaDb.insert('local_work_orders', <String, Object?>{
      'id': 21,
      'wo_no': 'WO-21',
      'order_item_id': 9,
      'status': 'queued',
      'updated_at': '2026-12-14T08:00:00Z',
      'raw_payload_json': jsonEncode(
        _bare.withPipeline(_standard, updatedAt: 'T1').toJson(),
      ),
    });
    final dir = await Directory.systemTemp.createTemp('wo_stage_test_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final store = await OutboxStore.openAt(
      '${dir.path}/outbox.db',
      factory: databaseFactoryFfi,
    );
    final offline = MockClient(
      (_) async => throw const SocketException('offline'),
    );
    final engine = OutboxSyncEngine(
      store: store,
      client: offline,
      baseUrl: 'http://localhost:8080',
    );
    final repo = LocalFirstWorkOrderRepository(
      remote: ApiWorkOrderRepository(client: offline, useMockResponses: false),
      replica: () async => replicaDb,
      isHydrated: () => true,
      outbox: () => engine,
      overlay: PendingOverlay(store: () async => store),
    );

    await repo.moveToStage(21, 2);
    await repo.moveToStage(21, 3);
    await repo.skipStages(21, _ids(['Milling']));
    expect(_at((await repo.listWorkOrders()).single), 'ddiswww');
    await expectLater(repo.moveToStage(21, 99), throwsStateError);
    await expectLater(repo.skipStages(21, _ids(['Turning'])), throwsStateError);
    final waiting = await store.unsettled();
    expect(waiting.map((e) => '${e.method} ${e.endpoint} ${e.payloadJson}'), [
      'PUT /api/work-orders/21/stage {"seq":2}',
      'PUT /api/work-orders/21/stage {"seq":3}',
      'PUT /api/work-orders/21/skipped-stages {"stageIds":[13]}',
    ]);

    engine.dispose();
    await replicaDb.close();
    await store.db.close();
  });

  Future<_Repo> pumpJob(WidgetTester tester, WorkOrderRecord job) async {
    tester.view.physicalSize = const Size(1500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _Repo(job);
    final jobs = WorkOrdersProvider(repository: repo);
    addTearDown(jobs.dispose);
    await jobs.loadWorkOrders();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<WorkOrdersProvider>.value(value: jobs),
          Provider<ProcessRouteService>(
            create: (_) =>
                ProcessRouteService(baseUrl: '', useMockResponses: true),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer<WorkOrdersProvider>(
              builder: (_, jobs, _) =>
                  JobPipelineView(job: jobs.workOrders.single),
            ),
          ),
        ),
      ),
    );
    return repo;
  }

  testWidgets('a job\'s stage is finished with one button, and can be put '
      'anywhere', (tester) async {
    final repo = await pumpJob(
      tester,
      _bare.withPipeline(_standard, updatedAt: '2026-12-14T05:00:00Z'),
    );
    expect(find.text('Finish Material processing'), findsOneWidget);
    expect(
      find.textContaining('At Material processing since Dec 14'),
      findsOneWidget,
    );
    expect(find.text('End product'), findsOneWidget);

    await tester.tap(_key('job_pipeline_next_21'));
    await tester.pumpAndSettle();
    expect(repo.moves, [2]);
    expect(find.text('Finish Pre-processing'), findsOneWidget);

    await tester.tap(_key('job_pipeline_move_21'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Post-processing').last);
    await tester.pumpAndSettle();
    expect(repo.moves, [2, 7]);

    await tester.tap(_key('job_pipeline_next_21'));
    await tester.pumpAndSettle();
    expect(repo.moves, [2, 7, 8]);
    expect(find.text('Every stage is finished.'), findsOneWidget);
    expect(_key('job_pipeline_next_21'), findsNothing);
  });

  testWidgets('behind the chevron a job\'s stages are left out and put back', (
    tester,
  ) async {
    final repo = await pumpJob(
      tester,
      _bare.withPipeline(_standard, updatedAt: '2026-12-14T05:00:00Z'),
    );
    Finder tick(String name) => _key('job_pipeline_21_stage_$name');
    expect(tick('Milling'), findsNothing);
    await tester.tap(_key('job_pipeline_21_open'));
    await tester.pumpAndSettle();
    await tester.tap(tick('Pre-processing'));
    await tester.pumpAndSettle();
    await tester.tap(tick('Milling'));
    await tester.pumpAndSettle();
    expect(_at(repo.job), 'iswswww');
    // Where it already is stays in.
    await tester.tap(tick('Material processing'));
    await tester.pumpAndSettle();
    expect(_at(repo.job), 'iswswww');
    await tester.tap(tick('Milling'));
    await tester.pumpAndSettle();
    expect(_at(repo.job), 'iswwwww');

    // Put away, what is left out is on the chevron, and the job goes past it.
    await tester.tap(_key('job_pipeline_21_open'));
    await tester.pumpAndSettle();
    expect(
      find.byTooltip('Choose the stages. Left out: Pre-processing'),
      findsOneWidget,
    );
    expect(find.text('Pre-processing'), findsNothing);
    await tester.tap(_key('job_pipeline_next_21'));
    await tester.pumpAndSettle();
    expect(find.text('Finish Turning'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a job taken in before there were pipelines is given one', (
    tester,
  ) async {
    final repo = await pumpJob(tester, _bare);
    await tester.tap(_key('job_pipeline_choose_21'));
    await tester.pumpAndSettle();
    await tester.tap(_key('job_pipeline_option_1'));
    await tester.pumpAndSettle();
    expect(_at(repo.job), 'iwwwwww');
    expect(find.text('Finish Material processing'), findsOneWidget);
  });

  testWidgets('an order\'s pipeline: the standard one is chosen, and another '
      'can be made and changed on the spot', (tester) async {
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final service = ProcessRouteService(baseUrl: '', useMockResponses: true);
    final draft = CncOrderDraft();
    addTearDown(draft.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: draft,
            builder: (_, _) => OrderPipelinePicker(
              service: service,
              chosen: draft.pipeline,
              onChosen: draft.choosePipeline,
              skipped: draft.skipStageIds,
              onSkipped: (ids) {
                draft.skipStageIds = ids;
                draft.changed();
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(draft.pipeline!.name, 'Standard');
    expect(draft.pipeline!.stages, hasLength(7));
    expect(find.text('Standard · 7 stages'), findsOneWidget);

    // Under the field, each stage in a line down, and what comes out. A stage this order does not need is unticked there.
    Finder tick(String name) => _key('order_pipeline_stage_$name');
    Future<void> tap(Finder what) async {
      await tester.tap(what);
      await tester.pumpAndSettle();
    }

    final line = [
      for (final s in draft.pipeline!.stages) find.text(s.name),
      find.text('End product'),
    ].map((one) => tester.getCenter(one).dy).toList();
    expect(line, hasLength(8));
    expect(line, [...line]..sort());
    await tap(tick('Material processing'));
    await tap(tick('Milling'));
    // Left out it keeps its place, and is put back from there.
    expect(tester.getCenter(find.text('Milling')).dy, line[3]);
    await tap(tick('Milling'));
    expect(find.text('Standard · 6 of 7 stages'), findsOneWidget);
    await tap(tick('Milling'));
    expect(draft.skipStageIds, {
      for (final s in draft.pipeline!.stages)
        if (['Material processing', 'Milling'].contains(s.name)) s.stageId,
    });
    expect(find.text('Standard · 5 of 7 stages'), findsOneWidget);
    final whole = draft.pipeline!;
    expect(whole.stages, hasLength(7), reason: 'the pipeline is as it was');
    for (final name in ['Pre-processing', 'Turning', 'Drilling', 'Polishing']) {
      await tap(tick(name));
    }
    // The last one left stays.
    await tap(tick('Post-processing'));
    expect(draft.skipStageIds, hasLength(6));
    expect(
      find.byTooltip('An order goes through one stage at least.'),
      findsOneWidget,
    );
    expect(find.text('Standard · 1 of 7 stages'), findsOneWidget);

    // A new one: named, its stages typed one after another.
    await tester.tap(_key('order_pipeline_new'));
    await tester.pumpAndSettle();
    FilledButton save() => tester.widget(_key('pipeline_save'));
    expect(save().onPressed, isNull);
    expect(find.text('Give the pipeline a name.'), findsOneWidget);
    await tester.enterText(_key('pipeline_name'), 'Turned');
    for (final stage in ['Setup', 'Turning', 'setup', 'Anodising']) {
      await tester.enterText(_key('pipeline_new_stage'), stage);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      if (stage == 'setup') {
        expect(
          find.text('setup is already a stage of this pipeline.'),
          findsOneWidget,
        );
      }
    }
    await tester.tap(_key('pipeline_save'));
    await tester.pumpAndSettle();
    expect(draft.pipeline!.name, 'Turned');
    expect(draft.skipStageIds, isEmpty, reason: 'another one is whole');
    expect(draft.pipeline!.stages.map((s) => s.name), [
      'Setup',
      'Turning',
      'Anodising',
    ]);
    expect(draft.pipeline!.isDefault, isFalse);

    // Changed: one taken out, and it becomes the one new orders use.
    await tester.tap(_key('order_pipeline_edit'));
    await tester.pumpAndSettle();
    await tester.tap(_key('pipeline_remove_Setup'));
    await tester.pump();
    await tester.tap(_key('pipeline_default'));
    await tester.pump();
    await tester.tap(_key('pipeline_save'));
    await tester.pumpAndSettle();
    expect(draft.pipeline!.stages.map((s) => s.name), ['Turning', 'Anodising']);
    expect(draft.pipeline!.isDefault, isTrue);

    // The one new orders use cannot be deleted; the other can.
    await tester.tap(_key('order_pipeline_edit'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextButton>(_key('pipeline_delete')).onPressed,
      isNull,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect((await service.pipelines()).map((p) => p.name), [
      'Turned',
      'Standard',
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('with the pipelines unread the order still goes through the '
      'standard one, and it says so', (tester) async {
    var up = false;
    final service = ProcessRouteService(
      baseUrl: 'http://server',
      client: MockClient((request) async {
        if (!up) throw http.ClientException('down');
        return http.Response(
          jsonEncode({
            'success': true,
            'pipelines': [
              {
                'id': 5,
                'name': 'Standard',
                'isDefault': true,
                'stages': [
                  {'seq': 1, 'stageId': 3, 'code': 'setup', 'name': 'Setup'},
                ],
              },
            ],
          }),
          200,
        );
      }),
    );
    final draft = CncOrderDraft();
    addTearDown(draft.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: draft,
            builder: (_, _) => OrderPipelinePicker(
              service: service,
              chosen: draft.pipeline,
              onChosen: draft.choosePipeline,
              skipped: draft.skipStageIds,
              onSkipped: (ids) {
                draft.skipStageIds = ids;
                draft.changed();
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(draft.pipeline, isNull);
    expect(
      find.textContaining('The standard one will be used'),
      findsOneWidget,
    );
    up = true;
    await tester.tap(_key('order_pipeline_retry'));
    await tester.pumpAndSettle();
    expect(draft.pipeline!.id, 5);
  });
}
