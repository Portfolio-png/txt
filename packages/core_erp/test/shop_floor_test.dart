import 'package:core_erp/core/widgets/app_toast.dart';
import 'package:core_erp/features/work_orders/data/work_order_repository.dart';
import 'package:core_erp/features/work_orders/domain/work_order_models.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/features/work_orders/presentation/screens/work_orders_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

/// Jobs kept in memory, with the rules the model shares with the server.
class _Repo implements WorkOrderRepository {
  _Repo(this.jobs);

  final List<WorkOrderRecord> jobs;
  final List<(int, int, int)> handed = <(int, int, int)>[];

  /// The stage each hand-out named, on a job kept as lots.
  final List<String?> nodeKeys = <String?>[];
  final List<(int, int?, String, int?)> progressAt = <(int, int?, String, int?)>[];

  /// What the server answers for a job kept as lots.
  WorkOrderRecord Function(int id)? lotsAnswer;

  WorkOrderRecord _put(int id, WorkOrderRecord Function(WorkOrderRecord) next) {
    final at = jobs.indexWhere((j) => j.id == id);
    return jobs[at] = next(jobs[at]);
  }

  @override
  Future<List<WorkOrderRecord>> listWorkOrders({
    String status = '',
    int? machineId,
    String search = '',
  }) async => List.of(jobs);

  @override
  Future<WorkOrderRecord> setMachinePieces(
    int id, {
    required int machineId,
    required String machineName,
    required int quantity,
    String? nodeKey,
  }) async {
    handed.add((id, machineId, quantity));
    nodeKeys.add(nodeKey);
    if (nodeKey != null) return lotsAnswer!(id);
    return _put(
      id,
      (j) => j.withMachinePieces(
        machineId,
        machineName: machineName,
        quantity: quantity,
      ),
    );
  }

  @override
  Future<WorkOrderRecord> recordProgress(
    int id, {
    int? machineId,
    int? completedDelta,
    int? scrapDelta,
    int? completedQty,
    int? scrapQty,
    WorkOrderStatus? status,
    String note = '',
    String? nodeKey,
  }) async => nodeKey != null
      ? (() {
          progressAt.add((id, machineId, nodeKey, completedDelta));
          return lotsAnswer!(id);
        })()
      : _put(
    id,
    (j) => j.withProgress(
      machineId: machineId,
      completedDelta: completedDelta,
      scrapDelta: scrapDelta,
      completedQty: completedQty,
      scrapQty: scrapQty,
      status: status,
    ),
  );

  final List<(int, int?)> sent = <(int, int?)>[];

  @override
  Future<WorkOrderDispatchResult> dispatchWorkOrder(
    int id, {
    int? quantity,
    String notes = '',
  }) async {
    sent.add((id, quantity));
    return WorkOrderDispatchResult(
      workOrder: _put(
        id,
        (j) => j.copyWith(status: WorkOrderStatus.dispatched),
      ),
      challanId: 5,
      challanNo: 'DC-5',
      alreadyDispatched: false,
    );
  }

  int _scrapId = 0;

  @override
  Future<WorkOrderRecord> addScrap(int id, ScrapEntry entry) async => _put(
    id,
    (j) => j.copyWith(
      scrap: [
        ...j.scrap,
        ScrapEntry.fromJson({...entry.toJson(), 'id': _scrapId += 1}),
      ],
    ),
  );

  @override
  Future<WorkOrderRecord> takeBackScrap(int id, int scrapId) async => _put(
    id,
    (j) => j.copyWith(
      scrap: [
        for (final one in j.scrap)
          if (one.id != scrapId) one,
      ],
    ),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

WorkOrderRecord _job(
  int id,
  String name, {
  String order = 'ORD-2026-0042',
  int pieces = 200,
}) => WorkOrderRecord(
  id: id,
  woNo: 'WO-2026-000$id',
  orderItemId: 70 + id,
  orderNo: order,
  itemId: 90 + id,
  itemName: name,
  clientName: 'Mehta',
  targetQty: pieces,
);

const List<OrderMachine> _machines = <OrderMachine>[
  OrderMachine(id: 1, name: 'VMC 1'),
  OrderMachine(id: 2, name: 'VMC 2'),
  OrderMachine(
    id: 3,
    name: 'Lathe',
    statusLabel: 'Under maintenance',
    takesWork: false,
  ),
];

Finder _key(String key) => find.byKey(ValueKey<String>(key));

void main() {
  Future<(_Repo, WorkOrdersProvider)> pump(
    WidgetTester tester,
    List<WorkOrderRecord> jobs, {
    List<OrderMachine> machines = _machines,
    Size size = const Size(1500, 900),
    String? openOn,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _Repo(jobs);
    final provider = WorkOrdersProvider(repository: repo);
    if (openOn != null) provider.openOnOrder(openOn);
    await tester.pumpWidget(
      ChangeNotifierProvider<WorkOrdersProvider>.value(
        value: provider,
        child: MaterialApp(
          navigatorKey: appNavigatorKey,
          home: WorkOrdersScreen(machines: machines),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (repo, provider);
  }

  /// Lets a toast finish, so its timer does not outlive the test.
  Future<void> rest(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  }

  Future<void> drag(WidgetTester tester, String part, String machine) async {
    final from = tester.getCenter(_key(part));
    final gesture = await tester.startGesture(from);
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.moveTo(from + const Offset(40, 0));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(_key(machine)));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testWidgets('a part dropped on a machine asks how many, and the rest stays '
      'to hand out', (tester) async {
    final (repo, provider) = await pump(tester, [_job(1, 'housing')]);
    expect(find.text('ORD-2026-0042 · Mehta'), findsOneWidget);

    await drag(tester, 'floor_part_1', 'floor_machine_2');
    expect(find.text('Hand out housing'), findsOneWidget);
    // Dropped on a machine: which one is not asked again.
    expect(_key('hand_out_machine_1'), findsNothing);
    await tester.enterText(_key('hand_out_pieces'), '120');
    await tester.pump();
    await tester.tap(find.text('Give 120 to VMC 2'));
    await tester.pumpAndSettle();

    expect(repo.handed, [(1, 2, 120)]);
    expect(find.text('80 of 200 pcs left'), findsOneWidget);
    expect(_key('floor_load_1_2'), findsOneWidget);
    expect(find.text('0 of 120 pcs made'), findsOneWidget);

    // The rest, by the button this time, to the other machine.
    await rest(tester);
    await tester.tap(_key('floor_hand_out_1'));
    await tester.pumpAndSettle();
    await tester.tap(_key('hand_out_machine_1'));
    await tester.pump();
    await tester.tap(find.text('Give 80 to VMC 1'));
    await tester.pumpAndSettle();
    expect(repo.handed.last, (1, 1, 80));
    expect(provider.workOrders.single.leftToHandOut, 0);
    expect(_key('floor_part_1'), findsNothing);
    expect(
      find.text('Every piece ordered is with a machine or made.'),
      findsOneWidget,
    );
    await rest(tester);
  });

  testWidgets('the top bar search narrows the floor and the list, and opening '
      'on an order starts with it empty', (tester) async {
    final (_, provider) = await pump(tester, [
      _job(1, 'housing'),
      _job(2, 'spool', order: 'ORD-2026-0043'),
    ]);
    expect(_key('floor_part_1'), findsOneWidget);
    expect(_key('floor_part_2'), findsOneWidget);

    provider.setSearchQuery('HOUS');
    await tester.pumpAndSettle();
    expect(_key('floor_part_1'), findsOneWidget);
    expect(_key('floor_part_2'), findsNothing);

    await tester.tap(find.text('All jobs'));
    await tester.pumpAndSettle();
    expect(find.text('housing'), findsOneWidget);
    expect(find.text('spool'), findsNothing);

    provider.openOnOrder('ORD-2026-0043');
    expect(provider.searchQuery, isEmpty);
  });

  testWidgets('more pieces go to a machine on top of what it holds', (
    tester,
  ) async {
    final (repo, _) = await pump(tester, [
      _job(
        1,
        'housing',
      ).withMachinePieces(2, machineName: 'VMC 2', quantity: 50),
    ]);
    await drag(tester, 'floor_part_1', 'floor_machine_2');
    await tester.enterText(_key('hand_out_pieces'), '30');
    await tester.pump();
    await tester.tap(_key('hand_out_save'));
    await tester.pumpAndSettle();
    expect(repo.handed, [(1, 2, 80)]);
    await rest(tester);
  });

  testWidgets('a number that cannot be handed out is not', (tester) async {
    final (repo, _) = await pump(tester, [_job(1, 'housing')]);
    await drag(tester, 'floor_part_1', 'floor_machine_1');
    FilledButton save() => tester.widget<FilledButton>(_key('hand_out_save'));
    expect(save().onPressed, isNotNull);

    await tester.enterText(_key('hand_out_pieces'), '201');
    await tester.pump();
    expect(find.text('Only 200 pcs are left to hand out.'), findsOneWidget);
    expect(save().onPressed, isNull);

    for (final typed in ['0', '1.5', 'many', '']) {
      await tester.enterText(_key('hand_out_pieces'), typed);
      await tester.pump();
      expect(save().onPressed, isNull, reason: 'typed "$typed"');
    }
    // The house shorthand for a big count still works.
    await tester.enterText(_key('hand_out_pieces'), '0.1k');
    await tester.pump();
    expect(find.text('Give 100 to VMC 1'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(repo.handed, isEmpty);
  });

  testWidgets('a machine under maintenance is shown and takes no parts', (
    tester,
  ) async {
    final (repo, _) = await pump(tester, [_job(1, 'housing')]);
    expect(
      find.text('Under maintenance: it cannot be given parts.'),
      findsOneWidget,
    );
    await drag(tester, 'floor_part_1', 'floor_machine_3');
    expect(find.text('Hand out housing'), findsNothing);

    await tester.tap(_key('floor_hand_out_1'));
    await tester.pumpAndSettle();
    await tester.tap(_key('hand_out_machine_3'));
    await tester.pump();
    expect(
      tester.widget<FilledButton>(_key('hand_out_save')).onPressed,
      isNull,
    );
    expect(repo.handed, isEmpty);
  });

  testWidgets('a machine is started, makes pieces, and gives back what it has '
      'not made', (tester) async {
    final (repo, provider) = await pump(tester, [
      _job(
        1,
        'housing',
      ).withMachinePieces(1, machineName: 'VMC 1', quantity: 120),
    ]);
    await tester.tap(_key('floor_run_1_1'));
    await tester.pumpAndSettle();
    expect(find.text('Running'), findsOneWidget);
    expect(find.text('Pause'), findsOneWidget);

    await tester.tap(_key('floor_one_1_1'));
    await tester.pumpAndSettle();
    await tester.tap(_key('floor_log_1_1'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('log_good'), '39');
    await tester.enterText(_key('log_scrap'), '2');
    await tester.pump();
    await tester.tap(_key('log_save'));
    await tester.pumpAndSettle();
    expect(find.text('40 of 120 pcs made · 2 rejected'), findsOneWidget);

    await tester.tap(_key('floor_change_1_1'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('hand_out_pieces'), '39');
    await tester.pump();
    expect(
      find.text('VMC 1 has already made 40 pcs, so it cannot hold fewer.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Take back what is not made'));
    await tester.pump();
    await tester.tap(_key('hand_out_save'));
    await tester.pumpAndSettle();
    expect(repo.handed, [(1, 1, 40)]);
    expect(provider.workOrders.single.leftToHandOut, 160);
    expect(find.text('160 of 200 pcs left'), findsOneWidget);
    expect(find.text('40 of 40 pcs made · 2 rejected · Done'), findsOneWidget);
  });

  testWidgets('a job divided on the floor is handed out stage by stage, and '
      'what a machine makes there is counted at that stage', (tester) async {
    // Cutting holds 6,000: VMC 1 has 4,000 of them; 4,000 wait at the split.
    JobStage stage(int seq, String name, String node, {bool current = false}) =>
        JobStage(seq: seq, stageId: seq, code: '', name: name, nodeKey: node, isCurrent: current);
    WorkOrderRecord lotJob({int cutOnMachine = 4000, int made = 0}) => _job(
      7,
      'bracket',
      pieces: 10000,
    ).copyWith(
      stages: [
        stage(1, 'Cutting', 'cut', current: true),
        stage(2, 'Deburring', 'deburr'),
      ],
      machines: [
        HeldPieces(
          machineId: 1,
          machineName: 'VMC 1',
          quantity: cutOnMachine,
          completedQty: made,
          status: WorkOrderStatus.inProgress,
          nodeKey: 'cut',
        ),
      ],
      lots: JobLots(
        entered: 10000,
        places: [
          LotPlace(nodeKey: 'cut', pieces: 6000 - made, onMachines: cutOnMachine - made),
          LotPlace(nodeKey: 'batch', pieces: 4000 + made),
        ],
      ),
    );
    final (repo, provider) = await pump(tester, [lotJob()]);
    // One card for Cutting's 2,000 nobody holds; the split is no stage.
    expect(_key('floor_hand_out_7_cut'), findsOneWidget);
    expect(find.text('2,000 pcs waiting at Cutting'), findsOneWidget);
    expect(_key('floor_hand_out_7'), findsNothing);
    expect(_key('floor_hand_out_7_batch'), findsNothing);
    // VMC 1's load says the stage.
    expect(_key('floor_load_7_1_cut'), findsOneWidget);
    expect(find.text('At Cutting'), findsOneWidget);

    // Handed out at Cutting: the stage goes with it.
    repo.lotsAnswer = (_) => lotJob(cutOnMachine: 6000);
    await tester.tap(_key('floor_hand_out_7_cut'));
    await tester.pumpAndSettle();
    expect(find.text('Hand out bracket · Cutting'), findsOneWidget);
    await tester.tap(_key('hand_out_machine_1'));
    await tester.pump();
    await tester.tap(find.text('Give 2,000 to VMC 1'));
    await tester.pumpAndSettle();
    expect(repo.handed.last, (7, 1, 6000));
    expect(repo.nodeKeys.last, 'cut');
    expect(_key('floor_hand_out_7_cut'), findsNothing);
    await rest(tester);

    // A piece made on VMC 1 is counted at Cutting.
    repo.lotsAnswer = (_) => lotJob(cutOnMachine: 6000, made: 1);
    await tester.tap(_key('floor_one_7_1_cut'));
    await tester.pumpAndSettle();
    expect(repo.progressAt.single, (7, 1, 'cut', 1));
    expect(provider.workOrders.single.lots!.piecesAt('batch'), 4001);
  });

  testWidgets('opened from an order, Production shows that order alone until '
      'told otherwise', (tester) async {
    await pump(tester, [
      _job(1, 'housing'),
      _job(2, 'flange', order: 'ORD-2026-0043'),
    ], openOn: 'ORD-2026-0043');
    expect(find.text('flange'), findsOneWidget);
    expect(find.text('housing'), findsNothing);
    await tester.tap(find.byTooltip('Show every order'));
    await tester.pumpAndSettle();
    expect(find.text('housing'), findsOneWidget);
  });

  testWidgets('pieces on a machine no longer in use can still be taken back', (
    tester,
  ) async {
    final (repo, _) = await pump(tester, [
      _job(
        1,
        'housing',
      ).withMachinePieces(8, machineName: 'Old mill', quantity: 200),
    ]);
    expect(_key('floor_machine_8'), findsOneWidget);
    expect(find.text('Not in use'), findsOneWidget);
    await tester.tap(_key('floor_change_1_8'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Take all back'));
    await tester.pump();
    await tester.tap(_key('hand_out_save'));
    await tester.pumpAndSettle();
    expect(repo.handed, [(1, 8, 0)]);
    expect(_key('floor_machine_8'), findsNothing);
  });

  testWidgets('a shared part says which machine made the pieces', (
    tester,
  ) async {
    final (_, provider) = await pump(tester, [
      _job(1, 'housing')
          .withMachinePieces(1, machineName: 'VMC 1', quantity: 120)
          .withMachinePieces(2, machineName: 'VMC 2', quantity: 80),
    ]);
    await tester.tap(find.text('All jobs'));
    await tester.pumpAndSettle();
    // One more piece of a shared part would be a guess: the button says so.
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, '+1 made'),
          )
          .onPressed,
      isNull,
    );
    await tester.tap(_key('job_log_1'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('log_good'), '25');
    await tester.pump();
    expect(tester.widget<FilledButton>(_key('log_save')).onPressed, isNull);
    await tester.tap(_key('log_machine_2'));
    await tester.pump();
    await tester.tap(_key('log_save'));
    await tester.pumpAndSettle();
    expect(provider.workOrders.single.heldBy(2)!.completedQty, 25);
    expect(provider.workOrders.single.heldBy(1)!.completedQty, 0);
  });

  testWidgets('a job not finished is dispatched only after asking', (
    tester,
  ) async {
    final (repo, _) = await pump(tester, [
      _job(1, 'housing')
          .withMachinePieces(1, machineName: 'VMC 1', quantity: 120)
          .withProgress(machineId: 1, completedDelta: 40),
      _job(2, 'lid', pieces: 10)
          .withMachinePieces(2, machineName: 'VMC 2', quantity: 10)
          .withProgress(machineId: 2, completedDelta: 10),
    ]);
    await tester.tap(find.text('All jobs'));
    await tester.pumpAndSettle();
    await tester.tap(_key('job_dispatch_1'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Only 40 of 200 pcs are made'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(repo.sent, isEmpty);

    // Every piece made: nothing to ask.
    await tester.tap(_key('job_dispatch_2'));
    await tester.pumpAndSettle();
    expect(repo.sent, [(2, 10)]);
    await rest(tester);
  });

  testWidgets('the floor fits a narrow window', (tester) async {
    await pump(tester, [
      _job(
        1,
        'a part with quite a long name indeed, as files have',
        pieces: 567890,
      ).withMachinePieces(1, machineName: 'VMC 1', quantity: 100000),
    ], size: const Size(700, 800));
    expect(tester.takeException(), isNull);
    expect(_key('floor_to_hand_out'), findsOneWidget);
    expect(find.text('4,67,890 of 5,67,890 pcs left'), findsOneWidget);
  });

  // Owner, 2026-12-14: every machine and every order has its scrap, and until
  // the workers add it properly it is written down in Production.
  testWidgets('scrap is added from the machine that made it, and taken back', (
    tester,
  ) async {
    const stages = [
      JobStage(seq: 1, stageId: 11, name: 'Sawing', isDone: true),
      JobStage(seq: 2, stageId: 12, name: 'Milling', isCurrent: true),
      JobStage(seq: 3, stageId: 13, name: 'Polishing', isSkipped: true),
    ];
    final (_, provider) = await pump(tester, [
      _job(1, 'housing')
          .withMachinePieces(1, machineName: 'VMC 1', quantity: 120)
          .withMachinePieces(2, machineName: 'VMC 2', quantity: 80)
          .copyWith(stages: stages),
    ]);
    expect(find.textContaining('scrap ·'), findsNothing);
    await tester.tap(_key('floor_add_scrap_1_2'));
    await tester.pumpAndSettle();
    FilledButton save() => tester.widget<FilledButton>(_key('scrap_save'));
    // Where it came from is known; only the weight is asked.
    expect(find.text('Milling'), findsOneWidget);
    for (final typed in ['', '0', 'many', '-2']) {
      await tester.enterText(_key('scrap_weight'), typed);
      await tester.pump();
      expect(save().onPressed, isNull, reason: 'typed "$typed"');
    }
    final size = tester.getSize(find.byType(AlertDialog));
    for (final typed in ['6.4', '12.05']) {
      await tester.enterText(_key('scrap_weight'), typed);
      await tester.pump();
      await tester.tap(_key('scrap_save'));
      await tester.pumpAndSettle();
    }
    final made = provider.workOrders.single;
    expect(made.scrapMg, 18450000);
    expect(made.scrapMgOn(2), 18450000);
    expect(made.scrapMgOn(1), 0);
    expect(made.scrapMgAt(12), 18450000);
    expect(find.text('Recorded · 18.45 kg'), findsOneWidget);
    expect(tester.getSize(find.byType(AlertDialog)).height, size.height);

    await tester.tap(_key('scrap_take_back_2'));
    await tester.pumpAndSettle();
    expect(find.text('Recorded · 6.4 kg'), findsOneWidget);
    await tester.tap(_key('scrap_close'));
    await tester.pumpAndSettle();
    expect(find.text('Scrap 6.4 kg'), findsOneWidget);
    expect(find.text('0 of 80 pcs made · 6.4 kg scrap'), findsOneWidget);

    // On the job, at the stage that made it.
    await tester.tap(find.text('All jobs'));
    await tester.pumpAndSettle();
    expect(find.text('6.4 kg scrap'), findsOneWidget);
    expect(find.text('0 of 200 pcs made · 6.4 kg scrap'), findsOneWidget);
  });

  testWidgets('scrap is added to any part from the top of Production, also '
      'one that has gone out', (tester) async {
    final (_, provider) = await pump(tester, [
      _job(1, 'housing')
          .withMachinePieces(1, machineName: 'VMC 1', quantity: 200)
          .copyWith(status: WorkOrderStatus.dispatched),
    ]);
    await tester.tap(_key('production_add_scrap'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('scrap_weight'), '1,250');
    await tester.pump();
    expect(
      tester.widget<FilledButton>(_key('scrap_save')).onPressed,
      isNull,
      reason: 'no part is chosen',
    );
    await tester.tap(_key('scrap_part'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('housing').last);
    await tester.pumpAndSettle();
    expect(find.text('VMC 1'), findsWidgets);
    await tester.tap(_key('scrap_save'));
    await tester.pumpAndSettle();
    expect(provider.workOrders.single.scrapMgOn(1), 1250000000);
    await tester.tap(_key('scrap_close'));
    await tester.pumpAndSettle();
    // The part has left the floor; the machine still made that scrap.
    expect(find.text('Scrap 1250 kg'), findsOneWidget);
  });
}
