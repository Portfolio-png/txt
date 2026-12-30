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
import 'package:core_erp/features/work_orders/presentation/widgets/conveyor_belt.dart';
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

  final List<ScrapEntry> scrapAdded = <ScrapEntry>[];

  @override
  Future<WorkOrderRecord> addScrap(int id, ScrapEntry entry) async {
    scrapAdded.add(entry);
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

/// Pieces at many steps (owner, 2026-12-28): 4 of 10 done at
/// Pre-processing on two days, by Anil and Ravi; they went the way of Traub,
/// where 2 are taken and 2 wait. 6 are still at Pre-processing.
WorkOrderRecord _spread({
  List<WorkOrderLog> logs = const <WorkOrderLog>[],
  int scrapQty = 0,
  List<ScrapEntry> scrap = const <ScrapEntry>[],
  List<LotPlace> scrapped = const <LotPlace>[],
}) => WorkOrderRecord(
  id: 42,
  logs: logs,
  scrapQty: scrapQty,
  scrap: scrap,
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
    scrapped: scrapped,
    places: const [
      LotPlace(nodeKey: 'k5', pieces: 6),
      LotPlace(nodeKey: 'k8', pieces: 4),
    ],
    moves: [
      _move(4, 'k6', 'k8', ago: const Duration(hours: 1)),
      _move(3, 'k5', 'k6', ago: const Duration(hours: 2)),
      _move(2, 'k3', 'k5', ago: const Duration(hours: 3)),
      _move(1, 'k1', 'k3', ago: const Duration(days: 2)),
      _move(0, null, 'k1', ago: const Duration(days: 3)),
    ],
    visits: const [
      LotVisit(nodeKey: 'k1', came: 10, left: 10),
      LotVisit(nodeKey: 'k3', came: 10, left: 10),
      LotVisit(nodeKey: 'k5', came: 10, left: 4),
      LotVisit(nodeKey: 'k6', came: 4, left: 4),
      LotVisit(nodeKey: 'k8', came: 4, waiting: 2),
    ],
    finished: [
      LotFinished(nodeKey: 'k5', pieces: 3, occurredAt: _ago(const Duration(days: 1)), by: 'Anil'),
      LotFinished(nodeKey: 'k5', pieces: 1, occurredAt: _ago(const Duration(hours: 2)), by: 'Ravi'),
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

Future<_Repo> _pump(
  WidgetTester tester, {
  bool manager = false,
  List<WorkOrderRecord>? jobs,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final repo = _Repo(jobs ?? [_onTraub(), _atMaterial()]);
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
    expect(OwnerPhoneShell.wanted(ownerPhoneApp: true, superAdmin: true, size: desk, handheld: true), isTrue);
    expect(OwnerPhoneShell.wanted(ownerPhoneApp: false, superAdmin: true, size: desk, handheld: true), isFalse);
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

  testWidgets('Today says first what needs the owner, then pieces, then the floor', (tester) async {
    await _pump(tester);
    expect(_key('owner_today'), findsOneWidget);
    // No coloured tiles: one card for the order past its time.
    expect(_key('owner_tile_In production'), findsNothing);
    expect(_key('owner_needs_you'), findsOneWidget);
    expect(_key('owner_all_on_time'), findsNothing);
    expect(find.text('SO-1044 · Piston rod'), findsOneWidget);
    expect(find.textContaining('Time up: Material'), findsWidgets);
    expect(find.text('Open SO-1044'), findsOneWidget);
    expect(_key('owner_today_pieces'), findsOneWidget);
    expect(find.text('Pieces done today, at any step'), findsOneWidget);
    expect(find.text('Anil · 2 h'), findsNothing);
    expect(find.textContaining('Pre-processing · Done · 10 pcs · 940 kg'), findsOneWidget);

    await tester.tap(_key('owner_needs_you_open'));
    await tester.pumpAndSettle();
    expect(_key('owner_order_screen_SO-1044'), findsOneWidget);
  });

  testWidgets('Production: late first, one sort, pieces the big number', (tester) async {
    await _pump(tester);
    await tester.tap(_key('owner_tab_1'));
    await tester.pumpAndSettle();
    expect(_key('owner_production'), findsOneWidget);
    expect(find.text('Late first'), findsOneWidget);
    expect(_key('owner_chip_timeUp'), findsNothing);
    expect(_key('owner_chip_now'), findsNothing);
    // SO-1044 is past its time: it comes before SO-1042.
    final late = tester.getTopLeft(_key('owner_order_44')).dy;
    final onTime = tester.getTopLeft(_key('owner_order_42')).dy;
    expect(late, lessThan(onTime));
    expect(_key('owner_order_pieces_42'), findsOneWidget);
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
    // The same conveyor as the manager's; the step now is open to read,
    // with no report: no Mark done, no picks, no pieces, one note button.
    expect(_key('job_rail_42'), findsOneWidget);
    expect(_key('owner_step_42_k8'), findsOneWidget);
    expect(find.textContaining('Mark '), findsNothing);
    expect(_key('node_report_pieces'), findsNothing);
    expect(_key('node_report_send'), findsNothing);

    final note = _key('node_report_add_note');
    await tester.ensureVisible(note);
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
    expect(ManagerPhoneShell.wanted(ownerPhoneApp: true, superAdmin: false, size: desk, handheld: true), isTrue);
    expect(ManagerPhoneShell.wanted(ownerPhoneApp: true, superAdmin: true, size: desk, handheld: true), isFalse);
    expect(ManagerPhoneShell.wanted(ownerPhoneApp: false, superAdmin: false, size: phone), isFalse);
  });

  PipelineDotLook lookOf(WidgetTester tester, String key) =>
      tester.widget<ConveyorStation>(_key(key)).look;

  testWidgets('each order card has its conveyor, small and left to right', (tester) async {
    await _pump(tester);
    await tester.tap(_key('owner_tab_1'));
    await tester.pumpAndSettle();
    expect(_key('owner_order_belt_42'), findsOneWidget);
    expect(lookOf(tester, 'job_mini_42_k1'), PipelineDotLook.done);
    expect(lookOf(tester, 'job_mini_42_k5'), PipelineDotLook.done);
    expect(lookOf(tester, 'job_mini_42_k6'), PipelineDotLook.now);
    expect(tester.widget<ConveyorStation>(_key('job_mini_42_k6')).across, isTrue);
    // Waiting at the Material pick: ringed amber; the line under it says
    // its time is up, from the alert.
    expect(lookOf(tester, 'job_mini_44_k1'), PipelineDotLook.pick);
    expect(lookOf(tester, 'job_mini_44_k6'), PipelineDotLook.waiting);
    expect(find.byType(ConveyorEndSpot), findsNWidgets(2));
  });

  testWidgets('owner, one order: a step tapped shows its pieces and days to read, with a note', (tester) async {
    await _pump(tester, jobs: [_spread(), _atMaterial()]);
    await tester.tap(_key('owner_tab_1'));
    await tester.pumpAndSettle();
    // The card shows the pieces waiting before Turning as a crate.
    expect(_key('job_mini_crate_42_k6'), findsOneWidget);
    await tester.tap(_key('owner_order_42'));
    await tester.pumpAndSettle();
    expect(_key('job_rail_crate_k6'), findsOneWidget);
    await tester.ensureVisible(_key('job_rail_node_k5'));
    await tester.tap(_key('job_rail_node_k5'));
    await tester.pumpAndSettle();
    expect(_key('owner_step_42_k5'), findsOneWidget);
    expect(find.text('Pre-processing'), findsWidgets);
    expect(_key('node_report_days_scale'), findsOneWidget);
    expect(find.textContaining('3 done on'), findsOneWidget);
    expect(_key('node_report_pieces'), findsNothing);
    expect(_key('node_report_add_note'), findsOneWidget);
  });

  testWidgets('a step is done only once every piece has left it; until then more are to come', (tester) async {
    final spread = _spread();
    final passed = spread.copyWith(
      completedQty: 4,
      lots: JobLots(
        entered: 10,
        places: const [
          LotPlace(nodeKey: 'k5', pieces: 6),
          LotPlace(nodeKey: 'end', pieces: 4),
        ],
        moves: spread.lots!.moves,
        visits: const [
          LotVisit(nodeKey: 'k1', came: 10, left: 10),
          LotVisit(nodeKey: 'k3', came: 10, left: 10),
          LotVisit(nodeKey: 'k5', came: 10, left: 4),
          LotVisit(nodeKey: 'k6', came: 4, left: 4),
          LotVisit(nodeKey: 'k8', came: 4, left: 4),
        ],
        finished: spread.lots!.finished,
      ),
    );
    await _pump(tester, manager: true, jobs: [passed, _atMaterial()]);
    await tester.tap(_key('owner_order_42'));
    await tester.pumpAndSettle();
    // Every piece has left the steps before Pre-processing: done.
    expect(tester.widget<ConveyorStation>(_key('job_rail_station_k1')).look, PipelineDotLook.done);
    // 4 went through Turning, but 6 still work at Pre-processing: not done.
    expect(tester.widget<ConveyorStation>(_key('job_rail_station_k6')).look, PipelineDotLook.waiting);
  });

  testWidgets('manager: pieces at many steps; a crate of those waiting, Take takes some, a step shows its days', (tester) async {
    final repo = await _pump(tester, manager: true, jobs: [_spread(), _atMaterial()]);
    await tester.tap(_key('owner_order_42'));
    await tester.pumpAndSettle();
    // Pre-processing still works on 6 while Traub has 4: two boxes.
    expect(tester.widget<ConveyorStation>(_key('job_rail_station_k5')).look, PipelineDotLook.now);
    expect(tester.widget<ConveyorStation>(_key('job_rail_station_k5')).done, 4);
    expect(tester.widget<ConveyorStation>(_key('job_rail_station_k6')).look, PipelineDotLook.now);
    // 2 wait before Turning in a crate on the belt.
    expect(tester.widget<ConveyorStation>(_key('job_rail_crate_k6')).crate, isTrue);
    expect(find.text('2 waiting'), findsOneWidget);

    // The first step busy is picked first; Turning tapped, its panel takes
    // them.
    expect(_key('manager_report_42_k5'), findsOneWidget);
    await tester.tap(_key('job_rail_node_k6'));
    await tester.pumpAndSettle();
    expect(_key('manager_report_42_k8'), findsOneWidget);
    expect(_key('node_report_take_mode'), findsOneWidget);
    expect(find.text('Take 2'), findsNothing, reason: '2 of 4 are taken already, so Done is shown first');
    await tester.ensureVisible(_key('node_report_take_mode'));
    await tester.tap(_key('node_report_take_mode'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('node_report_take'), '1');
    await tester.pump();
    expect(find.text('Take 1'), findsOneWidget);
    await tester.ensureVisible(_key('node_report_send'));
    await tester.tap(_key('node_report_send'));
    await tester.pumpAndSettle();
    final take = repo.lotActions.whereType<TakePieces>().single;
    expect(take.nodeKey, 'k8');
    expect(take.pieces, 1);

    // Pre-processing tapped: the panel's tail moves to it; its days below.
    await tester.ensureVisible(_key('job_rail_node_k5'));
    await tester.pumpAndSettle();
    await tester.tap(_key('job_rail_node_k5'));
    await tester.pumpAndSettle();
    expect(_key('manager_report_42_k5'), findsOneWidget);
    expect(find.text('Done 4'), findsOneWidget);
    expect(find.text('Send 0 to Turning'), findsNothing);
    await tester.enterText(_key('node_report_pieces'), '2');
    await tester.pump();
    expect(find.text('Send 2 to Turning'), findsOneWidget);
    expect(_key('node_report_days_scale'), findsOneWidget);
    expect(find.textContaining('3 done on'), findsOneWidget);
    expect(find.textContaining('Anil'), findsOneWidget);
    expect(find.textContaining('Ravi'), findsOneWidget);
  });

  testWidgets('manager: scrap at every step, pieces and kg, sent with the report', (tester) async {
    final repo = await _pump(tester, manager: true, jobs: [_spread(), _atMaterial()]);
    await tester.tap(_key('owner_order_42'));
    await tester.pumpAndSettle();
    expect(_key('manager_report_42_k5'), findsOneWidget);
    await tester.ensureVisible(_key('node_report_pieces'));
    await tester.enterText(_key('node_report_pieces'), '2');
    await tester.ensureVisible(_key('node_report_scrap_pieces'));
    await tester.enterText(_key('node_report_scrap_pieces'), '1');
    await tester.enterText(_key('node_report_scrap_weight'), '0.5');
    await tester.pump();
    expect(find.text('Send 2 to Turning, scrap 1'), findsOneWidget);
    await tester.ensureVisible(_key('node_report_send'));
    await tester.tap(_key('node_report_send'));
    await tester.pumpAndSettle();
    final report = repo.lotActions.whereType<ReportNode>().single;
    expect((report.nodeKey, report.pieces), ('k5', 2));
    final scrap = repo.lotActions.whereType<ScrapPieces>().single;
    expect((scrap.nodeKey, scrap.pieces), ('k5', 1));
    final kg = repo.scrapAdded.single;
    expect((kg.weightMg, kg.stageId), (500000, 3));
  });

  testWidgets('manager: only scrap sends no report, only the scrap', (tester) async {
    final repo = await _pump(tester, manager: true, jobs: [_spread(), _atMaterial()]);
    await tester.tap(_key('owner_order_42'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(_key('node_report_scrap_pieces'));
    await tester.enterText(_key('node_report_scrap_pieces'), '2');
    await tester.pump();
    expect(find.text('Scrap 2'), findsOneWidget);
    await tester.ensureVisible(_key('node_report_send'));
    await tester.tap(_key('node_report_send'));
    await tester.pumpAndSettle();
    expect(repo.lotActions.whereType<ReportNode>(), isEmpty);
    expect(repo.lotActions.whereType<ScrapPieces>().single.pieces, 2);
    expect(repo.scrapAdded, isEmpty);
  });

  testWidgets('scrap shows on its step and, summed, at the top of the owner\'s order', (tester) async {
    final scrapped = _spread(
      scrapQty: 1,
      scrap: const [ScrapEntry(id: 3, weightMg: 500000, stageId: 3, stageName: 'Pre-processing')],
      scrapped: const [LotPlace(nodeKey: 'k5', pieces: 1)],
      logs: const [
        WorkOrderLog(
          id: 71,
          workOrderId: 42,
          eventType: 'pieces_scrapped',
          payload: {'from': 'k5', 'pieces': 1},
          actorName: 'Anil',
          createdAt: '2026-12-30T09:00:00Z',
        ),
        WorkOrderLog(
          id: 72,
          workOrderId: 42,
          eventType: 'scrap_logged',
          payload: {'weightMg': 500000, 'stageId': 3},
          actorName: 'Anil',
          createdAt: '2026-12-30T09:00:01Z',
        ),
      ],
    );
    await _pump(tester, jobs: [scrapped, _atMaterial()]);
    await tester.tap(_key('owner_tab_1'));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(_key('owner_order_scrapped_42')).data, '1 scrapped');
    await tester.tap(_key('owner_order_42'));
    await tester.pumpAndSettle();
    expect(_key('owner_order_scrap_42'), findsOneWidget);
    expect(find.textContaining('1 pcs · 0.5'), findsOneWidget);
    expect(find.textContaining('1 scrap · 0.5'), findsOneWidget);
    // What happened says it, and so does the step's own list.
    expect(_key('job_journal_log_71'), findsOneWidget);
    expect(find.textContaining('1 scrapped by Anil'), findsOneWidget);
    expect(_key('job_journal_log_72'), findsOneWidget);
    await tester.ensureVisible(_key('job_rail_node_k5'));
    await tester.pumpAndSettle();
    await tester.tap(_key('job_rail_node_k5'));
    await tester.pumpAndSettle();
    expect(_key('node_report_count_scrap'), findsOneWidget);
    expect(_key('node_report_entry_71'), findsOneWidget);
    expect(_key('node_report_entry_72'), findsOneWidget);
  });

  testWidgets('manager: no time up; the conveyor down the left, the Update panel beside the node now; Done is one report, no second move', (tester) async {
    final repo = await _pump(tester, manager: true);
    expect(_key('manager_phone_shell'), findsOneWidget);
    expect(_key('owner_chip_timeUp'), findsNothing);
    await tester.tap(_key('owner_order_42'));
    await tester.pumpAndSettle();
    expect(_key('manager_order_screen_SO-1042'), findsOneWidget);
    expect(_key('job_rail_42'), findsOneWidget);
    expect(_key('job_rail_node_k6'), findsOneWidget);
    final turning = tester.widget<ConveyorStation>(_key('job_rail_station_k6'));
    expect(turning.look, PipelineDotLook.now);
    // The pieces went the way of Traub; none is done on Turning yet.
    expect(turning.done, 0);
    expect(turning.total, 10);
    expect(tester.widget<ConveyorStation>(_key('job_rail_station_k1')).look, PipelineDotLook.done);
    expect(_key('manager_report_42_k8'), findsOneWidget);
    // Figma "Pieces at many steps": the step's name on top, its machine under.
    expect(find.text('On Traub'), findsOneWidget);

    // Kept as lots: no Working / Done, the pieces done now are said.
    expect(_key('node_report_state_done'), findsNothing);
    await tester.ensureVisible(_key('node_report_pieces'));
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
    // The server moves the pieces on with the report itself; the phone
    // must not send a second move (it would move them twice).
    expect(repo.lotActions.whereType<FinishPieces>(), isEmpty);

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
