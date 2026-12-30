import 'dart:convert';
import 'dart:io';

import 'package:core_erp/core/database/local_database_helper.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/process_routes/domain/pipeline_graph.dart';
import 'package:core_erp/features/process_routes/domain/stage_pipeline.dart';
import 'package:core_erp/features/work_orders/data/work_order_repository.dart';
import 'package:core_erp/features/work_orders/domain/work_order_models.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/cnc_order_part_panel.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/job_pipeline.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/order_pipeline_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/finishes_pipeline.dart';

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

  /// Lot actions sent, and what the server answers each.
  final List<LotAction> lotActions = <LotAction>[];
  WorkOrderRecord Function(LotAction action)? lotsAnswer;

  @override
  Future<WorkOrderRecord> moveLots(int id, LotAction action) async {
    lotActions.add(action);
    return job = lotsAnswer!(action);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Cutting, split by hand to Milling or Turning, back together for Packing.
PipelineGraph _splitPipeline(int pipelineId) {
  PipelineGraphNode op(String key, String name) =>
      PipelineGraphNode(key: key, kind: PipelineNodeKind.operation, name: name);
  PipelineLine line(String from, String to, [String label = '']) =>
      PipelineLine(from: from, to: to, label: label);
  return PipelineGraph(
    pipelineId: pipelineId,
    name: 'Batch',
    nodes: [
      const PipelineGraphNode(key: 'start', kind: PipelineNodeKind.start, name: 'Start'),
      op('cut', 'Cutting'),
      const PipelineGraphNode(key: 'split', kind: PipelineNodeKind.split, name: 'Batch split'),
      op('mill', 'Milling'),
      op('turn', 'Turning'),
      const PipelineGraphNode(key: 'joined', kind: PipelineNodeKind.merge),
      op('pack', 'Packing'),
      const PipelineGraphNode(key: 'end', kind: PipelineNodeKind.end, name: 'End product'),
    ],
    lines: [
      line('start', 'cut'),
      line('cut', 'split'),
      line('split', 'mill', 'Mill'),
      line('split', 'turn', 'Turn'),
      line('mill', 'joined'),
      line('turn', 'joined'),
      line('joined', 'pack'),
      line('pack', 'end'),
    ],
  );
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

  test('what earlier orders go through is read off their jobs', () {
    WorkOrderRecord job(
      int id,
      String orderNo,
      String part,
      List<String> out, {
      Map<int, String> on = const {},
    }) => WorkOrderRecord(
      id: id,
      woNo: 'WO-$id',
      orderItemId: id,
      orderNo: orderNo,
      itemId: id,
      itemName: part,
      clientName: 'Atlas',
      targetQty: 1,
      machines: [
        for (final MapEntry(:key, :value) in on.entries)
          HeldPieces(machineId: key, machineName: value, quantity: 1),
      ],
    ).withPipeline(_standard, skip: _ids(out));
    final read = OrderPipeline.of([
      // Two parts taken together, going the same way: said once, wherever
      // each of them has got to.
      job(5, 'ORD-5', 'Lid', ['Turning'], on: {3: 'Haas VF2'}).withStage(4),
      job(4, 'ORD-5', 'Base', ['Turning'], on: {3: 'Haas VF2', 4: 'Doosan'}),
      // Set apart later: said once for each way, with the parts that go it.
      job(7, 'ORD-6', 'Pin', ['Milling'], on: {4: 'Doosan'}),
      job(6, 'ORD-6', 'Cap', const []),
      // With no pipeline there is nothing to choose.
      _bare,
      job(8, 'ORD-7', 'Rod', [
        'Material processing',
        'Pre-processing',
        'Drilling',
        'Polishing',
        'Post-processing',
      ]),
    ]);
    expect(read.map((o) => '${o.jobId} ${o.label}: ${o.made}: ${o.summary}'), [
      '8 ORD-7 · Atlas: Rod: Standard, only Turning, Milling',
      '7 ORD-6 · Atlas: Pin · Doosan: Standard without Milling',
      '6 ORD-6 · Atlas: Cap: Standard, all 7 stages',
      '4 ORD-5 · Atlas: Base, Lid · Haas VF2, Doosan: '
          'Standard without Turning',
    ]);
    expect(read.last.searchText, 'ORD-5 Atlas Base Lid Haas VF2 Doosan');
    expect(read.last.pipeline.stages.map((s) => s.name), [
      for (final s in _standard.stages) s.name,
    ]);

    // A pipeline chosen after an order's is whole; chosen again it keeps what
    // was left out of it since.
    final draft = PipelineChoice();
    addTearDown(draft.dispose);
    draft.chooseOrder(read.last);
    expect(draft.skipStageIds, _ids(['Turning']));
    draft.choosePipeline(_standard);
    expect(draft.likeOrder, isNull);
    expect(draft.skipStageIds, isEmpty);
    draft.skipStageIds = _ids(['Milling']);
    draft.choosePipeline(_standard);
    expect(draft.skipStageIds, _ids(['Milling']));
  });

  testWidgets('an order\'s pipeline: the standard one is chosen, and another '
      'can be made and changed on the spot', (tester) async {
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final service = ProcessRouteService(baseUrl: '', useMockResponses: true);
    final draft = PipelineChoice();
    addTearDown(draft.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: draft,
            builder: (_, _) =>
                OrderPipelinePicker(service: service, choice: draft),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(draft.pipeline!.name, 'Standard');
    expect(draft.pipeline!.stages, hasLength(7));
    expect(find.text('Standard · 7 stages'), findsOneWidget);

    // Under the field, each stage in a line down, and what comes out. The ×
    // of one this order does not need leaves it out; its + puts it back.
    Finder tick(String name) => _key('order_pipeline_skip_$name');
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
    expect(
      find.descendant(
        of: _key('order_pipeline_section'),
        matching: find.byType(Checkbox),
      ),
      findsNothing,
    );
    expect(find.byTooltip('Put back'), findsNWidgets(2));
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

    // A new one is made right there: the field is its name and the line its
    // stages, typed one after another. No window opens over the form.
    await tap(_key('order_pipeline_new'));
    expect(find.byType(Dialog), findsNothing);
    expect(_key('order_pipeline_field'), findsNothing);
    expect(find.text('Post-processing'), findsNothing);
    expect(find.text('End product'), findsOneWidget);
    TextButton button(String key) => tester.widget(
      find.descendant(of: _key(key), matching: find.byType(TextButton)),
    );
    TextField field(String key) => tester.widget(_key(key));
    expect(field('pipeline_name').focusNode!.hasFocus, isTrue);
    expect(button('pipeline_save').onPressed, isNull);
    expect(
      find.byTooltip('Add a name for the pipeline and a stage to the pipeline'),
      findsOneWidget,
    );
    Future<void> enter(String key, String text) async {
      await tester.enterText(_key(key), text);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    await enter('pipeline_name', 'Turned');
    expect(field('pipeline_new_stage').focusNode!.hasFocus, isTrue);
    for (final stage in ['Setup', 'Anodising', 'setup']) {
      await enter('pipeline_new_stage', stage);
      expect(field('pipeline_new_stage').focusNode!.hasFocus, isTrue);
    }
    expect(find.text('setup is already there'), findsOneWidget);
    await enter('pipeline_new_stage', 'Turning');
    expect(find.text('setup is already there'), findsNothing);

    // Dragged to another place.
    final drag = await tester.startGesture(
      tester.getCenter(find.text('Turning')),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await drag.moveBy(const Offset(0, -20));
    await tester.pump(const Duration(milliseconds: 100));
    await drag.moveBy(const Offset(0, -25));
    await tester.pump(const Duration(milliseconds: 400));
    await drag.up();
    await tester.pumpAndSettle();

    // The one typed and not added yet was meant to be a stage too.
    await tester.enterText(_key('pipeline_new_stage'), ' Final   check ');
    await tap(_key('pipeline_save'));
    expect(draft.writing, isNull);
    expect(draft.pipeline!.name, 'Turned');
    expect(draft.skipStageIds, isEmpty, reason: 'another one is whole');
    expect(draft.pipeline!.stages.map((s) => s.name), [
      'Setup',
      'Turning',
      'Anodising',
      'Final check',
    ]);
    expect(draft.pipeline!.isDefault, isFalse);
    expect(find.text('Turned · 4 stages'), findsOneWidget);

    // One can be made from the search too, called what was typed.
    await tap(_key('order_pipeline_field'));
    await tester.enterText(_key('searchable_select_search'), 'Ground');
    await tester.pump();
    await tap(find.text('New pipeline "Ground"'));
    expect(_key('searchable_select_search'), findsNothing);
    expect(field('pipeline_name').controller!.text, 'Ground');
    expect(field('pipeline_new_stage').focusNode!.hasFocus, isTrue);
    await enter('pipeline_new_stage', 'Grinding');
    await tap(_key('pipeline_save'));
    expect(draft.pipeline!.name, 'Ground');
    expect(find.text('Ground · 1 stage'), findsOneWidget);
    await tap(_key('order_pipeline_field'));
    await tap(find.text('Turned'));
    expect(draft.pipeline!.name, 'Turned');

    // Put away unsaved, by its button or Esc, it leaves the one chosen.
    await tap(tick('Setup'));
    await tap(_key('order_pipeline_new'));
    await enter('pipeline_name', 'Never');
    await tap(_key('pipeline_cancel'));
    expect(find.text('Turned · 3 of 4 stages'), findsOneWidget);
    await tap(_key('order_pipeline_edit'));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(draft.writing, isNull);
    expect(find.text('Turned · 3 of 4 stages'), findsOneWidget);

    // Changed: one taken out, and it becomes the one new orders use.
    await tap(_key('order_pipeline_edit'));
    expect(field('pipeline_name').controller!.text, 'Turned');
    await tap(_key('pipeline_remove_Final check'));
    await tap(_key('pipeline_remove_Anodising'));
    await tap(_key('pipeline_default'));
    await tap(_key('pipeline_save'));
    expect(draft.pipeline!.stages.map((s) => s.name), ['Setup', 'Turning']);
    expect(draft.pipeline!.isDefault, isTrue);
    expect(find.text('Turned · 1 of 2 stages'), findsOneWidget);

    // The one new orders use cannot be deleted; another can, asked twice in
    // its own button.
    await tap(_key('order_pipeline_edit'));
    expect(button('pipeline_delete').onPressed, isNull);
    await tap(_key('pipeline_cancel'));
    await tap(_key('order_pipeline_field'));
    await tap(find.text('Ground'));
    await tap(_key('order_pipeline_edit'));
    await tap(_key('pipeline_delete'));
    expect(find.text('Delete it?'), findsOneWidget);
    expect(await service.pipelines(), hasLength(3));
    await tap(_key('pipeline_delete'));
    expect(draft.pipeline!.name, 'Turned', reason: 'the one orders use');
    expect((await service.pipelines()).map((p) => p.name), [
      'Turned',
      'Standard',
    ]);
    expect(tester.takeException(), isNull);
  });

  test('a pipeline the server refuses says why and stays; two waiting for one '
      'save make one', () async {
    final asked = <String>[];
    var refuse = true;
    final service = ProcessRouteService(
      baseUrl: 'http://server',
      client: MockClient((request) async {
        asked.add(request.method);
        if (refuse) {
          return http.Response(
            jsonEncode({
              'success': false,
              'code': 'pipeline_exists',
              'error': 'There is already a pipeline called Dies.',
            }),
            409,
          );
        }
        return http.Response(
          jsonEncode({
            'success': true,
            'pipeline': {
              'id': 7,
              'name': 'Dies 2',
              'isDefault': false,
              'stages': [
                {'seq': 1, 'stageId': 3, 'code': 'setup', 'name': 'Setup'},
              ],
            },
          }),
          200,
        );
      }),
    );
    final order = CncOrderDraft();
    addTearDown(order.dispose);
    order.startParts();
    order.parts.single
      ..partName.text = 'Shaft'
      ..pieces.text = '4';
    final draft = order.parts.single.pipelineChoice;
    draft.choosePipeline(_standard);
    draft.write(null, name: 'Dies');
    expect(order.missing.last, 'a stage to the pipeline');
    draft.writing!.newStage.text = 'Setup';
    expect(order.missing, isEmpty, reason: 'the pipeline is all it lacked');
    expect(
      await order.keepWritten(service),
      'There is already a pipeline called Dies.',
    );
    expect(draft.writing!.error, 'There is already a pipeline called Dies.');
    expect(draft.writing!.busy, isFalse);
    expect(draft.pipeline, _standard);

    refuse = false;
    draft.writing!.name.text = 'Dies 2';
    expect(draft.writing!.error, isNull);
    expect(
      await Future.wait([
        draft.keepWritten(service),
        draft.keepWritten(service),
      ]),
      [true, true],
    );
    expect(asked, ['POST', 'POST']);
    expect(draft.writing, isNull);
    expect(draft.pipeline!.id, 7);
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
    final draft = PipelineChoice();
    addTearDown(draft.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: draft,
            builder: (_, _) =>
                OrderPipelinePicker(service: service, choice: draft),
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

  testWidgets('a job taken on a drawn version shows its way on that drawing, '
      'read only: its stages lit and marked, the ways it does not take faded, '
      'and a job taken before versions says why it has none', (tester) async {
    tester.view.physicalSize = const Size(1500, 1300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final routes = ProcessRouteService(baseUrl: '', useMockResponses: true);
    final standard = (await routes.pipelines()).first;
    final draft = await routes.startPipelineDraft(standard.id);
    await routes.savePipelineDraft(
      standard.id,
      finishesPipeline(standard.id),
      expectedRevision: draft.revision,
    );
    final v2 = await routes.publishPipeline(standard.id);
    final pipeline = (await routes.pipelines()).first;
    int id(String key) => v2.node(key)!.stageId!;
    final painted = _bare.withPipeline(
      pipeline,
      skip: {id('pack')},
      choices: {id('finish'): id('paint')},
      updatedAt: '2026-12-19T05:00:00Z',
    );
    expect([painted.pipelineVersion, painted.pipelineVersionId], [
      2,
      v2.versionId,
    ]);
    expect([for (final s in painted.stages) s.nodeKey], [
      'cut',
      'paint',
      'powder',
      'pack',
    ]);
    // A version published later is not this job's: it draws its own.
    final again = await routes.startPipelineDraft(standard.id);
    await routes.savePipelineDraft(
      standard.id,
      finishesPipeline(standard.id).drawn(
        nodes: [
          for (final node in finishesPipeline(standard.id).nodes)
            if (node.key != 'seal') node,
        ],
        lines: [
          for (final line in finishesPipeline(standard.id).lines)
            if (line.to == 'seal')
              const PipelineLine(from: 'anod', to: 'done')
            else if (line.from != 'seal')
              line,
        ],
      ),
      expectedRevision: again.revision,
    );
    await routes.publishPipeline(standard.id);

    Future<void> show(WorkOrderRecord job) async {
      await tester.pumpWidget(
        Provider<ProcessRouteService>.value(
          value: routes,
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(child: JobDrawing(job: job)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show(painted);
    expect(_key('job_drawing'), findsNothing);
    await tester.tap(_key('job_drawing_toggle_21'));
    await tester.pumpAndSettle();
    expect(_key('job_drawing'), findsOneWidget);
    expect(find.text('Hide Drawing'), findsOneWidget);
    // Version 2, Sealing and all: the job's own drawing.
    expect(_key('builder_node_seal'), findsOneWidget);
    expect(_key('job_mark_cut_Here'), findsOneWidget);
    expect(_key('job_mark_pack_Left out'), findsOneWidget);
    for (final off in ['anod', 'seal', 'wet']) {
      expect(_key('job_off_$off'), findsOneWidget, reason: off);
    }
    expect(_key('job_off_paint'), findsNothing);
    // Nothing to change on it.
    expect(_key('builder_library'), findsNothing);
    expect(find.byKey(const ValueKey<String>('builder_plus_cut_finish')), findsNothing);
    await tester.tap(_key('builder_node_paint'));
    await tester.pumpAndSettle();
    expect(_key('builder_panel'), findsNothing);

    // On: Cutting done, Painting here.
    await show(painted.copyWith(stages: [
      for (final s in painted.stages)
        JobStage(
          seq: s.seq,
          stageId: s.stageId,
          code: s.code,
          name: s.name,
          groupName: s.groupName,
          nodeKey: s.nodeKey,
          isSkipped: s.isSkipped,
          isDone: s.seq == 1,
          isCurrent: s.seq == 2,
        ),
    ]));
    expect(_key('job_mark_cut_Done'), findsOneWidget);
    expect(_key('job_mark_paint_Here'), findsOneWidget);

    // Taken before versions: drawn disabled, with why.
    await show(_bare.withPipeline(_standard));
    final toggle = tester.widget<ButtonStyleButton>(
      _key('job_drawing_toggle_21'),
    );
    expect(toggle.onPressed, isNull);
    expect(
      find.byTooltip(
        'Taken before pipelines had versions: only its stages are kept',
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('a job kept as lots is moved on its drawing: how many at each '
      'node, a stage\'s pieces done, a split divided only when the ways add '
      'up, and the last move taken back', (tester) async {
    tester.view.physicalSize = const Size(1500, 1300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final routes = ProcessRouteService(baseUrl: '', useMockResponses: true);
    final standard = (await routes.pipelines()).first;
    final draft = await routes.startPipelineDraft(standard.id);
    await routes.savePipelineDraft(
      standard.id,
      _splitPipeline(standard.id),
      expectedRevision: draft.revision,
    );
    await routes.publishPipeline(standard.id);
    final pipeline = (await routes.pipelines()).first;
    expect(pipeline.lots, isTrue);
    final taken = _bare.withPipeline(pipeline, updatedAt: '2026-12-19T05:00:00Z');
    expect([for (final s in taken.stages) s.nodeKey], [
      'cut',
      'mill',
      'turn',
      'pack',
    ]);
    WorkOrderRecord at(
      List<LotPlace> places, {
      List<LotMove> moves = const <LotMove>[],
      List<LotPlace> scrapped = const <LotPlace>[],
    }) => taken.copyWith(
      // As the server keeps them: done once its pieces have all left.
      stages: [
        for (final s in taken.stages)
          JobStage(
            seq: s.seq,
            stageId: s.stageId,
            code: s.code,
            name: s.name,
            nodeKey: s.nodeKey,
            isDone: s.nodeKey == 'cut' && moves.isNotEmpty,
            isCurrent: places.any((one) => one.nodeKey == s.nodeKey),
          ),
      ],
      lots: JobLots(
        entered: 10000,
        places: places,
        scrapped: scrapped,
        moves: moves,
      ),
    );
    // 10,000 in at Cutting, 4,000 of them on a machine.
    final cutting = at([
      const LotPlace(nodeKey: 'cut', pieces: 10000, onMachines: 4000),
    ]);
    final cut = at(
      [const LotPlace(nodeKey: 'split', pieces: 10000)],
      moves: const [
        LotMove(id: 5, kind: 'finished', from: 'cut', to: 'split', pieces: 10000, standing: 10000, actionId: 5),
      ],
    );
    final divided = at(
      [
        const LotPlace(nodeKey: 'mill', pieces: 6000),
        const LotPlace(nodeKey: 'turn', pieces: 4000),
      ],
      moves: const [
        LotMove(id: 7, kind: 'split', from: 'split', to: 'turn', pieces: 4000, standing: 4000, actionId: 6),
        LotMove(id: 6, kind: 'split', from: 'split', to: 'mill', pieces: 6000, standing: 6000, actionId: 6),
        LotMove(id: 5, kind: 'finished', from: 'cut', to: 'split', pieces: 10000, standing: 10000, actionId: 5),
      ],
    );
    final repo = _Repo(cutting);
    repo.lotsAnswer = (action) => switch (action) {
      FinishPieces() => cut,
      DividePieces() => divided,
      TakeBackMove() => cut,
      ScrapPieces() || ReportNode() || NoteNode() || TakePieces() => repo.job,
    };
    final jobs = WorkOrdersProvider(repository: repo);
    await jobs.loadWorkOrders();

    Future<void> show() async {
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<ProcessRouteService>.value(value: routes),
            ChangeNotifierProvider<WorkOrdersProvider>.value(value: jobs),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(child: JobDrawing(job: repo.job)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Finder said(String key) => find.descendant(
      of: _key(key),
      matching: find.byType(Text),
    );
    String text(String key) => tester.widget<Text>(said(key)).data!;

    // Open from the start, with the count at each node.
    await show();
    expect(_key('job_drawing'), findsOneWidget);
    expect(text('job_count_start'), '10,000 in');
    expect(text('job_count_cut'), '10,000 here');
    expect(_key('job_count_split'), findsNothing);
    expect(text('job_count_joined'), '10,000 still out');
    expect(
      find.byTooltip('4,000 on machines'),
      findsOneWidget,
    );
    // Nothing done yet: nothing to take back.
    expect(
      tester.widget<ButtonStyleButton>(_key('lots_take_back')).onPressed,
      isNull,
    );

    // Cutting pressed: the 6,000 not on machines are offered; more is not.
    await tester.tap(_key('builder_node_cut'));
    await tester.pumpAndSettle();
    final pieces = tester.widget<TextField>(_key('lots_pieces_cut'));
    expect(pieces.controller!.text, '6000');
    await tester.enterText(_key('lots_pieces_cut'), '7000');
    await tester.pumpAndSettle();
    expect(
      tester.widget<ButtonStyleButton>(_key('lots_finish_cut')).onPressed,
      isNull,
    );
    expect(
      find.byTooltip(
        'Only 6,000 are waiting here: 4,000 are on machines and move on as they are made',
      ),
      findsWidgets,
    );
    await tester.enterText(_key('lots_pieces_cut'), '6000');
    await tester.pumpAndSettle();
    await tester.tap(_key('lots_finish_cut'));
    await tester.pumpAndSettle();
    expect(repo.lotActions.single, isA<FinishPieces>());
    final finished = repo.lotActions.single as FinishPieces;
    expect([finished.nodeKey, finished.pieces], ['cut', 6000]);
    expect(_key('lots_strip_cut'), findsNothing);

    // All of it at the split now (as the server answered).
    await show();
    expect(text('job_count_split'), '10,000 to divide');
    expect(text('job_count_cut'), 'Done');
    await tester.tap(_key('builder_node_split'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('lots_way_split_0'), '6000');
    await tester.enterText(_key('lots_way_split_1'), '3000');
    await tester.pumpAndSettle();
    expect(find.text('Divide 9,000 of 10,000'), findsOneWidget);
    expect(
      tester.widget<ButtonStyleButton>(_key('lots_divide_split')).onPressed,
      isNull,
    );
    await tester.enterText(_key('lots_way_split_1'), '4000');
    await tester.pumpAndSettle();
    await tester.tap(_key('lots_divide_split'));
    await tester.pumpAndSettle();
    final split = repo.lotActions.last as DividePieces;
    expect([split.nodeKey, split.ways], ['split', [6000, 4000]]);

    await show();
    expect(text('job_count_mill'), '6,000 here');
    expect(text('job_count_turn'), '4,000 here');
    expect(text('job_count_joined'), '10,000 still out');
    expect(
      find.byTooltip('Take back the division at Batch split'),
      findsOneWidget,
    );
    await tester.tap(_key('lots_take_back'));
    await tester.pumpAndSettle();
    expect((repo.lotActions.last as TakeBackMove).moveId, 7);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a job that went back shows every pass in its steps: the '
      'pipeline as drawn, then Rework 1 and Rework 2 with their own pieces, '
      'and a rework stage is finished on its own pass', (tester) async {
    tester.view.physicalSize = const Size(1500, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    PipelineGraphNode op(String key, String name) =>
        PipelineGraphNode(key: key, kind: PipelineNodeKind.operation, name: name);
    final routes = ProcessRouteService(baseUrl: '', useMockResponses: true);
    final standard = (await routes.pipelines()).first;
    final draft = await routes.startPipelineDraft(standard.id);
    await routes.savePipelineDraft(
      standard.id,
      PipelineGraph(
        pipelineId: standard.id,
        name: 'Inspected',
        nodes: [
          const PipelineGraphNode(key: 'start', kind: PipelineNodeKind.start, name: 'Start'),
          op('cut', 'Cutting'),
          op('turn', 'Turning'),
          op('insp', 'Inspection'),
          const PipelineGraphNode(
            key: 'qc',
            kind: PipelineNodeKind.decision,
            name: 'Passed?',
            decided: PipelineDecided.floor,
          ),
          op('fix', 'Deburr'),
          op('pack', 'Packing'),
          const PipelineGraphNode(key: 'end', kind: PipelineNodeKind.end, name: 'End product'),
        ],
        lines: const [
          PipelineLine(from: 'start', to: 'cut'),
          PipelineLine(from: 'cut', to: 'turn'),
          PipelineLine(from: 'turn', to: 'insp'),
          PipelineLine(from: 'insp', to: 'qc'),
          PipelineLine(from: 'qc', to: 'pack', label: 'Pass'),
          PipelineLine(from: 'qc', to: 'fix', label: 'Fail'),
          PipelineLine(from: 'fix', to: 'turn', back: true, mostTimes: 2),
          PipelineLine(from: 'pack', to: 'end'),
        ],
      ),
      expectedRevision: draft.revision,
    );
    await routes.publishPipeline(standard.id);
    final pipeline = (await routes.pipelines()).first;
    final taken = _bare.withPipeline(pipeline, updatedAt: '2026-12-22T05:00:00Z');
    // 50 in: 40 passed; 10 failed and went back; of those 7 still at Turning
    // on the first rework, 3 failed again and are at Turning on the second.
    final job = taken.copyWith(
      lots: const JobLots(
        entered: 50,
        places: [
          LotPlace(nodeKey: 'pack', pieces: 40),
          LotPlace(nodeKey: 'turn', pass: 1, pieces: 7),
          LotPlace(nodeKey: 'turn', pass: 2, pieces: 3),
        ],
        visits: [
          LotVisit(nodeKey: 'cut', came: 50, left: 50),
          LotVisit(nodeKey: 'turn', came: 50, left: 50),
          LotVisit(nodeKey: 'insp', came: 50, left: 50),
          LotVisit(nodeKey: 'qc', came: 50, left: 50),
          LotVisit(nodeKey: 'fix', came: 10, left: 10),
          LotVisit(nodeKey: 'pack', came: 40),
          LotVisit(nodeKey: 'turn', pass: 1, came: 10, left: 3),
          LotVisit(nodeKey: 'insp', pass: 1, came: 3, left: 3),
          LotVisit(nodeKey: 'qc', pass: 1, came: 3, left: 3),
          LotVisit(nodeKey: 'fix', pass: 1, came: 3, left: 3),
          LotVisit(nodeKey: 'turn', pass: 2, came: 3),
        ],
      ),
    );
    final repo = _Repo(job);
    repo.lotsAnswer = (_) => job;
    final jobs = WorkOrdersProvider(repository: repo);
    await jobs.loadWorkOrders();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<ProcessRouteService>.value(value: routes),
          ChangeNotifierProvider<WorkOrdersProvider>.value(value: jobs),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: JobDrawing(job: repo.job)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(_key('builder_view_steps'));
    await tester.pumpAndSettle();

    String chip(String key) => tester
        .widget<Text>(find.descendant(of: _key(key), matching: find.byType(Text)))
        .data!;
    expect(_key('steps_list'), findsOneWidget);
    // The pipeline as drawn, its first go.
    expect(chip('steps_done_turn'), '50 done');
    expect(chip('steps_here_pack'), '40 here');
    expect(chip('steps_done_fix'), '10 done');
    // Then each rework: the steps gone through again, with their own pieces.
    expect(_key('steps_rework_1'), findsOneWidget);
    expect(_key('steps_rework_2'), findsOneWidget);
    expect(_key('steps_rework_3'), findsNothing);
    expect(chip('steps_here_turn@1'), '7 here');
    expect(chip('steps_done_insp@1'), '3 done');
    expect(chip('steps_done_fix@1'), '3 done');
    expect(chip('steps_here_turn@2'), '3 here');
    expect(_key('steps_card_insp@2'), findsOneWidget);
    expect(_key('steps_here_insp@2'), findsNothing);
    expect(_key('steps_back_fix'), findsOneWidget);

    // Turning on the second rework is finished on that pass.
    await tester.ensureVisible(_key('steps_card_turn@2'));
    await tester.pumpAndSettle();
    await tester.tap(_key('steps_card_turn@2'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(_key('lots_pieces_turn')).controller!.text, '3');
    await tester.tap(_key('lots_finish_turn'));
    await tester.pumpAndSettle();
    final finished = repo.lotActions.single as FinishPieces;
    expect([finished.nodeKey, finished.pieces, finished.pass], ['turn', 3, 2]);
  });
}
