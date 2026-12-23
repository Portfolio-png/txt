import 'dart:convert';

import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/process_routes/domain/pipeline_graph.dart';
import 'package:core_erp/features/process_routes/domain/pipeline_tracking.dart';
import 'package:core_erp/features/process_routes/domain/stage_pipeline.dart';
import 'package:core_erp/features/work_orders/data/work_order_repository.dart';
import 'package:core_erp/features/work_orders/domain/work_order_models.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/features/work_orders/presentation/screens/order_pipelines_screen.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/pipeline_writer.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

/// The demo server, with the floor's numbers it is given (doc 21 P5).
class _Tracked extends ProcessRouteService {
  _Tracked() : super(baseUrl: '', useMockResponses: true);

  PipelineTracking Function(int versionId)? numbers;
  final List<int> asked = <int>[];

  @override
  Future<PipelineTracking> pipelineTracking(int versionId) async {
    asked.add(versionId);
    return numbers?.call(versionId) ?? PipelineTracking(versionId: versionId);
  }
}

/// Cut, split to milling and turning, joined, packed.
PipelineGraph _splitDrawing(int pipelineId) {
  PipelineGraphNode op(String key, String name) =>
      PipelineGraphNode(key: key, kind: PipelineNodeKind.operation, name: name);
  PipelineLine line(String from, String to, [String label = '']) =>
      PipelineLine(from: from, to: to, label: label);
  return PipelineGraph(
    pipelineId: pipelineId,
    name: 'Standard',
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

String _tipOf(WidgetTester tester, String key) => tester
    .widget<Tooltip>(find.ancestor(of: _key(key), matching: find.byType(Tooltip)).first)
    .message!;

const _machines = <OrderMachine>[
  OrderMachine(id: 7, name: 'VMC 1', kind: 'VMC'),
  OrderMachine(
    id: 8,
    name: 'Lathe 2',
    statusLabel: 'Under maintenance',
    takesWork: false,
  ),
];

/// The Pipelines master (owner, 2026-12-15), each one drawn in the builder
/// (doc 21, 2026-12-19).
Future<ProcessRouteService> _open(
  WidgetTester tester, {
  double width = 1600,
  double height = 1000,
  _Benches? benches,
  ProcessRouteService? service,
}) async {
  tester.view.physicalSize = Size(width, height);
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

Future<void> _press(WidgetTester tester, String key) async {
  await tester.ensureVisible(_key(key));
  await tester.pumpAndSettle();
  await tester.tap(_key(key));
  await tester.pumpAndSettle();
}

PipelineStage _named(StagePipeline pipeline, String name) => [
  for (final stage in pipeline.stages) ...[stage, ...stage.options],
].firstWhere((one) => one.name == name);

Future<StagePipeline> _first(ProcessRouteService service) async =>
    (await service.pipelines()).first;

/// The draft as the demo server keeps it.
Future<PipelineGraph> _draft(ProcessRouteService service, int id) =>
    service.pipelineGraph(id, version: 'draft');

String? _nodeNamed(PipelineGraph graph, String name) =>
    graph.nodes.where((n) => n.name == name).firstOrNull?.key;

/// A step named [name] put between [from] and [to] of the list: its ⊕, a
/// picture, its name typed.
Future<void> _putStep(
  WidgetTester tester,
  String from,
  String to,
  String name, {
  String icon = 'machining',
}) async {
  await _press(tester, 'steps_add_${from}_$to');
  await _press(tester, 'steps_pick_$icon');
  await tester.enterText(_key('steps_type'), name);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pumpAndSettle();
}

/// Cut, then a decision made on the floor whose ways each end at the End on
/// their own: they never join again, so no list can show it.
PipelineGraph _crossedDrawing(int pipelineId) {
  PipelineGraphNode op(String key, String name) =>
      PipelineGraphNode(key: key, kind: PipelineNodeKind.operation, name: name);
  PipelineLine line(String from, String to, [String label = '']) =>
      PipelineLine(from: from, to: to, label: label);
  return PipelineGraph(
    pipelineId: pipelineId,
    name: 'Standard',
    nodes: [
      const PipelineGraphNode(key: 'start', kind: PipelineNodeKind.start, name: 'Start'),
      op('cut', 'Cutting'),
      const PipelineGraphNode(
        key: 'check',
        kind: PipelineNodeKind.decision,
        decided: PipelineDecided.floor,
        name: 'Check',
      ),
      op('mill', 'Milling'),
      op('turn', 'Turning'),
      const PipelineGraphNode(key: 'end', kind: PipelineNodeKind.end, name: 'End product'),
    ],
    lines: [
      line('start', 'cut'),
      line('cut', 'check'),
      line('check', 'mill', 'Mill'),
      line('check', 'turn', 'Turn'),
      line('mill', 'end'),
      line('turn', 'end'),
    ],
  );
}

void main() {
  testWidgets('a published one is read only until Edit makes the next draft; '
      'a step put between two is kept at once, and Publish makes it the next '
      'version', (tester) async {
    final service = await _open(tester, height: 1700);
    final standard = await _first(service);
    expect(
      tester.widget<TextField>(_key('pipeline_name')).controller!.text,
      standard.name,
    );
    expect(find.text('v1 · Published'), findsOneWidget);
    expect(_key('builder_publish'), findsNothing);
    expect(_key('builder_panel'), findsNothing, reason: 'nothing chosen');
    // The list is the only view: no switch to a drawing (owner, 2026-12-22:
    // "remove drawing tab").
    expect(_key('steps_list'), findsOneWidget);
    expect(_key('builder_canvas'), findsNothing);
    expect(_key('builder_view_drawing'), findsNothing);
    expect(_key('builder_view_steps'), findsNothing);
    expect(find.text('When an order is taken'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
    expect(find.text('Turning'), findsWidgets);
    // Nothing to put between two while it is published.
    expect(find.textContaining('Add between'), findsNothing);

    await _press(tester, 'builder_edit');
    expect(find.text('Draft · v2'), findsOneWidget);
    expect(find.text('Ready'), findsOneWidget);
    expect((await _first(service)).hasDraft, isTrue);
    expect(find.text('v1 · 7 stages · draft open'), findsOneWidget);

    final draft = await _draft(service, standard.id);
    final last = draft.into('end').single;
    await _putStep(tester, last.from, 'end', 'Anodising');
    final kept = await _draft(service, standard.id);
    expect(
      kept.node(kept.into('end').single.from)!.name,
      'Anodising',
      reason: 'kept at once',
    );

    await _press(tester, 'builder_publish');
    expect(find.text('v2 · Published'), findsOneWidget);
    expect(find.text('Version 2 published.'), findsOneWidget);
    final listed = await _first(service);
    expect(listed.version, 2);
    expect(listed.hasDraft, isFalse);
    expect(listed.stages.last.name, 'Anodising');
    expect(find.text('v2 · 8 stages'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  // Keyboard only (doc 22): Ctrl+S on the client's Windows PC, ⌘S on the
  // owner's Mac, publishes the draft — once the change it waits on is kept.
  testWidgets('Ctrl+S on Windows and Cmd+S on a Mac publish the draft', (
    tester,
  ) async {
    final service = await _open(tester, height: 1700);
    final standard = await _first(service);
    await _press(tester, 'builder_edit');
    final draft = await _draft(service, standard.id);
    await _putStep(tester, draft.into('end').single.from, 'end', 'Anodising');
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    final system = windows ? 'windows' : 'macos';
    final hold = windows
        ? LogicalKeyboardKey.controlLeft
        : LogicalKeyboardKey.metaLeft;
    await tester.sendKeyDownEvent(hold, platform: system);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS, platform: system);
    await tester.sendKeyUpEvent(hold, platform: system);
    await tester.pumpAndSettle();
    expect(find.text('v2 · Published'), findsOneWidget);
    expect((await _first(service)).stages.last.name, 'Anodising');
    await tester.pumpAndSettle(const Duration(seconds: 6));
  }, variant: TargetPlatformVariant(<TargetPlatform>{
    TargetPlatform.macOS,
    TargetPlatform.windows,
  }));

  // Owner, 2026-12-19, with a picture: 10,000 cut, split 6,000 / 3,000 /
  // 1,000, a hold and a rework, all back together before assembly.
  testWidgets('a split put after a step comes with its merge; its problems '
      'are marked and Publish says why it waits; another way fixes them, and '
      'the default published with it takes orders', (tester) async {
    final service = await _open(tester, height: 2400);
    final standard = await _first(service);
    await _press(tester, 'builder_edit');
    final drawn = await _draft(service, standard.id);
    final turning = _nodeNamed(drawn, 'Turning')!;
    final after = drawn.out(turning).single;

    await _press(tester, 'steps_add_${turning}_${after.to}');
    await _press(tester, 'steps_pick_split');
    var draft = await _draft(service, standard.id);
    final split = draft.nodes.firstWhere((n) => n.kind == PipelineNodeKind.split);
    expect(draft.into(split.key).single.from, turning);
    expect(draft.mergeOf(split.key), isNotNull);
    expect(find.text('2 to fix'), findsOneWidget);
    final publish = tester.widget<Tooltip>(
      find.ancestor(of: _key('builder_publish'), matching: find.byType(Tooltip)).first,
    );
    expect(publish.message, contains('A split takes 2 to 6 lines out of it'));
    expect(
      tester.widget<ElevatedButton>(
        find.descendant(of: _key('builder_publish'), matching: find.byType(ElevatedButton)),
      ).onPressed,
      isNull,
    );

    // Its second way is asked for at once, under its card.
    await tester.enterText(_key('steps_way_step'), 'Rework');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    draft = await _draft(service, standard.id);
    expect(draft.out(split.key).map((l) => l.label), ['Way 1', 'Way 2']);
    expect(find.text('Ready'), findsOneWidget);
    expect(_key('steps_said_Way 2 > Rework'), findsOneWidget);

    // The split pressed: its panel names it and its ways.
    await _press(tester, 'steps_card_${split.key}');
    expect(_key('builder_panel'), findsOneWidget);
    expect(find.text('Ways'), findsOneWidget);
    await tester.enterText(_key('builder_name_${split.key}_'), 'Batch split');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect((await _draft(service, standard.id)).node(split.key)!.name, 'Batch split');

    // A way is named in the panel.
    await tester.enterText(_key('builder_way_label_1_Way 2'), 'Rework');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
      (await _draft(service, standard.id)).out(split.key).map((l) => l.label),
      ['Way 1', 'Rework'],
    );

    // Thrown away after asking: the published one again.
    final kept = await _draft(service, standard.id);
    await _press(tester, 'builder_discard');
    expect(find.text('Throw It Away?'), findsOneWidget);
    await _press(tester, 'builder_discard');
    expect(find.text('v1 · Published'), findsOneWidget);
    expect((await _first(service)).hasDraft, isFalse);
    await tester.pumpAndSettle(const Duration(seconds: 6));

    // Published, the default with a split still takes orders: they keep
    // lots (doc 21 P4). One no order can go through is refused.
    final again = await service.startPipelineDraft(standard.id);
    await service.savePipelineDraft(standard.id, kept, expectedRevision: again.revision);
    expect((await service.publishPipeline(standard.id)).version, 2);
    expect((await _first(service)).lots, isTrue);
    final empty = await service.startPipelineDraft(standard.id);
    await service.savePipelineDraft(
      standard.id,
      kept.drawn(
        nodes: const [...PipelineGraph.blankNodes],
        lines: const [...PipelineGraph.blankLines],
      ),
      expectedRevision: empty.revision,
    );
    await expectLater(
      service.publishPipeline(standard.id),
      throwsA(
        isA<ProcessRouteException>().having(
          (e) => e.message,
          'message',
          contains('Make another pipeline the default first'),
        ),
      ),
    );
  });

  testWidgets('a new one is named and made as a draft, Start then End; a step '
      'put between them is kept, its machine is chosen from the panel, and it '
      'is deleted after asking', (tester) async {
    final benches = _Benches();
    final service = await _open(tester, height: 1700, benches: benches);
    await _press(tester, 'pipelines_new');
    expect(
      tester.widget<ElevatedButton>(
        find.descendant(of: _key('pipeline_save'), matching: find.byType(ElevatedButton)),
      ).onPressed,
      isNull,
      reason: 'no name yet',
    );
    await tester.enterText(_key('pipeline_name'), 'Plates');
    await tester.pumpAndSettle();
    await _press(tester, 'pipeline_save');
    final plates = (await service.pipelines()).firstWhere((p) => p.name == 'Plates');
    expect(plates.version, isNull);
    expect(plates.hasDraft, isTrue);
    expect(plates.forOrders, isFalse);
    expect(find.text('Draft · v1'), findsOneWidget);
    expect(find.text('Not published · draft open'), findsOneWidget);

    await _putStep(tester, 'start', 'end', 'Cutting');
    var draft = await _draft(service, plates.id);
    final milling = _nodeNamed(draft, 'Cutting')!;
    expect(draft.out('start').single.to, milling);
    expect(draft.out(milling).single.to, 'end');
    expect(draft.node(milling)!.icon, PipelineStepIcon.machining);

    await _press(tester, 'steps_card_$milling');
    await _press(tester, 'builder_use_add');
    expect(find.text('Lathe 2'), findsOneWidget);
    expect(find.text('Deburr bench'), findsOneWidget);
    await tester.tap(find.text('VMC 1').last);
    await tester.pumpAndSettle();
    draft = await _draft(service, plates.id);
    expect(draft.node(milling)!.uses, [StageUse.machine(7, 'VMC 1')]);

    // Renamed in the panel: another stage of the master.
    await tester.enterText(_key('builder_name_${milling}_Cutting'), 'Face milling');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    draft = await _draft(service, plates.id);
    expect(draft.node(milling)!.name, 'Face milling');
    expect(draft.node(milling)!.uses, [StageUse.machine(7, 'VMC 1')]);

    // Still chosen: a second press would close it.
    expect(_key('builder_panel'), findsOneWidget);
    await _press(tester, 'builder_delete');
    expect(find.text('Delete It?'), findsOneWidget);
    expect((await _draft(service, plates.id)).node(milling), isNotNull);
    await _press(tester, 'builder_delete');
    draft = await _draft(service, plates.id);
    expect(draft.nodes.length, 2);
    expect(draft.lines, PipelineGraph.blankLines);
    expect(_key('builder_panel'), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('a pipeline whose ways never join again cannot be a list: it '
      'is drawn in its place, with no switch, and a stage dragged from the '
      'library onto a line goes there', (tester) async {
    final service = ProcessRouteService(baseUrl: '', useMockResponses: true);
    final standard = await _first(service);
    final open = await service.startPipelineDraft(standard.id);
    await service.savePipelineDraft(
      standard.id,
      _crossedDrawing(standard.id),
      expectedRevision: open.revision,
    );
    await _open(tester, height: 1700, service: service);
    expect(_key('steps_list'), findsNothing);
    expect(_key('steps_not_a_list'), findsNothing);
    expect(_key('builder_canvas'), findsOneWidget);
    expect(_key('builder_view_drawing'), findsNothing);
    expect(_key('builder_view_steps'), findsNothing);

    final plus = _key('builder_plus_start_cut');
    await tester.ensureVisible(plus);
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(
      tester.getCenter(_key('builder_stage_Barcode')),
    );
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.moveTo(tester.getCenter(plus) + const Offset(0, 1));
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.moveTo(tester.getCenter(plus));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    final draft = await _draft(service, standard.id);
    final now = draft.node(draft.out('start').single.to)!;
    expect(now.name, 'Barcode');
    expect(draft.out(now.key).single.to, 'cut');
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('a decision is decided at the order only once it names the '
      'stage it decides', (tester) async {
    final service = await _open(tester, height: 1700);
    final standard = await _first(service);
    await _press(tester, 'builder_edit');
    var draft = await _draft(service, standard.id);
    final after = draft.out(draft.out('start').single.to).single;
    await _press(tester, 'steps_add_${after.from}_${after.to}');
    await _press(tester, 'steps_pick_if');
    draft = await _draft(service, standard.id);
    final decision = draft.nodes.firstWhere(
      (n) => n.kind == PipelineNodeKind.decision && n.decided == PipelineDecided.floor,
    );
    // Its rule pressed opens it at the right.
    final otherwise = draft.out(decision.key).single;
    await _press(tester, 'steps_rule_${otherwise.from}_${otherwise.to}');
    expect(_key('builder_panel'), findsOneWidget);
    expect(_key('builder_decided_At the order'), findsOneWidget);
    expect(
      tester.widget<InkWell>(_key('builder_decided_At the order')).onTap,
      isNull,
    );
    await tester.enterText(_key('builder_name_${decision.key}_'), 'Polishing');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await _press(tester, 'builder_decided_At the order');
    draft = await _draft(service, standard.id);
    expect(draft.node(decision.key)!.decided, PipelineDecided.order);
    expect(_key('builder_panel'), findsOneWidget);

    // A split again from its panel.
    await _press(tester, 'builder_kind_Split');
    draft = await _draft(service, standard.id);
    expect(draft.node(decision.key)!.kind, PipelineNodeKind.split);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_key('builder_panel'), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('the star on a row makes that one the default; one that cannot '
      'be given to an order is refused, in words', (tester) async {
    final service = await _open(tester);
    final standard = (await service.pipelines()).firstWhere((one) => one.isDefault);
    expect(
      tester.widget<IconButton>(_key('pipelines_default_${standard.name}')).onPressed,
      isNull,
    );
    await _press(tester, 'pipelines_new');
    await tester.enterText(_key('pipeline_name'), 'Plates');
    await tester.pumpAndSettle();
    await _press(tester, 'pipeline_save');
    await _putStep(tester, 'start', 'end', 'Cutting');
    await _press(tester, 'builder_publish');
    await _press(tester, 'pipelines_default_Plates');
    final after = await service.pipelines();
    expect(after.where((one) => one.isDefault).single.name, 'Plates');
    expect(
      after.firstWhere((one) => one.name == 'Plates').stages.map((s) => s.name),
      ['Cutting'],
    );
    expect(find.text('New orders now use Plates.'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('the name is changed on its own, and makes no version', (
    tester,
  ) async {
    final service = await _open(tester);
    final first = await _first(service);
    expect(_key('pipeline_rename_save'), findsNothing);
    await tester.enterText(_key('pipeline_name'), 'Shafts');
    await tester.pumpAndSettle();
    await _press(tester, 'pipeline_rename_save');
    final kept = await _first(service);
    expect(kept.name, 'Shafts');
    expect(kept.version, first.version);
    expect(kept.stages.map((s) => s.name), first.stages.map((s) => s.name));
    expect(_key('pipelines_row_Shafts'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('an older version is looked at read only, and Back returns to '
      'the current one', (tester) async {
    final service = await _open(tester);
    final standard = await _first(service);
    await _press(tester, 'builder_edit');
    final drawn = await _draft(service, standard.id);
    await _putStep(tester, 'start', drawn.out('start').single.to, 'Barcode');
    await _press(tester, 'builder_publish');
    expect(find.text('v2 · Published'), findsOneWidget);
    expect((await service.pipelineVersions(standard.id)).length, 2);

    await _press(tester, 'builder_versions');
    await tester.tap(_key('builder_version_1'));
    await tester.pumpAndSettle();
    expect(find.text('v1 · Retired'), findsOneWidget);
    expect(_key('builder_edit'), findsNothing);
    await _press(tester, 'builder_back');
    expect(find.text('v2 · Published'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  test('a pipeline keeps what its stages are done with and the nodes under '
      'its main nodes wherever it is changed, also where that is not '
      'shown', () async {
    final service = ProcessRouteService(baseUrl: '', useMockResponses: true);
    final first = await _first(service);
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

    saved = await service.savePipeline(
      id: saved.id,
      name: saved.name,
      stages: [for (final stage in saved.stages) stage.name],
      uses: {
        'Turning': [StageUse.machine(7, 'VMC 1')],
        'Face drilling': [StageUse.other('Jig')],
      },
      options: {
        'Drilling': ['Face drilling', 'Cross drilling'],
      },
      isDefault: saved.isDefault,
    );

    // New Order's writer shows only the stages: saved from there they stay.
    draft = PipelineDraft(before: saved);
    expect(draft.changed, isFalse);
    draft.newStage.text = 'cross drilling';
    draft.addStage();
    expect(draft.stageError, 'cross drilling is already there');
    draft.newStage.text = 'Anodising';
    draft.addStage();
    saved = (await draft.save(service))!;
    expect(saved.stages.first.uses, [StageUse.machine(7, 'VMC 1')]);
    expect(saved.stages.last.name, 'Anodising');
    final drilling = _named(saved, 'Drilling');
    expect(drilling.options.map((s) => s.name), [
      'Face drilling',
      'Cross drilling',
    ]);
    expect(drilling.options.first.uses, [StageUse.other('Jig')]);
    draft.dispose();
  });

  test('a stage goes to the server as its name, with what it is done with '
      'when it has any, or with the nodes under it', () async {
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
                {
                  'seq': 2,
                  'stageId': 12,
                  'name': 'Milling',
                  'uses': [],
                  'options': [
                    {'seq': 3, 'stageId': 13, 'name': 'Face', 'uses': []},
                    {'seq': 4, 'stageId': 14, 'name': 'Slot', 'uses': []},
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
      stages: ['Turning', 'Milling', 'Drilling'],
      uses: {
        'Turning': [StageUse.machine(7, 'VMC 1'), StageUse.other('Gauge')],
        'Drilling': const <StageUse>[],
        'Slot': [StageUse.other('Vice')],
      },
      options: {
        'Milling': ['Face', 'Slot'],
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
      {
        'name': 'Milling',
        'options': [
          'Face',
          {
            'name': 'Slot',
            'uses': [
              {'kind': 'other', 'name': 'Vice'},
            ],
          },
        ],
      },
      'Drilling',
    ]);
    // A kind this app does not know is left out, never guessed.
    expect(saved.stages.first.uses, [StageUse.machine(7, 'VMC 1')]);
    expect(saved.stages[1].isMain, isTrue);
    expect(saved.stages[1].options.map((s) => s.name), ['Face', 'Slot']);
  });

  // Doc 21 step 5: the floor's numbers, read off what the floor recorded, on
  // the list of the version they are of.
  testWidgets('a published version shows what waits where, how many orders '
      'used it and how the pieces went each way; a draft shows none', (tester) async {
    final service = _Tracked();
    final standard = await _first(service);
    final draft = await service.startPipelineDraft(standard.id);
    await service.savePipelineDraft(
      standard.id,
      _splitDrawing(standard.id),
      expectedRevision: draft.revision,
    );
    final published = await service.publishPipeline(standard.id);
    service.numbers = (versionId) => PipelineTracking(
      versionId: versionId,
      orders: 3,
      open: 2,
      pieces: 1500,
      made: 900,
      scrapped: 20,
      leadS: 2 * 86400 + 3 * 3600,
      leadOrders: 1,
      nodes: const {
        'cut': NodeTracking(
          nodeKey: 'cut',
          waiting: 1200,
          orders: 2,
          oldestS: 5 * 3600,
          averageS: 2 * 3600 + 10 * 60,
          timedPieces: 500,
          left: 480,
          scrapped: 20,
        ),
        'split': NodeTracking(
          nodeKey: 'split',
          averageS: 45 * 60,
          timedPieces: 300,
          left: 300,
        ),
      },
      ways: const [
        WayTracking(from: 'split', to: 'mill', pieces: 240, orders: 2),
        WayTracking(from: 'split', to: 'turn', pieces: 60, orders: 1),
      ],
    );
    await _open(tester, height: 1700, service: service);
    expect(service.asked, [published.versionId]);

    expect(find.text('Used by 3 orders'), findsOneWidget);
    expect(_tipOf(tester, 'steps_orders'), contains('2 not done yet'));
    expect(find.text('900 made'), findsOneWidget);
    expect(_tipOf(tester, 'steps_made'), contains('20 scrapped'));
    expect(find.text('~2d 3h an order'), findsOneWidget);
    // Each step says what waits there, how long a piece spends there and
    // the share scrapped there, as the drawing did over it.
    expect(find.text('1,200 waiting · ~2h 10m · 4% scrap'), findsOneWidget);
    final cut = _tipOf(tester, 'steps_numbers_cut');
    expect(cut, contains('1,200 pieces of 2 orders wait here, the longest for 5h'));
    expect(cut, contains('A piece spends 2h 10m here on average (500 pieces'));
    expect(cut, contains('20 scrapped here: 4%'));
    expect(find.text('~45m'), findsOneWidget, reason: 'the split');
    expect(_key('steps_numbers_mill'), findsNothing, reason: 'no numbers there');

    // The ways out of the split: the share of the pieces divided there.
    expect(find.text('80%'), findsOneWidget);
    expect(find.text('20%'), findsOneWidget);

    // The next draft has no floor.
    await _press(tester, 'builder_edit');
    expect(find.text('Draft · v3'), findsOneWidget);
    expect(find.text('Used by 3 orders'), findsNothing);
    expect(find.text('80%'), findsNothing);
    expect(_key('steps_numbers_cut'), findsNothing);
    expect(find.text('900 made'), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('a version no order was taken on shows no numbers', (tester) async {
    final service = _Tracked();
    await _open(tester, service: service);
    expect(service.asked, hasLength(1));
    expect(find.textContaining('orders'), findsNothing);
    expect(_key('track_start'), findsNothing);
  });

  // -- the list of steps (doc 22 S1; owner, 2026-12-22, from his Figma) -------

  testWidgets('the list of steps is shown first: each stage numbered between '
      'what happens when an order is taken and Done; in a draft a step with a '
      'picture is put between two, told about after 2 days, moved up and '
      'deleted after asking, each kept at once', (tester) async {
    final service = await _open(tester, height: 2400);
    final standard = await _first(service);
    expect(_key('steps_list'), findsOneWidget);
    expect(_key('builder_canvas'), findsNothing);
    expect(find.text('When an order is taken'), findsOneWidget);
    expect(find.text('7 steps'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
    for (var n = 1; n <= 7; n += 1) {
      expect(find.text('$n'), findsOneWidget, reason: 'step $n numbered');
    }
    // Published: read only, nothing to put in.
    expect(find.textContaining('Add between'), findsNothing);
    expect(find.byKey(const ValueKey<String>('steps_bubbles')), findsNothing);

    await _press(tester, 'builder_edit');
    expect(find.text('Draft · v2'), findsOneWidget);
    var draft = await _draft(service, standard.id);
    final steps = [
      for (final one in draft.nodes)
        if (one.kind == PipelineNodeKind.operation) one.key,
    ];
    final between = draft.out(steps[1]).single;
    expect(find.text('Add between 2 and 3'), findsOneWidget);
    await _press(tester, 'steps_add_${between.from}_${between.to}');
    expect(_key('steps_bubbles'), findsOneWidget);
    await _press(tester, 'steps_pick_quality');
    await tester.enterText(_key('steps_type'), 'Inspect the first part');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    draft = await _draft(service, standard.id);
    final made = _nodeNamed(draft, 'Inspect the first part')!;
    expect(draft.node(made)!.icon, PipelineStepIcon.quality);
    expect(draft.into(made).single.from, steps[1], reason: 'after step 2');
    expect(draft.out(made).single.to, steps[2], reason: 'before the old step 3');
    expect(find.text('8 steps'), findsOneWidget);

    // Told about after 2 days.
    await _press(tester, 'steps_notify_$made');
    await tester.tap(_key('steps_notify_${made}_${2 * 86400}'));
    await tester.pumpAndSettle();
    draft = await _draft(service, standard.id);
    expect(draft.node(made)!.notifyAfterS, 2 * 86400);
    expect(find.text('Notify in 2 days'), findsOneWidget);

    // Another picture.
    await _press(tester, 'steps_icon_$made');
    await tester.tap(_key('steps_icon_${made}_problem'));
    await tester.pumpAndSettle();
    draft = await _draft(service, standard.id);
    expect(draft.node(made)!.icon, PipelineStepIcon.problem);

    // Moved up: now before step 2.
    await _press(tester, 'steps_menu_$made');
    await tester.tap(_key('steps_up_$made'));
    await tester.pumpAndSettle();
    draft = await _draft(service, standard.id);
    expect(draft.into(made).single.from, steps[0]);
    expect(draft.out(made).single.to, steps[1]);
    expect(draft.node(made)!.notifyAfterS, 2 * 86400, reason: 'moved whole');
    expect(draft.problems, isEmpty);

    // Pressed, it opens at the right; its note is set there.
    await _press(tester, 'steps_card_$made');
    expect(_key('builder_panel'), findsOneWidget);
    await tester.enterText(
      find.byKey(ValueKey<String>('builder_note_${made}_')),
      'CMM report · QC lead signs off',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    draft = await _draft(service, standard.id);
    expect(draft.node(made)!.note, 'CMM report · QC lead signs off');
    expect(find.text('CMM report · QC lead signs off'), findsWidgets);

    // Deleted after asking.
    await _press(tester, 'steps_menu_$made');
    await tester.tap(_key('steps_delete_$made'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this step?'), findsOneWidget);
    expect(_nodeNamed(await _draft(service, standard.id), 'Inspect the first part'), isNotNull);
    await _press(tester, 'steps_sure_$made');
    draft = await _draft(service, standard.id);
    expect(_nodeNamed(draft, 'Inspect the first part'), isNull);
    expect(draft.out(steps[0]).single.to, steps[1], reason: 'joined again');
    expect(find.text('7 steps'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('an If put after a step is that step\'s rule, its way listed '
      'under the card', (tester) async {
    final service = await _open(tester, height: 2600);
    final standard = await _first(service);
    await _press(tester, 'builder_edit');
    var draft = await _draft(service, standard.id);
    final steps = [
      for (final one in draft.nodes)
        if (one.kind == PipelineNodeKind.operation) one.key,
    ];
    final after = draft.out(steps[2]).single;
    await _press(tester, 'steps_add_${after.from}_${after.to}');
    await _press(tester, 'steps_pick_if');
    await tester.enterText(_key('steps_way_label'), 'it fails');
    await tester.enterText(_key('steps_way_step'), 'Rework');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    draft = await _draft(service, standard.id);
    final decision = draft.nodes.singleWhere(
      (one) => one.kind == PipelineNodeKind.decision,
    );
    expect(decision.decided, PipelineDecided.floor);
    expect(draft.into(decision.key).single.from, steps[2], reason: 'after step 3');
    expect([for (final way in draft.out(decision.key)) way.label], ['Otherwise', 'it fails']);
    final rework = _nodeNamed(draft, 'Rework')!;
    expect(draft.node(rework)!.icon, PipelineStepIcon.problem, reason: 'guessed from its name');
    expect(draft.problems, isEmpty);

    // On the card of step 3: its rules; the step on the way listed under it.
    expect(_key('steps_said_If Otherwise > carry on'), findsOneWidget);
    expect(_key('steps_said_If it fails > Rework'), findsOneWidget);
    expect(find.text('1 “If” rule').evaluate().isEmpty, isTrue);
    expect(find.text('2 “If” rules'), findsOneWidget);
    expect(_key('steps_row_$rework'), findsOneWidget);
    expect(find.text('If it fails'), findsOneWidget, reason: 'the way, over its steps');

    // A rule pressed opens the decision at the right, where its ways are set.
    await _press(tester, 'steps_rule_${decision.key}_$rework');
    expect(_key('builder_panel'), findsOneWidget);
    expect(find.text('Decision'), findsWidgets);

    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('a published split shows as a list: its ways under it, how many '
      'orders used it and what waits at a step', (tester) async {
    final service = _Tracked();
    final standard = await _first(service);
    final draft = await service.startPipelineDraft(standard.id);
    await service.savePipelineDraft(
      standard.id,
      _splitDrawing(standard.id),
      expectedRevision: draft.revision,
    );
    await service.publishPipeline(standard.id);
    service.numbers = (versionId) => PipelineTracking(
      versionId: versionId,
      orders: 3,
      nodes: const {
        'cut': NodeTracking(nodeKey: 'cut', waiting: 1200, orders: 2, oldestS: 5 * 3600),
      },
      ways: const [
        WayTracking(from: 'split', to: 'mill', pieces: 240, orders: 2),
        WayTracking(from: 'split', to: 'turn', pieces: 60, orders: 1),
      ],
    );
    await _open(tester, height: 1800, service: service);
    expect(find.text('Used by 3 orders'), findsOneWidget);
    expect(find.text('1,200 waiting'), findsOneWidget);
    expect(find.text('Batch split'), findsOneWidget);
    expect(_key('steps_said_Mill > Milling'), findsOneWidget);
    expect(_key('steps_said_Turn > Turning'), findsOneWidget);
    expect(find.text('80%'), findsOneWidget);
    expect(_key('steps_row_mill'), findsOneWidget);
    expect(_key('steps_row_turn'), findsOneWidget);
    expect(find.text('4 steps'), findsOneWidget);
  });

  testWidgets('an If can send its pieces back to an earlier step at most N '
      'times: the way ends on a "Back to step" row whose times change '
      'there', (tester) async {
    final service = await _open(tester, height: 2800);
    final standard = await _first(service);
    await _press(tester, 'builder_edit');
    var draft = await _draft(service, standard.id);
    final steps = [
      for (final one in draft.nodes)
        if (one.kind == PipelineNodeKind.operation) one.key,
    ];
    final after = draft.out(steps[2]).single;
    await _press(tester, 'steps_add_${after.from}_${after.to}');
    await _press(tester, 'steps_pick_if');
    await tester.enterText(_key('steps_way_label'), 'it fails');
    await tester.enterText(_key('steps_way_step'), 'Rework');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    draft = await _draft(service, standard.id);
    final decision = draft.nodes.singleWhere(
      (one) => one.kind == PipelineNodeKind.decision,
    );

    // Another If on the same step: Deburr, then back to step 2, at most 3 times.
    await _press(tester, 'steps_add_way_${decision.key}');
    await tester.enterText(_key('steps_way_label'), 'burr left');
    await tester.enterText(_key('steps_way_step'), 'Deburr');
    await tester.pumpAndSettle();
    expect(_key('steps_way_times'), findsNothing, reason: 'carry on: no times');
    await _press(tester, 'steps_way_then');
    await tester.tap(_key('steps_way_then_${steps[1]}').last);
    await tester.pumpAndSettle();
    await _press(tester, 'steps_way_times');
    await tester.tap(_key('steps_way_times_3').last);
    await tester.pumpAndSettle();
    await _press(tester, 'steps_way_keep_${decision.key}');

    draft = await _draft(service, standard.id);
    final deburr = _nodeNamed(draft, 'Deburr')!;
    final back = draft.backFrom(deburr)!;
    expect([back.to, back.back, back.mostTimes], [steps[1], true, 3]);
    expect(draft.problems, isEmpty);
    expect(draft.out(deburr), isEmpty);
    expect(_key('steps_row_$deburr'), findsOneWidget);
    expect(_key('steps_back_$deburr'), findsOneWidget);
    expect(find.text('Back to step 2 · ${draft.node(steps[1])!.shown}'), findsOneWidget);
    expect(find.text('Up to 3 times'), findsOneWidget);

    // The times are changed on the row itself.
    await _press(tester, 'steps_times_$deburr');
    await tester.tap(_key('steps_times_${deburr}_1').last);
    await tester.pumpAndSettle();
    draft = await _draft(service, standard.id);
    expect(draft.backFrom(deburr)!.mostTimes, 1);
    expect(find.text('Up to once'), findsOneWidget);

    await tester.pumpAndSettle(const Duration(seconds: 6));
  });
}
