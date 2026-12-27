import 'dart:convert';

import 'package:core_erp/core/workspace/workspace_profile.dart';
import 'package:core_erp/features/manager_phone/manager_phone_shell.dart';
import 'package:core_erp/features/owner_phone/owner_order_now.dart';
import 'package:core_erp/features/owner_phone/owner_phone_shell.dart';
import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/process_routes/domain/pipeline_graph.dart';
import 'package:core_erp/features/work_orders/data/owner_week.dart';
import 'package:core_erp/features/work_orders/data/pipeline_alerts.dart';
import 'package:core_erp/features/work_orders/data/work_order_repository.dart';
import 'package:core_erp/features/work_orders/domain/work_order_models.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/pipeline_across.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

// The owner's phone app (owner, 2026-12-26; skill cnc-owner-manager §0.5):
// bottom tabs Today, Production, Alerts, This week; one order read only,
// with a note added on a node.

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
  _Repo(this.jobs);

  List<WorkOrderRecord> jobs;
  final List<LotAction> lotActions = <LotAction>[];

  @override
  Future<WorkOrderRecord> getWorkOrder(int id) async {
    final job = jobs.firstWhere((one) => one.id == id);
    return job.copyWith(updatedAt: job.updatedAt);
  }

  @override
  Future<WorkOrderRecord> moveLots(int id, LotAction action) async {
    lotActions.add(action);
    return jobs.firstWhere((one) => one.id == id);
  }

  @override
  Future<List<WorkOrderRecord>> listWorkOrders({
    String status = '',
    int? machineId,
    String search = '',
  }) async => jobs;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Alerts extends PipelineAlertsService {
  _Alerts(this.alerts, this.weekRead);

  final List<PipelineAlert> alerts;
  final OwnerWeek weekRead;

  @override
  Future<List<PipelineAlert>> open() async => alerts;

  @override
  Future<OwnerWeek> week() async => weekRead;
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

const _stages = <JobStage>[
  JobStage(
    seq: 1,
    stageId: 1,
    name: 'Self procured',
    groupName: 'Material',
    code: 'material-processing',
    nodeKey: 'k2',
  ),
  JobStage(
    seq: 2,
    stageId: 2,
    name: 'Client procured',
    groupName: 'Material',
    code: 'material-processing',
    nodeKey: 'k3',
  ),
  JobStage(seq: 3, stageId: 3, name: 'Pre-processing', nodeKey: 'k5'),
  JobStage(
    seq: 4,
    stageId: 4,
    name: 'CNC Lathe-1',
    groupName: 'Turning',
    nodeKey: 'k7',
  ),
  JobStage(
    seq: 5,
    stageId: 5,
    name: 'Traub',
    groupName: 'Turning',
    nodeKey: 'k8',
  ),
];

/// Client procured and Pre-processing done; Turning on Traub for an hour.
WorkOrderRecord _onTraub() => WorkOrderRecord(
  id: 42,
  woNo: 'WO-42',
  orderItemId: 9,
  orderNo: 'SO-1042',
  itemId: 4,
  itemName: 'Flange shaft',
  clientName: 'Shree Engineering',
  pipelineId: 5,
  pipelineVersion: 1,
  targetQty: 10,
  status: WorkOrderStatus.inProgress,
  createdAt: _ago(const Duration(days: 3)),
  stages: _stages,
  lots: JobLots(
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
  ),
);

/// Waiting at the Material pick.
WorkOrderRecord _atMaterial() => WorkOrderRecord(
  id: 44,
  woNo: 'WO-44',
  orderItemId: 11,
  orderNo: 'SO-1044',
  itemId: 6,
  itemName: 'Piston rod',
  clientName: 'Kulkarni Hydraulics',
  pipelineId: 5,
  pipelineVersion: 1,
  targetQty: 4,
  status: WorkOrderStatus.inProgress,
  createdAt: _ago(const Duration(hours: 5)),
  stages: _stages,
  lots: JobLots(
    entered: 4,
    places: const [LotPlace(nodeKey: 'k1', pieces: 4)],
    moves: [_move(10, null, 'k1', ago: const Duration(hours: 5))],
    visits: const [LotVisit(nodeKey: 'k1', came: 4)],
  ),
);

PipelineAlert _late() => PipelineAlert(
  id: 7,
  workOrderId: 44,
  orderNo: 'SO-1044',
  itemName: 'Piston rod',
  nodeKey: 'k1',
  kind: PipelineAlertKind.late,
  waitingSince: DateTime.now().subtract(const Duration(days: 2)),
  dueAt: DateTime.now().subtract(const Duration(hours: 1)),
  raisedAt: DateTime.now().subtract(const Duration(minutes: 20)),
  pieces: 4,
  stepName: 'Material',
  message: 'Time up',
);

OwnerWeek _week() => OwnerWeek(
  weekStart: DateTime.now().subtract(const Duration(days: 2)),
  waits: const [
    OwnerWeekWait(
      name: 'Material',
      average: Duration(days: 1, hours: 6),
      pieces: 14,
      ordersNow: 1,
    ),
    OwnerWeekWait(name: 'Traub', average: Duration(hours: 5), ordersNow: 1, pieces: 3),
  ],
  timeUps: const [
    OwnerWeekTimeUp(stepName: 'Material', machineNames: 'Self procured', times: 2),
  ],
  ordersDone: 1,
  nodesDone: 9,
  notes: 3,
  latest: [
    OwnerFloorSaid(
      log: WorkOrderLog(
        id: 90,
        workOrderId: 42,
        eventType: 'node_reported',
        note: 'Pre-processing: done',
        createdAt: _ago(const Duration(hours: 2)),
        payload: const {'state': 'done', 'pieces': 10, 'weightMg': 940000000},
        actorName: 'Anil',
      ),
      orderNo: 'SO-1042',
      itemName: 'Flange shaft',
    ),
  ],
);

Future<_Repo> _pump(WidgetTester tester, {bool manager = false}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final repo = _Repo([_onTraub(), _atMaterial()]);
  final routes = ProcessRouteService(
    baseUrl: 'http://server',
    client: MockClient(
      (request) async => http.Response(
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
      ),
    ),
  );
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<ProcessRouteService>.value(value: routes),
        ChangeNotifierProvider<WorkOrdersProvider>(
          create: (_) => WorkOrdersProvider(repository: repo),
        ),
        ChangeNotifierProvider<PipelineAlertsProvider>(
          // Only the owner gets alerts.
          create: (_) => PipelineAlertsProvider(
            service: _Alerts(manager ? const [] : [_late()], _week()),
          ),
        ),
      ],
      child: MaterialApp(
        home: manager
            ? ManagerPhoneShell(
                userName: 'Anil',
                upload:
                    ({
                      required bytes,
                      required fileName,
                      required contentType,
                    }) async => 'photo-key',
                fetch: (_) async => null,
              )
            : const OwnerPhoneShell(userName: 'Owner'),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return repo;
}

void main() {
  test('the phone app is for the owner, on a phone, where the workspace has it', () {
    const phone = Size(390, 844);
    const desk = Size(1440, 900);
    expect(WorkspaceProfile.cnc.ownerPhoneApp, isTrue);
    expect(WorkspaceProfile.manufacturing.ownerPhoneApp, isFalse);
    expect(OwnerPhoneShell.wanted(ownerPhoneApp: true, superAdmin: true, size: phone), isTrue);
    expect(OwnerPhoneShell.wanted(ownerPhoneApp: true, superAdmin: false, size: phone), isFalse);
    expect(OwnerPhoneShell.wanted(ownerPhoneApp: true, superAdmin: true, size: desk), isFalse);
    expect(OwnerPhoneShell.wanted(ownerPhoneApp: false, superAdmin: true, size: phone), isFalse);
  });

  test('an order is said by where its pieces are', () {
    final traub = ownerNowOf(_onTraub(), const []);
    expect(traub.line, 'Turning on Traub');
    expect(traub.look, OwnerOrderLook.now);
    expect((traub.at, traub.of), (3, 3));
    expect(traub.node, 'Turning');

    final material = ownerNowOf(_atMaterial(), const []);
    expect(material.line, 'Pick one: Material');
    expect(material.look, OwnerOrderLook.pick);
    expect(material.atMaterial, isTrue);

    expect(ownerNowOf(_onTraub(), [_late()]).look, OwnerOrderLook.now);
    final material2 = ownerNowOf(_atMaterial(), [_late()]);
    expect(material2.look, OwnerOrderLook.timeUp);
    expect(material2.line, 'Time up: Material');
  });

  testWidgets('Today counts the floor and a tile opens Production filtered', (tester) async {
    await _pump(tester);
    expect(_key('owner_today'), findsOneWidget);
    expect(find.text('In production'), findsOneWidget);
    expect(find.text('2'), findsWidgets);
    // SO-1044 waits at the Material pick past its time: it needs the owner.
    expect(find.textContaining('Time up: Material'), findsWidgets);
    expect(find.text('Anil · 2 h'), findsNothing);
    expect(find.textContaining('Pre-processing · Done · 10 pcs · 940 kg'), findsOneWidget);

    await tester.tap(_key('owner_tile_At material'));
    await tester.pumpAndSettle();
    expect(_key('owner_production'), findsOneWidget);
    expect(_key('owner_chip_filter'), findsOneWidget);
    expect(_key('owner_order_44'), findsOneWidget);
    expect(_key('owner_order_42'), findsNothing);

    await tester.ensureVisible(_key('owner_chip_filter'));
    await tester.pumpAndSettle();
    await tester.tap(_key('owner_chip_filter'));
    await tester.pumpAndSettle();
    expect(_key('owner_order_42'), findsOneWidget);
    expect(find.text('Shree Engineering'), findsOneWidget);
    expect(find.text('Turning on Traub'), findsOneWidget);
  });

  testWidgets('Alerts and This week read what the server said', (tester) async {
    await _pump(tester);
    expect(_key('owner_tab_badge'), findsOneWidget);
    await tester.tap(_key('owner_tab_2'));
    await tester.pumpAndSettle();
    expect(find.text('Time up: SO-1044 · Material'), findsOneWidget);

    await tester.tap(_key('owner_tab_3'));
    await tester.pumpAndSettle();
    expect(find.text('Where orders wait longest'), findsOneWidget);
    expect(find.text('1 day 6 h'), findsOneWidget);
    expect(find.text('Material · Self procured'), findsOneWidget);
    expect(find.text('nodes done'), findsOneWidget);

    await tester.tap(_key('owner_wait_Traub'));
    await tester.pumpAndSettle();
    expect(_key('owner_order_42'), findsOneWidget);
    expect(_key('owner_order_44'), findsNothing);
  });

  testWidgets('one order is read only; a note goes on the node', (tester) async {
    final repo = await _pump(tester);
    await tester.tap(_key('owner_tab_1'));
    await tester.pumpAndSettle();
    await tester.tap(_key('owner_order_42'));
    await tester.pumpAndSettle();
    expect(_key('owner_order_screen_SO-1042'), findsOneWidget);
    // No entries but notes: no Mark done, no picks, one note button.
    expect(find.textContaining('Mark '), findsNothing);
    expect(find.text('Add a note on Turning'), findsOneWidget);

    final note = _key('owner_note_open_42');
    await tester.tap(note);
    await tester.pumpAndSettle();
    expect(find.text('Note on Turning'), findsOneWidget);
    expect(find.text('SO-1042 · Flange shaft · Shree Engineering'), findsOneWidget);
    await tester.enterText(_key('owner_note_text'), 'Watch the chuck.');
    await tester.pump();
    await tester.tap(_key('owner_note_add'));
    await tester.pumpAndSettle();
    final sent = repo.lotActions.whereType<NoteNode>().single;
    expect(sent.nodeKey, 'k8');
    expect(sent.text, 'Watch the chuck.');
    expect(find.text('Note added to Turning.'), findsOneWidget);
  });

  test('anyone but the owner on a CNC phone gets the manager app', () {
    const phone = Size(390, 844);
    const desk = Size(1440, 900);
    expect(ManagerPhoneShell.wanted(ownerPhoneApp: true, superAdmin: false, size: phone), isTrue);
    expect(ManagerPhoneShell.wanted(ownerPhoneApp: true, superAdmin: true, size: phone), isFalse);
    expect(ManagerPhoneShell.wanted(ownerPhoneApp: true, superAdmin: false, size: desk), isFalse);
    expect(ManagerPhoneShell.wanted(ownerPhoneApp: false, superAdmin: false, size: phone), isFalse);
  });

  List<PipelineDotLook> looksOf(WidgetTester tester, String key) => [
    for (final node in tester.widget<PipelineAcross>(_key(key)).nodes) node.look,
  ];

  testWidgets('each order card has its nodes across in circles', (tester) async {
    await _pump(tester);
    await tester.tap(_key('owner_tab_1'));
    await tester.pumpAndSettle();
    expect(looksOf(tester, 'owner_order_circles_42'), [
      PipelineDotLook.done,
      PipelineDotLook.done,
      PipelineDotLook.now,
    ]);
    // Waiting at the Material pick past its time.
    expect(looksOf(tester, 'owner_order_circles_44'), [
      PipelineDotLook.timeUp,
      PipelineDotLook.waiting,
      PipelineDotLook.waiting,
    ]);
    expect(find.text('Pre-processing'), findsWidgets);
  });

  testWidgets('one order: circles across, a node tapped shows its card', (tester) async {
    await _pump(tester);
    await tester.tap(_key('owner_tab_1'));
    await tester.pumpAndSettle();
    await tester.tap(_key('owner_order_42'));
    await tester.pumpAndSettle();
    expect(_key('job_across_42'), findsOneWidget);
    expect(find.text('Turning now'), findsOneWidget);
    expect(find.text('3 of 3'), findsWidgets);
    expect(_key('job_across_node_k6'), findsOneWidget);
    expect(find.text('Turning · on Traub'), findsOneWidget);

    await tester.tap(_key('pipeline_across_k1'));
    await tester.pumpAndSettle();
    expect(_key('job_across_node_k1'), findsOneWidget);
    expect(find.text('Material · on Client procured'), findsOneWidget);
    // The note still goes on where the pieces are.
    expect(find.text('Add a note on Turning'), findsOneWidget);
  });

  testWidgets('manager: no time up; the Update panel beside the node now; Done moves the pieces on', (tester) async {
    final repo = await _pump(tester, manager: true);
    expect(_key('manager_phone_shell'), findsOneWidget);
    expect(_key('owner_chip_timeUp'), findsNothing);
    await tester.tap(_key('owner_order_42'));
    await tester.pumpAndSettle();
    expect(_key('manager_order_screen_SO-1042'), findsOneWidget);
    expect(_key('job_rail_42'), findsOneWidget);
    expect(_key('job_rail_node_k6'), findsOneWidget);
    expect(_key('manager_report_42_k8'), findsOneWidget);
    expect(find.text('Update'), findsOneWidget);

    await tester.ensureVisible(_key('node_report_state_done'));
    await tester.tap(_key('node_report_state_done'));
    await tester.pump();
    await tester.enterText(_key('node_report_pieces'), '10');
    await tester.pump();
    await tester.ensureVisible(_key('node_report_send'));
    await tester.tap(_key('node_report_send'));
    await tester.pumpAndSettle();
    final report = repo.lotActions.whereType<ReportNode>().single;
    expect(report.nodeKey, 'k8');
    expect(report.state, NodeReportState.done);
    expect(report.pieces, 10);
    expect(report.source, NodeReportSource.phone);
    final on = repo.lotActions.whereType<FinishPieces>().single;
    expect((on.nodeKey, on.pieces), ('k8', 10));
    expect(repo.lotActions.indexOf(report), lessThan(repo.lotActions.indexOf(on)));

    // A done node can be picked to report on again, once the
    // "Report sent" toast at the top has gone.
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    await tester.ensureVisible(_key('job_rail_node_k5'));
    await tester.pumpAndSettle();
    await tester.tap(_key('job_rail_node_k5'));
    await tester.pumpAndSettle();
    expect(_key('manager_report_42_k5'), findsOneWidget);
  });

  testWidgets('manager: at a pick, the panel asks which way', (tester) async {
    final repo = await _pump(tester, manager: true);
    await tester.tap(_key('owner_order_44'));
    await tester.pumpAndSettle();
    expect(_key('job_rail_pick_k1'), findsOneWidget);
    expect(find.text('Pick one: Material'), findsOneWidget);
    await tester.tap(_key('job_journal_pick_k3'));
    await tester.pumpAndSettle();
    final picked = repo.lotActions.whereType<DividePieces>().single;
    expect(picked.nodeKey, 'k1');
    expect(picked.ways, [0, 4]);
  });
}
