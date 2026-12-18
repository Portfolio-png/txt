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
import 'package:flutter/services.dart';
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
}
