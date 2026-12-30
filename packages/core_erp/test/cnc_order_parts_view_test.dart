import 'package:core_erp/core/widgets/app_toast.dart';
import 'package:core_erp/features/work_orders/presentation/screens/work_orders_screen.dart';
import 'dart:convert';
import 'dart:typed_data';

import 'package:core_erp/core/services/config_service.dart';
import 'package:core_erp/core/workspace/workspace_profile.dart';
import 'package:core_erp/core/navigation/app_navigation.dart';
import 'package:core_erp/features/clients/data/repositories/api_client_repository.dart';
import 'package:core_erp/features/clients/presentation/providers/clients_provider.dart';
import 'package:core_erp/features/items/data/repositories/api_item_repository.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:core_erp/features/orders/data/repositories/api_order_repository.dart';
import 'package:core_erp/features/orders/domain/order_inputs.dart';
import 'package:core_erp/features/orders/presentation/providers/orders_provider.dart';
import 'package:core_erp/features/orders/presentation/screens/orders_screen.dart';
import 'package:core_erp/features/units/data/repositories/api_unit_repository.dart';
import 'package:core_erp/features/units/presentation/providers/units_provider.dart';
import 'package:core_erp/features/work_orders/data/work_order_repository.dart';
import 'package:core_erp/features/work_orders/domain/work_order_models.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/cnc_order_part_panel.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/cnc_order_parts_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

const String _triangle = '''
solid t
facet normal 0 0 1
outer loop
vertex 0 0 0
vertex 40 0 0
vertex 0 30 0
endloop
endfacet
endsolid t
''';

const String _program = '''
%
O2002 (LID)
G21 G90
T2 M06
S6000 M03
G01 X80. Y20. F900
M30
%
''';

class _Repo implements WorkOrderRepository {
  _Repo(this.orders);

  final List<WorkOrderRecord> orders;
  final List<(int, String?)> programs = <(int, String?)>[];

  @override
  Future<List<WorkOrderRecord>> listWorkOrders({
    String status = '',
    int? machineId,
    String search = '',
  }) async => List.of(orders);

  @override
  Future<WorkOrderRecord> updateDetails(
    int id, {
    String? programFileKey,
    String? programFileName,
    String? cadFileKey,
    String? cadFileName,
    String? poNumber,
    String? poDate,
  }) async {
    programs.add((id, programFileName));
    final at = orders.indexWhere((o) => o.id == id);
    return orders[at] = orders[at].copyWith(
      programFileKey: programFileKey,
      programFileName: programFileName,
      cadFileKey: cadFileKey,
      cadFileName: cadFileName,
    );
  }

  final List<(int, String)> savedItems = <(int, String)>[];

  @override
  Future<SavedItem> saveAsItem(int id, {required String name}) async {
    savedItems.add((id, name));
    return SavedItem(
      itemId: orders.firstWhere((o) => o.id == id).itemId,
      itemName: name,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Which screen is open, as the app's own navigation keeps it.
class _Screens extends ChangeNotifier implements AppNavigation {
  String at = 'work_orders';

  @override
  void select(String key, {bool skipTransition = false}) {
    at = key;
    notifyListeners();
  }
}

class _Navigation implements AppNavigation {
  final List<String> opened = <String>[];

  @override
  void select(String key, {bool skipTransition = false}) => opened.add(key);
}

WorkOrderRecord _part(
  int id, {
  required int line,
  String cad = '',
  String program = '',
  WorkOrderStatus status = WorkOrderStatus.queued,
  List<HeldPieces> machines = const <HeldPieces>[
    HeldPieces(
      machineId: 2,
      machineName: 'VMC 2',
      quantity: 120,
      completedQty: 40,
    ),
  ],
}) => WorkOrderRecord(
  id: id,
  woNo: 'WO-2026-00$id',
  orderItemId: line,
  orderNo: 'ORD-2026-0042',
  itemId: 90 + id,
  itemName: cad.isEmpty ? 'part $id' : cad.split('.').first,
  cadFileKey: cad.isEmpty ? '' : 'cad/$cad',
  cadFileName: cad,
  machineId: 2,
  machineName: 'VMC 2',
  machines: machines,
  status: status,
  targetQty: 200,
  completedQty: 40,
  programFileKey: program.isEmpty ? '' : 'prog/$program',
  programFileName: program,
);

void main() {
  final stored = <String, Uint8List>{
    'cad/housing.stl': Uint8List.fromList(utf8.encode(_triangle)),
    'cad/lid.stl': Uint8List.fromList(utf8.encode(_triangle)),
    'prog/housing.nc': Uint8List.fromList(utf8.encode(_program)),
  };

  Future<(_Repo, WorkOrdersProvider)> pump(
    WidgetTester tester,
    List<WorkOrderRecord> parts, {
    List<String>? uploaded,
  }) async {
    tester.view.physicalSize = const Size(1500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _Repo(parts);
    final provider = WorkOrdersProvider(repository: repo);
    await provider.loadWorkOrders();
    await tester.pumpWidget(
      ChangeNotifierProvider<WorkOrdersProvider>.value(
        value: provider,
        child: MaterialApp(
          home: Scaffold(
            body: CncOrderPartsView(
              orderItemIds: const {71, 72, 73},
              fetchFile: (key) async => stored[key],
              uploadFile:
                  ({
                    required Uint8List bytes,
                    required String fileName,
                    required String contentType,
                  }) async {
                    uploaded?.add(fileName);
                    return 'prog/$fileName';
                  },
              pickFiles: (label, extensions, {bool many = false}) async => [
                label == '3D file'
                    ? PickedOrderFile(
                        name: 'spacer.stl',
                        bytes: Uint8List.fromList(utf8.encode(_triangle)),
                      )
                    : PickedOrderFile(
                        name: 'lid.nc',
                        bytes: Uint8List.fromList(utf8.encode(_program)),
                      ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (repo, provider);
  }

  testWidgets('an order shows each part\'s 3D file and program, and swaps', (
    tester,
  ) async {
    await pump(tester, [
      _part(1, line: 71, cad: 'housing.stl', program: 'housing.nc'),
      _part(2, line: 72, cad: 'lid.stl'),
      // Another order's job: never shown here.
      _part(3, line: 99, cad: 'other.stl'),
    ]);

    expect(find.byKey(const ValueKey('order_parts_view')), findsOneWidget);
    // The first part made is shown big, the other beside it.
    expect(
      find.byKey(const ValueKey('order_part_main_cad/housing.stl')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('order_part_thumb_2')), findsOneWidget);
    expect(find.byKey(const ValueKey('order_part_thumb_3')), findsNothing);
    expect(find.text('40 of 200 made'), findsOneWidget);
    // Who is making it, and what nobody has been given.
    expect(find.text('VMC 2'), findsOneWidget);
    expect(find.text('40 of 120 made'), findsOneWidget);
    expect(find.text('80 pcs not handed out yet.'), findsOneWidget);

    // Its program, read as written, with the code behind a toggle.
    expect(find.byKey(const ValueKey('order_part_program')), findsOneWidget);
    expect(find.text('O2002 LID'), findsOneWidget);
    expect(find.byKey(const ValueKey('order_part_listing')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('order_part_show_code')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('order_part_listing')), findsOneWidget);

    // The other part comes up big; it has no program yet.
    await tester.tap(find.byKey(const ValueKey('order_part_thumb_2')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('order_part_main_cad/lid.stl')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('order_part_program')), findsNothing);
    expect(
      find.byKey(const ValueKey('order_part_attach_program')),
      findsOneWidget,
    );
  });

  testWidgets('a program is attached to the part shown, and only to it', (
    tester,
  ) async {
    final uploaded = <String>[];
    final (repo, provider) = await pump(tester, [
      _part(1, line: 71, cad: 'housing.stl', program: 'housing.nc'),
      _part(2, line: 72, cad: 'lid.stl'),
    ], uploaded: uploaded);
    await tester.tap(find.byKey(const ValueKey('order_part_thumb_2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('order_part_attach_program')));
    await tester.pumpAndSettle();

    expect(uploaded, ['lid.nc']);
    expect(repo.programs, [(2, 'lid.nc')]);
    final lid = provider.workOrders.firstWhere((w) => w.id == 2);
    expect(lid.programFileKey, 'prog/lid.nc');
    final housing = provider.workOrders.firstWhere((w) => w.id == 1);
    expect(housing.programFileName, 'housing.nc');
    expect(find.byKey(const ValueKey('order_part_program')), findsOneWidget);
  });

  // Owner, 2026-12-15: "if the 3D files come after or another way, another
  // time".
  testWidgets('a part that came without a 3D file is given one later', (
    tester,
  ) async {
    final uploaded = <String>[];
    final (_, provider) = await pump(tester, [
      _part(1, line: 71),
    ], uploaded: uploaded);
    expect(find.text('This part came without a 3D file.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('order_part_upload_cad')));
    await tester.pumpAndSettle();
    expect(uploaded, ['spacer.stl']);
    expect(provider.workOrders.single.cadFileName, 'spacer.stl');
    expect(find.text('This part came without a 3D file.'), findsNothing);
    expect(
      find.byKey(const ValueKey('order_part_main_prog/spacer.stl')),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a dispatched part keeps its program: the button says why', (
    tester,
  ) async {
    await pump(tester, [
      _part(
        1,
        line: 71,
        cad: 'housing.stl',
        program: 'housing.nc',
        status: WorkOrderStatus.dispatched,
      ),
    ]);
    final button = tester.widget<ButtonStyleButton>(
      find.byKey(const ValueKey('order_part_replace_program')),
    );
    expect(button.onPressed, isNull);
    expect(
      find.byTooltip('A dispatched job keeps its program.'),
      findsOneWidget,
    );
  });

  testWidgets('a part is saved as an item only when asked, under the name '
      'given', (tester) async {
    final (repo, _) = await pump(tester, [
      _part(1, line: 71, cad: 'housing.stl', program: 'housing.nc'),
      _part(2, line: 72, cad: 'lid.stl'),
    ]);
    final save = find.byKey(const ValueKey('order_part_save_as_item'));
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(repo.savedItems, isEmpty);
    expect(
      find.text(
        'Puts this part in Masters → Items, with its 3D file and its CNC '
        'program. The order stays as it is.',
      ),
      findsOneWidget,
    );
    // Named as the order names it, until something else is typed.
    final name = find.byKey(const ValueKey('save_as_item_name'));
    expect(tester.widget<TextField>(name).controller!.text, 'housing');
    await tester.enterText(name, 'Gear housing');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('save_as_item_confirm')));
    await tester.pumpAndSettle();
    expect(repo.savedItems, [(1, 'Gear housing')]);
    expect(find.text('Saved in Items as Gear housing'), findsOneWidget);

    // The other part was not saved with it.
    await tester.tap(find.byKey(const ValueKey('order_part_thumb_2')));
    await tester.pumpAndSettle();
    expect(save, findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('a file that cannot be read says so and can be tried again', (
    tester,
  ) async {
    await pump(tester, [_part(1, line: 71, cad: 'missing.stl')]);
    expect(find.byKey(const ValueKey('order_part_retry_cad')), findsOneWidget);
  });

  testWidgets('opening an order taken in from files lands on its parts', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final orders = OrdersProvider(
      repository: ApiOrderRepository(useMockResponses: true),
    );
    final made = await orders.createOrder(
      const CreateOrderInput(
        orderNo: 'ORD-CNC-7',
        clientId: 1,
        clientName: 'The client',
        poNumber: 'PO-7',
        clientCode: 'TC',
        itemId: 91,
        itemName: 'housing',
        variationLeafNodeId: 0,
        variationPathLabel: '',
        variationPathNodeIds: <int>[],
        quantity: 200,
      ),
    );
    expect(made, isNotNull);
    final jobs = WorkOrdersProvider(
      repository: _Repo([
        _part(1, line: made!.id, cad: 'housing.stl', program: 'housing.nc'),
      ]),
    );
    await jobs.loadWorkOrders();
    final navigation = _Navigation();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => ClientsProvider(
              repository: ApiClientRepository(useMockResponses: true),
            ),
          ),
          ChangeNotifierProvider(
            create: (_) => ItemsProvider(
              repository: ApiItemRepository(useMockResponses: true),
            ),
          ),
          ChangeNotifierProvider(
            create: (_) => UnitsProvider(
              repository: ApiUnitRepository(useMockResponses: true),
            ),
          ),
          ChangeNotifierProvider.value(value: orders),
          ChangeNotifierProvider.value(value: jobs),
          Provider<AppNavigation>.value(value: navigation),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                key: const ValueKey<String>('open'),
                onPressed: () =>
                    OrdersScreen.openOrderDetailsByNo(context, 'ORD-CNC-7'),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey<String>('open')));
    for (var i = 0; i < 8; i += 1) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Parts'), findsOneWidget);
    expect(find.text('Files'), findsOneWidget);
    expect(find.byKey(const ValueKey('order_parts_view')), findsOneWidget);

    // The order's other tabs are still a click away.
    await tester.tap(find.text('Details'));
    for (var i = 0; i < 4; i += 1) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const ValueKey('order_parts_view')), findsNothing);

    // Its line says which machine has it and what is left, and goes to
    // Production on this order; the window closes behind it.
    expect(find.text('Assign pipeline'), findsNothing);
    await tester.tap(find.text('VMC 2 · 80 pcs left'));
    for (var i = 0; i < 8; i += 1) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(navigation.opened, ['work_orders']);
    expect(jobs.takeOrderToOpen(), 'ORD-2026-0042');
    expect(find.text('Order Details'), findsNothing);
  });

  // Owner, 2026-12-14: "give that order button so I can go back to the order …
  // to and fro".
  testWidgets('from a part in Production to its order, and back', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final orders = OrdersProvider(
      repository: ApiOrderRepository(useMockResponses: true),
    );
    final made = await orders.createOrder(
      const CreateOrderInput(
        orderNo: 'ORD-CNC-8',
        clientId: 1,
        clientName: 'The client',
        poNumber: 'PO-8',
        clientCode: 'TC',
        itemId: 91,
        itemName: 'housing',
        variationLeafNodeId: 0,
        variationPathLabel: '',
        variationPathNodeIds: <int>[],
        quantity: 200,
      ),
    );
    final jobs = WorkOrdersProvider(
      repository: _Repo([_part(1, line: made!.id), _part(2, line: 999999)]),
    );
    await jobs.loadWorkOrders();
    final navigation = _Screens();
    addTearDown(navigation.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => ClientsProvider(
              repository: ApiClientRepository(useMockResponses: true),
            ),
          ),
          ChangeNotifierProvider(
            create: (_) => ItemsProvider(
              repository: ApiItemRepository(useMockResponses: true),
            ),
          ),
          ChangeNotifierProvider(
            create: (_) => UnitsProvider(
              repository: ApiUnitRepository(useMockResponses: true),
            ),
          ),
          ChangeNotifierProvider.value(value: orders),
          ChangeNotifierProvider.value(value: jobs),
          Provider<AppNavigation>.value(
            value: AppNavigationWrapper(navigation),
          ),
        ],
        child: MaterialApp(
          navigatorKey: appNavigatorKey,
          home: ListenableBuilder(
            listenable: navigation,
            builder: (_, _) => navigation.at == 'orders'
                ? const Scaffold(body: OrdersScreen())
                : const WorkOrdersScreen(),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 10; i += 1) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> tapOn(String key) async {
      final at = find.byKey(ValueKey<String>(key));
      await tester.ensureVisible(at);
      await tester.tap(at);
      await settle();
    }

    await settle();
    await tester.tap(find.text('All jobs'));
    await settle();
    await tapOn('job_order_1');
    expect(navigation.at, 'orders');
    expect(find.text('Order Details'), findsOneWidget);
    // The job still goes by the number it was made under; its order is found
    // by its line.
    expect(find.byKey(const ValueKey('order_parts_view')), findsOneWidget);

    await tapOn('order_part_hand_out');
    expect(navigation.at, 'work_orders');
    expect(find.text('Order Details'), findsNothing);
    expect(
      find.byKey(const ValueKey('production_only_order')),
      findsOneWidget,
    );

    // From the floor too. An order that is gone is said to be.
    await tapOn('floor_waiting_order_1');
    expect(find.text('Order Details'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await settle();
    navigation.select('work_orders');
    await settle();
    await tester.tap(find.text('All jobs'));
    await settle();
    await tapOn('job_order_2');
    expect(find.text('That order is not there any more.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await settle();
  });

  testWidgets('an app with no jobs finds no parts', (tester) async {
    late List<WorkOrderRecord> found;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            found = CncOrderPartsView.partsOf(context, const {71});
            return const SizedBox();
          },
        ),
      ),
    );
    expect(found, isEmpty);
  });

  testWidgets('with the journal on, every part of the order gets its own '
      'pipeline row, and a row picks the part shown below', (tester) async {
    ConfigService.instance.applyWorkspace(WorkspaceProfile.cnc);
    addTearDown(() => ConfigService.instance.applyWorkspace(null));
    await pump(tester, [
      _part(1, line: 71, cad: 'housing.stl', program: 'housing.nc'),
      _part(2, line: 72, cad: 'lid.stl'),
      _part(3, line: 99, cad: 'other.stl'),
    ]);
    expect(tester.takeException(), isNull);
    expect(find.text('PIPELINES · housing'), findsOneWidget);
    expect(find.byKey(const ValueKey('order_part_line_1')), findsOneWidget);
    expect(find.byKey(const ValueKey('order_part_line_2')), findsOneWidget);
    expect(find.byKey(const ValueKey('order_part_line_3')), findsNothing);
    expect(
      find.byKey(const ValueKey('order_part_main_cad/housing.stl')),
      findsOneWidget,
    );

    // On the part's name, beside its line.
    await tester.tapAt(
      tester.getRect(find.byKey(const ValueKey('order_part_line_2'))).topLeft +
          const Offset(30, 24),
    );
    await tester.pumpAndSettle();
    expect(find.text('PIPELINES · lid'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('order_part_main_cad/lid.stl')),
      findsOneWidget,
    );
  });

  testWidgets('scrap at any step shows on the part\'s row and in its facts: '
      'pieces and kg', (tester) async {
    ConfigService.instance.applyWorkspace(WorkspaceProfile.cnc);
    addTearDown(() => ConfigService.instance.applyWorkspace(null));
    await pump(tester, [
      _part(1, line: 71, cad: 'housing.stl').copyWith(
        scrapQty: 3,
        scrap: const [
          ScrapEntry(id: 1, weightMg: 1400000, stageId: 3, stageName: 'Turning'),
        ],
      ),
    ]);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('WO-2026-001 · 3 scrapped'), findsOneWidget);
    expect(find.text('3 pcs · 1.4 kg'), findsOneWidget);
  });
}
