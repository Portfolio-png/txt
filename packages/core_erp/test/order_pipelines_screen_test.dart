import 'dart:convert';

import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/process_routes/domain/stage_pipeline.dart';
import 'package:core_erp/features/work_orders/data/work_order_repository.dart';
import 'package:core_erp/features/work_orders/domain/work_order_models.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/features/work_orders/presentation/screens/order_pipelines_screen.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/pipeline_writer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

Finder _key(String key) => find.byKey(ValueKey<String>(key));

/// The benches, as the server keeps them.
class _Benches extends Fake implements WorkOrderRepository {
  final List<OrderBench> list = <OrderBench>[
    const OrderBench(id: 1, name: 'Deburr bench'),
  ];

  @override
  Future<List<OrderBench>> benches() async => List.of(list);

  @override
  Future<OrderBench> createBench(String name) async {
    final made = OrderBench(id: list.length + 1, name: name);
    list.add(made);
    return made;
  }
}

const _machines = <OrderMachine>[
  OrderMachine(id: 7, name: 'VMC 1', kind: 'VMC'),
  OrderMachine(
    id: 8,
    name: 'Lathe 2',
    statusLabel: 'Under maintenance',
    takesWork: false,
  ),
];

/// The Pipelines master (owner, 2026-12-15): what New Order offers, made and
/// changed in the page itself.
Future<ProcessRouteService> _open(
  WidgetTester tester, {
  double height = 900,
  _Benches? benches,
  ProcessRouteService? service,
}) async {
  tester.view.physicalSize = Size(1400, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  service ??= ProcessRouteService(baseUrl: '', useMockResponses: true);
  final jobs = WorkOrdersProvider(repository: benches ?? _Benches());
  addTearDown(jobs.dispose);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<ProcessRouteService>.value(value: service),
        ChangeNotifierProvider<WorkOrdersProvider>.value(value: jobs),
      ],
      child: MaterialApp(
        home: Scaffold(body: OrderPipelinesScreen(machines: () => _machines)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return service;
}

Future<void> _stage(WidgetTester tester, String name) async {
  await tester.enterText(_key('pipeline_new_stage'), name);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pumpAndSettle();
}

Future<void> _press(WidgetTester tester, String key) async {
  await tester.tap(_key(key));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the first one is open, and a change to it is saved', (
    tester,
  ) async {
    final service = await _open(tester);
    final first = (await service.pipelines()).first;
    expect(
      tester.widget<TextField>(_key('pipeline_name')).controller!.text,
      first.name,
    );
    expect(_key('pipeline_cancel'), findsNothing);

    await _stage(tester, 'Anodising');
    expect(find.text('Not saved'), findsOneWidget);
    await _press(tester, 'pipeline_save');
    final kept = (await service.pipelines()).firstWhere(
      (one) => one.id == first.id,
    );
    expect(kept.stages.last.name, 'Anodising');
    expect(kept.stages.length, first.stages.length + 1);
    expect(find.text('Not saved'), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('a new one is made in the page and can be deleted again', (
    tester,
  ) async {
    final service = await _open(tester);
    final before = (await service.pipelines()).length;

    // Ctrl+N says this.
    OrderPipelinesScreen.newAsked.value += 1;
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    await tester.enterText(_key('pipeline_name'), 'Plates');
    await _stage(tester, 'Milling');

    // Looking at another one loses nothing.
    final other = (await service.pipelines()).first.name;
    await _press(tester, 'pipelines_row_$other');
    await _press(tester, 'pipelines_row_New pipeline');
    expect(find.text('Plates'), findsOneWidget);
    expect(find.text('Milling'), findsOneWidget);

    await _press(tester, 'pipeline_save');
    expect((await service.pipelines()).length, before + 1);
    expect(_key('pipelines_row_Plates'), findsOneWidget);
    expect(_key('pipelines_row_New pipeline'), findsNothing);

    await _press(tester, 'pipeline_delete');
    expect((await service.pipelines()).length, before + 1, reason: 'asks');
    await _press(tester, 'pipeline_delete');
    expect((await service.pipelines()).length, before);
    expect(_key('pipelines_row_Plates'), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('the star moves, also under one that is being changed', (
    tester,
  ) async {
    final service = await _open(tester);
    final standard = (await service.pipelines()).firstWhere(
      (one) => one.isDefault,
    );
    await _press(tester, 'pipelines_row_${standard.name}');
    await _stage(tester, 'Anodising');

    await _press(tester, 'pipelines_new');
    await tester.enterText(_key('pipeline_name'), 'Plates');
    await _stage(tester, 'Milling');
    await _press(tester, 'pipeline_default');
    await _press(tester, 'pipeline_save');

    await _press(tester, 'pipelines_row_${standard.name}');
    expect(find.text('Anodising'), findsOneWidget);
    await _press(tester, 'pipeline_save');
    final after = await service.pipelines();
    expect(after.where((one) => one.isDefault).single.name, 'Plates');
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('the star on a row in the list makes that one the default', (
    tester,
  ) async {
    final service = await _open(tester);
    final standard = (await service.pipelines()).firstWhere(
      (one) => one.isDefault,
    );
    await _press(tester, 'pipelines_new');
    await tester.enterText(_key('pipeline_name'), 'Plates');
    await _stage(tester, 'Milling');
    await _press(tester, 'pipeline_save');

    // The default's own star cannot be pressed: there is always one.
    expect(
      tester
          .widget<IconButton>(_key('pipelines_default_${standard.name}'))
          .onPressed,
      isNull,
    );
    await _press(tester, 'pipelines_default_Plates');
    final after = await service.pipelines();
    expect(after.where((one) => one.isDefault).single.name, 'Plates');
    expect(
      after.firstWhere((one) => one.name == 'Plates').stages.map((s) => s.name),
      ['Milling'],
    );
    expect(
      tester.widget<IconButton>(_key('pipelines_default_Plates')).onPressed,
      isNull,
    );
    expect(
      tester
          .widget<IconButton>(_key('pipelines_default_${standard.name}'))
          .onPressed,
      isNotNull,
    );
    expect(find.text('New orders now use Plates.'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  // Owner, 2026-12-17: "this can be a flowchart. It doesn't necessarily have
  // to be a tree structure" (the look only) and "Under stages, we need a new
  // addition button".
  testWidgets('the stages are boxes one under another down to End product, '
      'and what each is done with hangs off its side', (tester) async {
    final service = await _open(tester, height: 1300);
    final stages = [
      for (final stage in (await service.pipelines()).first.stages) stage.name,
    ];
    final boxes = [
      for (final stage in stages) tester.getRect(_key('pipeline_box_$stage')),
    ];
    for (var i = 1; i < boxes.length; i += 1) {
      expect(boxes[i].top, greaterThan(boxes[i - 1].bottom + 20));
      expect(boxes[i].left, boxes[0].left);
    }
    final add = tester.getRect(_key('pipeline_new_stage'));
    final end = tester.getRect(_key('pipeline_end'));
    expect(add.top, greaterThan(boxes.last.bottom));
    expect(end.top, greaterThan(add.bottom));
    expect(find.text('End product'), findsOneWidget);

    final turning = tester.getRect(_key('pipeline_box_Turning'));
    final plus = tester.getRect(_key('pipeline_add_use_Turning'));
    expect(plus.left, greaterThan(turning.right));
    expect((plus.center.dy - turning.center.dy).abs(), lessThan(2));
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('a stage is given a machine, a bench and anything else, each '
      'with its ×, and they are saved with it', (tester) async {
    final benches = _Benches();
    final service = await _open(tester, height: 1300, benches: benches);
    Future<void> pick(String what) async {
      await tester.tap(find.text(what).last);
      await tester.pumpAndSettle();
    }

    // The + offers the three, and Cancel puts it back.
    await _press(tester, 'pipeline_add_use_Turning');
    for (final kind in ['machine', 'bench', 'other']) {
      expect(_key('pipeline_use_${kind}_Turning'), findsOneWidget);
    }
    await _press(tester, 'pipeline_use_cancel_Turning');
    expect(_key('pipeline_use_machine_Turning'), findsNothing);

    // A machine from the machines.
    await _press(tester, 'pipeline_add_use_Turning');
    await _press(tester, 'pipeline_use_machine_Turning');
    expect(find.text('Lathe 2'), findsOneWidget);
    await pick('VMC 1');
    expect(_key('pipeline_use_Turning_VMC 1'), findsOneWidget);
    expect(_key('pipeline_use_machine_Turning'), findsNothing, reason: 'shut');
    expect(find.text('Not saved'), findsOneWidget);

    // A bench from the benches, or one made by typing it.
    await _press(tester, 'pipeline_add_use_Turning');
    await _press(tester, 'pipeline_use_bench_Turning');
    await pick('Deburr bench');
    await _press(tester, 'pipeline_add_use_Milling');
    await _press(tester, 'pipeline_use_bench_Milling');
    await tester.enterText(find.byType(TextField).last, 'Wash bench');
    await tester.pumpAndSettle();
    await pick('New bench "Wash bench"');
    expect(benches.list.last.name, 'Wash bench');
    expect(_key('pipeline_use_Milling_Wash bench'), findsOneWidget);

    // Anything else, by its name; the same twice is refused, in words.
    await _press(tester, 'pipeline_add_use_Turning');
    await _press(tester, 'pipeline_use_other_Turning');
    await tester.enterText(
      _key('pipeline_use_name_Turning'),
      '  Vernier   check ',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(_key('pipeline_use_Turning_Vernier check'), findsOneWidget);
    await _press(tester, 'pipeline_add_use_Turning');
    await _press(tester, 'pipeline_use_other_Turning');
    await tester.enterText(_key('pipeline_use_name_Turning'), 'VERNIER CHECK');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('Vernier check is already under Turning'), findsOneWidget);
    expect(_key('pipeline_use_name_Turning'), findsOneWidget, reason: 'open');
    await _press(tester, 'pipeline_use_cancel_Turning');

    // Machine again: refused, it is there.
    await _press(tester, 'pipeline_add_use_Turning');
    await _press(tester, 'pipeline_use_machine_Turning');
    await pick('VMC 1');
    expect(find.text('VMC 1 is already under Turning'), findsOneWidget);
    await _press(tester, 'pipeline_use_cancel_Turning');

    // The × takes one off.
    await _press(tester, 'pipeline_use_off_Turning_Deburr bench');
    expect(_key('pipeline_use_Turning_Deburr bench'), findsNothing);

    await _press(tester, 'pipeline_save');
    final kept = (await service.pipelines()).first;
    List<StageUse> usesOf(String stage) =>
        kept.stages.firstWhere((one) => one.name == stage).uses;
    expect(usesOf('Turning'), [
      StageUse.machine(7, 'VMC 1'),
      StageUse.other('Vernier check'),
    ]);
    expect(usesOf('Milling'), [StageUse.bench(2, 'Wash bench')]);
    expect(usesOf('Drilling'), isEmpty);
    expect(find.text('Not saved'), findsNothing);
    // Drawn as they were saved.
    expect(_key('pipeline_use_Turning_VMC 1'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('a machine or bench no longer there is struck through, and goes '
      'when the pipeline is saved', (tester) async {
    final service = ProcessRouteService(baseUrl: '', useMockResponses: true);
    final first = (await service.pipelines()).first;
    await service.savePipeline(
      id: first.id,
      name: first.name,
      stages: [for (final stage in first.stages) stage.name],
      uses: {
        'Turning': [
          StageUse.machine(7, 'VMC 1'),
          const StageUse(
            kind: StageUseKind.bench,
            id: 9,
            name: 'Old bench',
            gone: true,
          ),
        ],
      },
      isDefault: first.isDefault,
    );
    await _open(tester, height: 1300, service: service);
    final struck = tester.widget<Text>(find.text('Old bench'));
    expect(struck.style!.decoration, TextDecoration.lineThrough);
    final why = tester.widget<Tooltip>(
      find.ancestor(of: find.text('Old bench'), matching: find.byType(Tooltip)),
    );
    expect(why.message, contains('No longer in Benches'));

    await _stage(tester, 'Anodising');
    await _press(tester, 'pipeline_save');
    final kept = (await service.pipelines()).first;
    expect(kept.stages.firstWhere((one) => one.name == 'Turning').uses, [
      StageUse.machine(7, 'VMC 1'),
    ]);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  test('a pipeline keeps what its stages are done with wherever it is '
      'changed, also where that is not shown', () async {
    final service = ProcessRouteService(baseUrl: '', useMockResponses: true);
    final first = (await service.pipelines()).first;
    var draft = PipelineDraft(before: first);
    expect(draft.addUse('Turning', StageUse.machine(7, 'VMC 1')), isTrue);
    expect(draft.addUse('Milling', StageUse.other('Vernier check')), isTrue);
    expect(draft.changed, isTrue);

    // Moving a stage moves them; taking a stage out takes them.
    draft.moveStage(draft.stages.indexOf('Turning'), 0);
    draft.removeStage('Milling');
    var saved = (await draft.save(service))!;
    expect(saved.stages.first.name, 'Turning');
    expect(saved.stages.first.uses, [StageUse.machine(7, 'VMC 1')]);
    expect(saved.stages.where((one) => one.name == 'Milling'), isEmpty);
    draft.dispose();

    // New Order's writer shows only the stages: saved from there they stay.
    draft = PipelineDraft(before: saved);
    expect(draft.changed, isFalse);
    draft.newStage.text = 'Anodising';
    draft.addStage();
    saved = (await draft.save(service))!;
    expect(saved.stages.first.uses, [StageUse.machine(7, 'VMC 1')]);
    expect(saved.stages.last.name, 'Anodising');
    draft.dispose();
  });

  test('a stage goes to the server as its name, or with what it is done '
      'with when it has any', () async {
    Object? sent;
    final service = ProcessRouteService(
      baseUrl: 'http://paper.test',
      client: MockClient((request) async {
        sent = jsonDecode(request.body);
        return http.Response(
          jsonEncode({
            'success': true,
            'pipeline': {
              'id': 3,
              'name': 'Plates',
              'stages': [
                {
                  'seq': 1,
                  'stageId': 11,
                  'name': 'Turning',
                  'uses': [
                    {'kind': 'machine', 'id': 7, 'name': 'VMC 1'},
                    {'kind': 'robot', 'id': 1, 'name': 'Arm'},
                  ],
                },
              ],
            },
          }),
          201,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    final saved = await service.savePipeline(
      name: 'Plates',
      stages: ['Turning', 'Milling'],
      uses: {
        'Turning': [StageUse.machine(7, 'VMC 1'), StageUse.other('Gauge')],
        'Milling': const <StageUse>[],
      },
    );
    expect((sent! as Map)['stages'], [
      {
        'name': 'Turning',
        'uses': [
          {'kind': 'machine', 'id': 7, 'name': 'VMC 1'},
          {'kind': 'other', 'name': 'Gauge'},
        ],
      },
      'Milling',
    ]);
    // A kind this app does not know is left out, never guessed.
    expect(saved.stages.single.uses, [StageUse.machine(7, 'VMC 1')]);
  });
}
