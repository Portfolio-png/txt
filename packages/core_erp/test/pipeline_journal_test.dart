import 'dart:convert';

import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/process_routes/domain/journal_pipeline.dart';
import 'package:core_erp/features/process_routes/domain/pipeline_graph.dart';
import 'package:core_erp/features/work_orders/data/work_order_repository.dart';
import 'package:core_erp/features/work_orders/domain/work_order_models.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/job_journal.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/pipeline_journal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

const _day = 24 * 3600;
const _hour = 3600;

Finder _key(String key) => find.byKey(ValueKey<String>(key));

/// Material (Self / Client procured) → Pre-processing → Turning (CNC
/// Lathe-1 / Traub): the owner's version 1 pipeline.
PipelineGraph _pipeline() => const PipelineGraph(
  pipelineId: 5,
  name: 'Our pipeline',
  nodes: [
    PipelineGraphNode(key: 'start', kind: PipelineNodeKind.start),
    PipelineGraphNode(
      key: 'k1',
      kind: PipelineNodeKind.decision,
      name: 'Material',
      decided: PipelineDecided.floor,
    ),
    PipelineGraphNode(
      key: 'k2',
      kind: PipelineNodeKind.operation,
      name: 'Self procured',
      notifyAfterS: 2 * _day,
    ),
    PipelineGraphNode(
      key: 'k3',
      kind: PipelineNodeKind.operation,
      name: 'Client procured',
      notifyAfterS: 2 * _day,
    ),
    PipelineGraphNode(key: 'k4', kind: PipelineNodeKind.merge),
    PipelineGraphNode(
      key: 'k5',
      kind: PipelineNodeKind.operation,
      name: 'Pre-processing',
      notifyAfterS: _day,
    ),
    PipelineGraphNode(
      key: 'k6',
      kind: PipelineNodeKind.decision,
      name: 'Turning',
      decided: PipelineDecided.floor,
    ),
    PipelineGraphNode(
      key: 'k7',
      kind: PipelineNodeKind.operation,
      name: 'CNC Lathe-1',
      notifyAfterS: 4 * _hour,
    ),
    PipelineGraphNode(
      key: 'k8',
      kind: PipelineNodeKind.operation,
      name: 'Traub',
      notifyAfterS: 6 * _hour,
    ),
    PipelineGraphNode(key: 'k9', kind: PipelineNodeKind.merge),
    PipelineGraphNode(key: 'end', kind: PipelineNodeKind.end),
  ],
  lines: [
    PipelineLine(from: 'start', to: 'k1'),
    PipelineLine(from: 'k1', to: 'k2', label: 'Self procured'),
    PipelineLine(from: 'k1', to: 'k3', label: 'Client procured'),
    PipelineLine(from: 'k2', to: 'k4'),
    PipelineLine(from: 'k3', to: 'k4'),
    PipelineLine(from: 'k4', to: 'k5'),
    PipelineLine(from: 'k5', to: 'k6'),
    PipelineLine(from: 'k6', to: 'k7', label: 'CNC Lathe-1'),
    PipelineLine(from: 'k6', to: 'k8', label: 'Traub'),
    PipelineLine(from: 'k7', to: 'k9'),
    PipelineLine(from: 'k8', to: 'k9'),
    PipelineLine(from: 'k9', to: 'end'),
  ],
);

/// One order kept in memory; lot actions are written down.
class _Repo implements WorkOrderRepository {
  _Repo(this.job, {this.logs = const <WorkOrderLog>[]});

  WorkOrderRecord job;
  final List<WorkOrderLog> logs;
  final List<LotAction> lotActions = <LotAction>[];

  @override
  Future<WorkOrderRecord> getWorkOrder(int id) async => WorkOrderRecord(
    id: job.id,
    woNo: job.woNo,
    orderItemId: job.orderItemId,
    orderNo: job.orderNo,
    itemId: job.itemId,
    itemName: job.itemName,
    logs: logs,
  );

  @override
  Future<WorkOrderRecord> moveLots(int id, LotAction action) async {
    lotActions.add(action);
    return job;
  }

  @override
  Future<List<WorkOrderRecord>> listWorkOrders({
    String status = '',
    int? machineId,
    String search = '',
  }) async => [job];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

String _ago(Duration by) =>
    DateTime.now().subtract(by).toUtc().toIso8601String();

LotMove _move(int id, String? from, String to, {required Duration ago}) =>
    LotMove(
      id: id,
      kind: from == null ? 'entered' : 'finished',
      from: from,
      to: to,
      pieces: 10,
      standing: 10,
      actionId: id,
      occurredAt: _ago(ago),
    );

WorkOrderRecord _order(JobLots lots) => WorkOrderRecord(
  id: 42,
  woNo: 'WO-42',
  orderItemId: 9,
  orderNo: 'SO-1042',
  itemId: 4,
  itemName: 'Bracket',
  clientName: 'Asha Industries',
  pipelineId: 5,
  pipelineVersion: 1,
  targetQty: 10,
  createdAt: _ago(const Duration(days: 3)),
  stages: const [JobStage(seq: 1, stageId: 1, name: 'Material', nodeKey: 'k2')],
  lots: lots,
);

/// Client procured and Pre-processing done; Turning on Traub since an hour.
JobLots _onTraub() => JobLots(
  entered: 10,
  places: const [LotPlace(nodeKey: 'k8', pieces: 10)],
  moves: [
    _move(4, 'k6', 'k8', ago: const Duration(hours: 1)),
    _move(3, 'k5', 'k6', ago: const Duration(hours: 1)),
    _move(2, 'k3', 'k5', ago: const Duration(days: 1)),
    _move(1, 'k1', 'k3', ago: const Duration(days: 2)),
    _move(0, null, 'k1', ago: const Duration(days: 3)),
  ],
  visits: const [
    LotVisit(nodeKey: 'k1', came: 10, left: 10),
    LotVisit(nodeKey: 'k3', came: 10, left: 10),
    LotVisit(nodeKey: 'k5', came: 10, left: 10),
    LotVisit(nodeKey: 'k6', came: 10, left: 10),
    LotVisit(nodeKey: 'k8', came: 10),
  ],
);

Future<_Repo> _show(
  WidgetTester tester,
  WorkOrderRecord job, {
  List<WorkOrderLog> logs = const <WorkOrderLog>[],
  Brightness brightness = Brightness.light,
}) async {
  tester.view.physicalSize = const Size(1400, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final repo = _Repo(job, logs: logs);
  final routes = ProcessRouteService(
    baseUrl: 'http://server',
    client: MockClient((request) async {
      expect(request.url.path, '/api/process-stages/pipelines/5/graph');
      expect(request.url.queryParameters['version'], '1');
      return http.Response(
        jsonEncode({
          'success': true,
          'graph': {
            'pipelineId': 5,
            'name': 'Our pipeline',
            'version': 1,
            ..._pipeline().drawingJson(),
          },
        }),
        200,
      );
    }),
  );
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<ProcessRouteService>.value(value: routes),
        ChangeNotifierProvider<WorkOrdersProvider>(
          create: (_) => WorkOrdersProvider(repository: repo),
        ),
      ],
      child: MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: Scaffold(
          body: SingleChildScrollView(child: JobJournal(job: job)),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return repo;
}

void main() {
  test('the test pipeline is one line of three nodes', () {
    final steps = JournalPipeline.read(_pipeline())!;
    expect(
      [for (final step in steps) step.name],
      ['Material', 'Pre-processing', 'Turning'],
    );
    expect(
      [for (final o in steps.last.options) o.name],
      ['CNC Lathe-1', 'Traub'],
    );
  });

  testWidgets('an order shows the option each node was done with stuck to '
      'it, the others gone, and marks the node now done', (tester) async {
    final repo = await _show(
      tester,
      _order(_onTraub()),
      logs: const [
        WorkOrderLog(
          id: 3,
          workOrderId: 42,
          eventType: 'pieces_finished',
          payload: {'from': 'k5', 'to': 'k6', 'pieces': 10},
          actorName: 'Ramesh',
          createdAt: '2026-12-21T09:00:00Z',
        ),
        WorkOrderLog(
          id: 2,
          workOrderId: 42,
          eventType: 'lot_decided',
          payload: {
            'from': 'k1',
            'ways': [
              {'way': 'Self procured', 'pieces': 0, 'to': 'k2'},
              {'way': 'Client procured', 'pieces': 10, 'to': 'k3'},
            ],
          },
          actorName: 'Ramesh',
          createdAt: '2026-12-20T09:00:00Z',
        ),
      ],
    );
    expect(tester.takeException(), isNull);

    // Material: done with Client procured; Self procured is not drawn.
    expect(_key('job_journal_picked_k3'), findsOneWidget);
    expect(find.text('Self procured'), findsNothing);
    // Turning: now on Traub; CNC Lathe-1 is not drawn.
    expect(_key('job_journal_picked_k8'), findsOneWidget);
    expect(find.text('CNC Lathe-1'), findsNothing);
    expect(_key('job_journal_now_42'), findsOneWidget);
    expect(find.textContaining('Turning on Traub'), findsOneWidget);

    // What happened, by whom.
    expect(find.text('Pre-processing'), findsWidgets);
    expect(find.text('Done by Ramesh'), findsOneWidget);
    expect(find.text('Client procured picked by Ramesh'), findsOneWidget);
    expect(find.text('Material · Client procured'), findsNothing);

    await tester.ensureVisible(_key('job_journal_done_k6'));
    await tester.pumpAndSettle();
    await tester.tap(_key('job_journal_done_k6'));
    await tester.pumpAndSettle();
    final sent = repo.lotActions.single as FinishPieces;
    expect(sent.nodeKey, 'k8');
    expect(sent.pieces, 10);
  });

  testWidgets('pieces at a node with options are picked onto one of them', (
    tester,
  ) async {
    final repo = await _show(
      tester,
      _order(
        JobLots(
          entered: 10,
          places: const [LotPlace(nodeKey: 'k1', pieces: 10)],
          moves: [_move(0, null, 'k1', ago: const Duration(hours: 2))],
          visits: const [LotVisit(nodeKey: 'k1', came: 10)],
        ),
      ),
    );
    expect(find.text('Pick one'), findsWidgets);
    expect(_key('job_journal_pick_k2'), findsOneWidget);
    await tester.ensureVisible(_key('job_journal_pick_k3'));
    await tester.pumpAndSettle();
    await tester.tap(_key('job_journal_pick_k3'));
    await tester.pumpAndSettle();
    final sent = repo.lotActions.single as DividePieces;
    expect(sent.nodeKey, 'k1');
    expect(sent.ways, [0, 10]);
    expect(find.text('Nothing yet'), findsOneWidget);
  });

  testWidgets('a node past its time says Time up', (tester) async {
    final lots = _onTraub();
    await _show(
      tester,
      _order(
        JobLots(
          entered: 10,
          places: lots.places,
          visits: lots.visits,
          moves: [
            _move(4, 'k6', 'k8', ago: const Duration(hours: 7)),
            ...lots.moves.skip(1),
          ],
        ),
      ),
    );
    expect(find.text('Time up'), findsOneWidget);
    expect(find.text('  ·  time up'), findsOneWidget);
  });

  testWidgets('the builder adds a node, gives it options, takes one out and '
      'deletes it', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var graph = _pipeline();
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => PipelineJournalBuilder(
              graph: graph,
              steps: JournalPipeline.read(graph)!,
              editable: true,
              selected: selected,
              onChange: (next) => setState(() => graph = next),
              onSelect: (key) => setState(() => selected = key),
              latest: () => graph,
            ),
          ),
        ),
      ),
    );
    List<JournalStep> steps() => JournalPipeline.read(graph)!;

    // Material carries one pill saying how many variants it has; their
    // names show only at the right, once it is pressed.
    expect(find.text('2 variants'), findsNWidgets(2));
    expect(find.text('Self procured'), findsNothing);
    await tester.tap(_key('journal_variants_k1'));
    await tester.pumpAndSettle();
    expect(selected, 'k1');
    expect(_key('journal_option_name_k2'), findsOneWidget);
    expect(_key('journal_option_name_k3'), findsOneWidget);
    expect(find.text('Self procured'), findsOneWidget);
    expect(find.text('Client procured'), findsOneWidget);
    // Pressed again it stays open; its × closes it.
    await tester.tap(_key('journal_variants_k1'));
    await tester.pumpAndSettle();
    expect(selected, 'k1');
    await tester.tap(_key('journal_panel_close'));
    await tester.pumpAndSettle();
    expect(selected, isNull);

    // ⊕ after Material puts a new node there and opens it.
    await tester.tap(_key('journal_put_1'));
    await tester.pumpAndSettle();
    expect(
      [for (final s in steps()) s.name],
      ['Material', 'New node', 'Pre-processing', 'Turning'],
    );
    final added = steps()[1];
    expect(selected, added.key);
    expect(added.notifyAfterS, _day);

    await tester.enterText(_key('journal_name_${added.key}'), 'Inspection');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(steps()[1].name, 'Inspection');

    // Add a variant: a plain node becomes one with two.
    await tester.tap(_key('journal_add_option'));
    await tester.pumpAndSettle();
    expect(
      [for (final o in steps()[1].options) o.name],
      ['Variant 1', 'Variant 2'],
    );
    expect(checkPipelineGraph(graph.nodes, graph.lines), isEmpty);

    // Taking one out leaves a plain node again, with its time.
    final second = steps()[1].options.last;
    await tester.tap(_key('journal_option_remove_${second.key}'));
    await tester.pumpAndSettle();
    expect(steps()[1].hasOptions, isFalse);
    expect(steps()[1].notifyAfterS, _day);

    await tester.ensureVisible(_key('journal_delete_node'));
    await tester.tap(_key('journal_delete_node'));
    await tester.pumpAndSettle();
    expect(
      [for (final s in steps()) s.name],
      ['Material', 'Pre-processing', 'Turning'],
    );
    expect(checkPipelineGraph(graph.nodes, graph.lines), isEmpty);
    expect(tester.takeException(), isNull);
  });
}
