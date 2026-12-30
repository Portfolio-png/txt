import 'dart:convert';
import 'dart:typed_data';

import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/process_routes/domain/journal_pipeline.dart';
import 'package:core_erp/features/process_routes/domain/pipeline_graph.dart';
import 'package:core_erp/features/work_orders/data/work_order_repository.dart';
import 'package:core_erp/features/work_orders/domain/work_order_models.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/cnc_order_part_panel.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/job_journal.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/node_report_panel.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/order_side_panel.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/pipeline_journal.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

/// What Add photo gives in a test, in place of the camera or the picker.
Future<List<PickedOrderFile>> Function(String title)? _takePhotos;

/// A real one-pixel PNG, so a photo shows without a decoding error.
final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

Future<_Repo> _show(
  WidgetTester tester,
  WorkOrderRecord job, {
  List<WorkOrderLog> logs = const <WorkOrderLog>[],
  Brightness brightness = Brightness.light,
  Size size = const Size(1400, 1000),
  bool compact = false,
  bool beside = false,
}) async {
  tester.view.physicalSize = size;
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
          create: (_) =>
              WorkOrdersProvider(repository: repo)..loadWorkOrders(),
        ),
      ],
      child: MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: Scaffold(
          body: beside
              ? Center(
                  child: LayoutBuilder(
                    builder: (context, box) => OrderSidePanelHost(
                      maxWidth: box.maxWidth,
                      height: 900,
                      child: Material(
                        key: const ValueKey<String>('test_order_window'),
                        child: Builder(
                          builder: (context) {
                            final host = OrderSidePanelHost.of(context)!;
                            final open = OrderSidePanelHost.openIdOf(context);
                            return SingleChildScrollView(
                              child: JobJournal(
                                job: job,
                                compact: true,
                                reporting: open as String?,
                                onReport: (at) => host.open(
                                  at.nodeKey,
                                  (_) => NodeReportPanel(
                                    jobId: job.id,
                                    nodeKey: at.nodeKey,
                                    stageName: at.stageName,
                                    option: at.option,
                                    idle: at.idle,
                                    subtitle: 'SO-1042 · Bracket',
                                    onClose: () => host.close(at.nodeKey),
                                    upload: ({
                                      required bytes,
                                      required fileName,
                                      required contentType,
                                    }) async => 'photos/$fileName',
                                    takePhotos: _takePhotos,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                )
              : SingleChildScrollView(
                  child: JobJournal(job: job, compact: compact),
                ),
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

  testWidgets('on a phone what happened goes under the line, beside it on '
      'a desktop', (tester) async {
    const logs = [
      WorkOrderLog(
        id: 3,
        workOrderId: 42,
        eventType: 'pieces_finished',
        payload: {'from': 'k5', 'to': 'k6', 'pieces': 10},
        actorName: 'Ramesh',
        createdAt: '2026-12-21T09:00:00Z',
      ),
    ];
    await _show(tester, _order(_onTraub()), logs: logs, size: const Size(412, 1600));
    expect(tester.takeException(), isNull);
    expect(_key('job_journal_stacked'), findsOneWidget);
    final turning = tester.getRect(_key('job_journal_node_k6'));
    final happened = tester.getRect(_key('job_journal_happened'));
    expect(happened.top, greaterThan(turning.bottom));
    expect(happened.width, closeTo(412, 4));
    expect(turning.width, greaterThan(250));

    await _show(tester, _order(_onTraub()), logs: logs);
    expect(_key('job_journal_stacked'), findsNothing);
    final wide = tester.getRect(_key('job_journal_happened'));
    expect(wide.width, closeTo(340, 1));
    expect(wide.left, greaterThan(tester.getRect(_key('job_journal_node_k6')).right));
  });

  JobLineLook look(WidgetTester tester, String key) =>
      tester.widget<JobLineCapsule>(_key(key)).look;

  testWidgets('in an order the pipeline is one row of capsules: done, now '
      'and waiting each in its own colour, and no drawing', (tester) async {
    await _show(
      tester,
      _order(_onTraub()),
      compact: true,
      logs: const [
        WorkOrderLog(
          id: 3,
          workOrderId: 42,
          eventType: 'pieces_finished',
          payload: {'from': 'k5', 'to': 'k6', 'pieces': 10},
          actorName: 'Ramesh',
          createdAt: '2026-12-21T09:00:00Z',
        ),
      ],
    );
    expect(tester.takeException(), isNull);
    expect(_key('job_line_42'), findsOneWidget);
    expect(_key('job_journal_node_k6'), findsNothing);
    expect(_key('job_journal_happened'), findsNothing);

    expect(look(tester, 'job_line_node_k1'), JobLineLook.done);
    expect(look(tester, 'job_line_node_k5'), JobLineLook.done);
    expect(look(tester, 'job_line_node_k6'), JobLineLook.now);
    expect(look(tester, 'job_line_end_42'), JobLineLook.waiting);
    // The option each node went through is written on its capsule.
    expect(find.textContaining('Client procured'), findsWidgets);
    expect(find.textContaining('Traub'), findsWidgets);
    expect(find.textContaining('CNC Lathe-1'), findsNothing);
    // The last thing that happened, on one line.
    expect(_key('job_line_last_42'), findsOneWidget);

    // One row, left to right.
    final material = tester.getRect(_key('job_line_node_k1'));
    final turning = tester.getRect(_key('job_line_node_k6'));
    expect(turning.left, greaterThan(material.right));
    expect(turning.top, closeTo(material.top, 1));
  });

  testWidgets('a capsule row is worked by keyboard: Tab to Mark done, Enter',
      (tester) async {
    final repo = await _show(tester, _order(_onTraub()), compact: true);
    final button = _key('job_journal_done_k6');
    expect(button, findsOneWidget);
    expect(find.text('Mark Turning done'), findsOneWidget);

    var tabs = 0;
    while (!Focus.of(tester.element(find.descendant(
          of: button,
          matching: find.byType(Text),
        ).first)).hasFocus &&
        tabs < 20) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      tabs++;
    }
    expect(tabs, lessThan(20));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    final sent = repo.lotActions.single as FinishPieces;
    expect(sent.nodeKey, 'k8');
    expect(sent.pieces, 10);
  });

  testWidgets('a node waiting for a pick is amber, its options are buttons, '
      'and time up is red', (tester) async {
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
      compact: true,
    );
    expect(look(tester, 'job_line_node_k1'), JobLineLook.pick);
    expect(look(tester, 'job_line_node_k5'), JobLineLook.waiting);
    expect(find.text('Client procured · 2 days'), findsOneWidget);
    await tester.tap(_key('job_journal_pick_k3'));
    await tester.pumpAndSettle();
    final sent = repo.lotActions.single as DividePieces;
    expect(sent.ways, [0, 10]);

    final late = _onTraub();
    await _show(
      tester,
      _order(
        JobLots(
          entered: 10,
          places: late.places,
          visits: late.visits,
          moves: [
            _move(4, 'k6', 'k8', ago: const Duration(hours: 7)),
            ...late.moves.skip(1),
          ],
        ),
      ),
      compact: true,
    );
    expect(look(tester, 'job_line_node_k6'), JobLineLook.timeUp);
    expect(find.textContaining('Time up'), findsWidgets);
  });

  testWidgets('a stage clicked in the row opens its report beside the order, '
      'which sends what the phone sends', (tester) async {
    final repo = await _show(
      tester,
      _order(_onTraub()),
      size: const Size(1900, 1000),
      beside: true,
      logs: const [
        WorkOrderLog(
          id: 7,
          workOrderId: 42,
          eventType: 'node_reported',
          payload: {
            'nodeKey': 'k8',
            'state': 'working',
            'pieces': 6,
            'weightMg': 29000000,
            'note': 'Chuck jaws changed.',
            'source': 'phone',
            'occurredAt': '2026-12-21T06:10:00Z',
          },
          actorName: 'Ramesh',
          createdAt: '2026-12-21T06:10:00Z',
        ),
      ],
    );
    expect(_key('order_side_panel'), findsNothing);
    final alone = tester.getRect(_key('test_order_window'));

    await tester.tap(_key('job_line_open_k6'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(_key('order_side_panel'), findsOneWidget);
    expect(find.text('Report on Turning'), findsOneWidget);
    expect(find.text('Traub · SO-1042 · Bracket'), findsOneWidget);
    // The window moved left to make room; the panel is beside it.
    final window = tester.getRect(_key('test_order_window'));
    final panel = tester.getRect(_key('order_side_panel'));
    expect(window.left, lessThan(alone.left));
    expect(panel.left, greaterThan(window.right));
    expect(
      tester.widget<JobLineCapsule>(_key('job_line_node_k6')).selected,
      isTrue,
    );
    // What the manager sent from the phone is there.
    expect(find.text('Still working · 6 pcs · 29 kg'), findsOneWidget);
    expect(find.textContaining('Ramesh · phone'), findsOneWidget);
    expect(find.text('Chuck jaws changed.'), findsOneWidget);

    // Kept as lots: Done now starts at none; the ten done, weighed, noted,
    // sent. Pieces done say Done; there is no Working/Done switch.
    expect(
      tester.widget<TextField>(_key('node_report_pieces')).controller!.text,
      '0',
    );
    expect(_key('node_report_state_done'), findsNothing);
    await tester.enterText(_key('node_report_pieces'), '10');
    await tester.enterText(_key('node_report_weight'), '48.5');
    await tester.enterText(_key('node_report_note'), 'Manager on leave.');
    await tester.tap(_key('node_report_send'));
    await tester.pumpAndSettle();
    final sent = repo.lotActions.single as ReportNode;
    expect(sent.nodeKey, 'k8');
    expect(sent.state, NodeReportState.done);
    expect(sent.pieces, 10);
    expect(sent.weightMg, 48500000);
    expect(sent.note, 'Manager on leave.');
    expect(sent.source, NodeReportSource.desktop);
    expect(sent.requestKey, isNotEmpty);

    // Esc closes it, and the window has its room back.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_key('order_side_panel'), findsNothing);
    expect(tester.getRect(_key('test_order_window')), alone);
  });

  testWidgets('Add photo takes several photos; × takes one off; the report '
      'sends them all, in order', (tester) async {
    String? askedFor;
    _takePhotos = (title) async {
      askedFor = title;
      return [
        PickedOrderFile(name: 'a.png', bytes: _png),
        PickedOrderFile(name: 'b.png', bytes: _png),
        PickedOrderFile(name: 'c.png', bytes: _png),
      ];
    };
    addTearDown(() => _takePhotos = null);
    final repo = await _show(
      tester,
      _order(_onTraub()),
      size: const Size(1900, 1000),
      beside: true,
    );
    await tester.tap(_key('job_line_open_k6'));
    await tester.pumpAndSettle();
    await tester.tap(_key('node_report_photo'));
    await tester.pumpAndSettle();
    expect(askedFor, 'SO-1042 · Bracket · Turning');
    for (var i = 0; i < 3; i++) {
      expect(_key('node_report_photo_$i'), findsOneWidget);
    }
    expect(find.text('Photos'), findsOneWidget);
    await tester.tap(_key('node_report_photo_off_1'));
    await tester.pumpAndSettle();
    expect(_key('node_report_photo_2'), findsNothing);

    await tester.enterText(_key('node_report_pieces'), '10');
    await tester.tap(_key('node_report_send'));
    await tester.pumpAndSettle();
    final sent = repo.lotActions.single as ReportNode;
    expect(sent.photoKeys, ['photos/a.png', 'photos/c.png']);
    expect(sent.photoKey, 'photos/a.png');
    // Sent: the row is empty again for the next report.
    expect(_key('node_report_photo_0'), findsNothing);
  });

  testWidgets('a report is checked before it is sent, and a stage whose '
      'pieces moved on can be read but not reported on', (tester) async {
    final repo = await _show(
      tester,
      _order(_onTraub()),
      size: const Size(1900, 1000),
      beside: true,
    );
    await tester.tap(_key('job_line_open_k6'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('node_report_pieces'), '11');
    await tester.enterText(_key('node_report_weight'), 'abc');
    await tester.tap(_key('node_report_send'));
    await tester.pumpAndSettle();
    expect(find.text('10 here'), findsOneWidget);
    expect(find.text('Kilograms, above 0'), findsOneWidget);
    expect(repo.lotActions, isEmpty);

    // Pre-processing is done: its report opens to be read, with no send.
    await tester.tap(_key('job_line_open_k5'));
    await tester.pumpAndSettle();
    expect(find.text('Report on Pre-processing'), findsOneWidget);
    expect(_key('node_report_send'), findsNothing);
    // The Done at the end of the row is not a stage: it opens nothing.
    expect(_key('job_line_open_end'), findsNothing);
  });

  testWidgets('a part that goes one stage at a time reports on the stage it '
      'is at; a stage not reached yet opens drawn disabled, with why', (
    tester,
  ) async {
    final job = WorkOrderRecord(
      id: 42,
      woNo: 'WO-42',
      orderItemId: 9,
      orderNo: 'SO-1042',
      itemId: 4,
      itemName: 'Bracket',
      clientName: 'Asha Industries',
      pipelineId: 5,
      pipelineVersion: 1,
      targetQty: 12,
      createdAt: _ago(const Duration(days: 3)),
      stages: [
        JobStage(
          seq: 1,
          stageId: 2,
          name: 'Pre-processing',
          nodeKey: 'k5',
          isCurrent: true,
          startedAt: _ago(const Duration(hours: 2)),
        ),
        const JobStage(seq: 2, stageId: 3, name: 'Traub', nodeKey: 'k8'),
      ],
    );
    final repo = await _show(
      tester,
      job,
      size: const Size(1900, 1000),
      beside: true,
    );
    expect(job.lots, isNull);

    // Pre-processing, where the part is: all twelve pieces are there.
    await tester.tap(_key('job_line_open_k5'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Report on Pre-processing'), findsOneWidget);
    expect(
      tester.widget<TextField>(_key('node_report_pieces')).controller!.text,
      '12',
    );
    await tester.tap(_key('node_report_state_done'));
    await tester.tap(_key('node_report_send'));
    await tester.pumpAndSettle();
    final sent = repo.lotActions.single as ReportNode;
    expect(sent.nodeKey, 'k5');
    expect(sent.state, NodeReportState.done);
    expect(sent.pieces, 12);

    // Turning, not reached: it opens, but nothing can be sent, and it says
    // why.
    await tester.tap(_key('job_line_open_k6'));
    await tester.pumpAndSettle();
    expect(find.text('Report on Turning'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(_key('node_report_send')).onPressed,
      isNull,
    );
    expect(find.byTooltip('No pieces here yet'), findsWidgets);
  });

  test('a report is said in one line', () {
    expect(
      nodeReportLine(const {'state': 'done', 'pieces': 1, 'weightMg': 1000000000}),
      'Done · 1 pc · 1000 kg',
    );
    expect(
      nodeReportLine(const {'state': 'working', 'pieces': 6}),
      'Still working · 6 pcs',
    );
  });
}
