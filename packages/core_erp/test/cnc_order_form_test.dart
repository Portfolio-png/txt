import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/core/media/cnc_program.dart';
import 'package:core_erp/features/clients/data/repositories/api_client_repository.dart';
import 'package:core_erp/features/clients/presentation/providers/clients_provider.dart';
import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/work_orders/data/work_order_repository.dart';
import 'package:core_erp/features/work_orders/domain/work_order_models.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/features/items/data/repositories/api_item_repository.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:core_erp/features/orders/data/repositories/api_order_repository.dart';
import 'package:core_erp/features/orders/presentation/providers/orders_provider.dart';
import 'package:core_erp/features/orders/presentation/screens/orders_screen.dart';
import 'package:core_erp/features/units/data/repositories/api_unit_repository.dart';
import 'package:core_erp/features/units/presentation/providers/units_provider.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/cnc_order_part_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

const String _program = '''
%
O1001 (BRACKET LEFT)
G21 G90 G17
T1 M06 (10MM ENDMILL)
S8000 M03
G00 X0 Y0 Z25.
G01 Z-2.5 F300
X120. Y0 F1200
X120. Y-45.5
/ M08
T4 M06
S2500 M03
G01 Z-12. F150 ; drill
G91 X500. (a step, not a place)
G90
G00 Z25.
T1 M06
M30
%
''';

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

class _Repo implements WorkOrderRepository {
  final List<WorkOrderRecord> orders = <WorkOrderRecord>[];
  final List<WorkOrderIntake> taken = <WorkOrderIntake>[];
  final List<(int, int?)> moved = <(int, int?)>[];
  final List<(int, String?)> programs = <(int, String?)>[];
  String? refuse;

  @override
  Future<List<WorkOrderRecord>> listWorkOrders({
    String status = '',
    int? machineId,
    String search = '',
  }) async => List.of(orders);

  @override
  Future<WorkOrderRecord> intakeOrder(WorkOrderIntake intake) async {
    if (refuse != null) throw StateError(refuse!);
    taken.add(intake);
    final id = orders.length + 1;
    final made = WorkOrderRecord(
      id: id,
      woNo: 'WO-2026-000$id',
      orderItemId: 70 + id,
      orderNo: 'ORD-2026-000$id',
      itemId: 90 + id,
      itemName: intake.parts.isEmpty
          ? intake.partName
          : intake.parts.first.partName,
      cadFileKey: intake.cadFileKey,
      cadFileName: intake.cadFileName,
      clientId: intake.clientId,
      clientName: 'The client',
      targetQty: intake.quantity,
      programFileKey: intake.programFileKey,
      programFileName: intake.programFileName,
      poNumber: intake.poNumber,
      poDate: intake.poDate,
    );
    orders.insert(0, made);
    return made;
  }

  @override
  Future<WorkOrderRecord> assignMachine(
    int id, {
    int? machineId,
    String machineName = '',
  }) async {
    moved.add((id, machineId));
    final at = orders.indexWhere((o) => o.id == id);
    return orders[at] = orders[at].copyWith(
      machineId: machineId,
      machineName: machineName,
    );
  }

  @override
  Future<WorkOrderRecord> updateDetails(
    int id, {
    String? programFileKey,
    String? programFileName,
    String? poNumber,
    String? poDate,
  }) async {
    programs.add((id, programFileName));
    final at = orders.indexWhere((o) => o.id == id);
    return orders[at] = orders[at].copyWith(
      programFileKey: programFileKey,
      programFileName: programFileName,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('the CNC program, as a shop reads it', () {
    test('tools, speeds, travel, units and the end are read from it', () {
      final program = CncProgram.parseText(_program, fileName: 'bracket.nc');
      expect(program.isText, isTrue);
      expect(program.programName, 'O1001 BRACKET LEFT');
      expect(program.units, CncUnits.millimetres);
      expect(program.tools, [1, 4], reason: 'in the order first called, once');
      expect(program.maxSpindleRpm, 8000);
      expect(program.maxFeed, 1200);
      expect(program.endsProperly, isTrue);
      expect(program.blockCount, 17, reason: 'not the % lines');
      // The step made in incremental mode (G91 X500.) is not a place.
      expect(program.travel['X']!.low, 0);
      expect(program.travel['X']!.high, 120);
      expect(program.travel['Y']!.low, -45.5);
      expect(program.travel['Z']!.low, -12);
      expect(program.travel['Z']!.high, 25);
      expect(CncProgram.number(-45.5), '-45.5');
      expect(CncProgram.number(8000), '8000');
    });

    test('a program with no end, no units and no tools says so', () {
      final program = CncProgram.parseText(
        'G00 X1 Y1\nG01 X5 F100\n',
        fileName: 'x.tap',
      );
      expect(program.endsProperly, isFalse);
      expect(program.units, CncUnits.unstated);
      expect(program.tools, isEmpty);
      expect(program.maxSpindleRpm, isNull);
      expect(program.blockCount, 2);
    });

    test('a file that is not text is not read as a program', () {
      final bytes = Uint8List.fromList([0x50, 0x4b, 3, 4, 0, 0, 0, 8, 0, 0]);
      final program = CncProgram.parse(bytes, fileName: 'part.3mf');
      expect(program.isText, isFalse);
      expect(program.blockCount, 0);
    });
  });

  test('what is missing names the part when an order has several', () {
    final draft = CncOrderDraft();
    expect(draft.missing, ['the customer\'s 3D files or a CNC program']);
    final one = CncPartDraft(cadKey: 'k/housing.stl', cadName: 'housing.stl')
      ..pieces.text = '200';
    draft.parts.add(one);
    expect(draft.missing, isEmpty);
    draft.parts.add(CncPartDraft(cadKey: 'k/lid.stl', cadName: 'lid.stl'));
    expect(draft.missing, ['lid: the number of pieces']);
    one.pieces.text = '2.5';
    expect(draft.missing, [
      'housing: the number of pieces',
      'lid: the number of pieces',
    ]);
    draft.dispose();
  });

  group('New Order from the customer\'s files: the normal order form', () {
    setUp(() {
      // The form lists recently used PO files from a folder of its own.
      final temp = Directory.systemTemp.createTempSync('cnc_order_form_');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => temp.path,
          );
    });

    late _Repo repo;
    late Map<String, Uint8List> stored;

    PickedOrderFile stl(String name) => PickedOrderFile(
      name: name,
      bytes: Uint8List.fromList(utf8.encode(_triangle)),
    );

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1700, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      stored = <String, Uint8List>{};
      final clients = ClientsProvider(
        repository: ApiClientRepository(useMockResponses: true),
      );
      await clients.initialize();
      final workOrders = WorkOrdersProvider(repository: repo);
      addTearDown(workOrders.dispose);
      final setup = CncOrderSetup(
        pipelines: ProcessRouteService(baseUrl: '', useMockResponses: true),
        uploadFile:
            ({
              required Uint8List bytes,
              required String fileName,
              required String contentType,
            }) async {
              stored['key/$fileName'] = bytes;
              return 'key/$fileName';
            },
        pickFiles: (label, extensions, {bool many = false}) async =>
            label == 'CNC program'
            ? <PickedOrderFile>[
                PickedOrderFile(
                  name: 'bracket.nc',
                  bytes: Uint8List.fromList(utf8.encode(_program)),
                ),
              ]
            : <PickedOrderFile>[
                stl('housing.stl'),
                stl('lid.stl'),
                stl('cover.stl'),
              ],
      );
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: clients),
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
            ChangeNotifierProvider(
              create: (_) => OrdersProvider(
                repository: ApiOrderRepository(useMockResponses: true),
              ),
            ),
            ChangeNotifierProvider.value(value: workOrders),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  key: const ValueKey<String>('new_order'),
                  onPressed: () =>
                      OrdersScreen.openEditor(context, null, setup),
                  child: const Text('New Order'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey<String>('new_order')));
      for (var i = 0; i < 6; i += 1) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> tapAsync(WidgetTester tester, String key) async {
      final target = find.byKey(ValueKey<String>(key));
      await tester.ensureVisible(target);
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(target);
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      for (var i = 0; i < 3; i += 1) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> pickClient(WidgetTester tester) async {
      final name = tester
          .element(find.byType(CncOrderPartPanel))
          .read<ClientsProvider>()
          .clients
          .first
          .displayLabel;
      await tester.tap(
        find.byKey(const ValueKey<String>('orders-editor-client-field')),
      );
      for (var i = 0; i < 4; i += 1) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.runAsync(() async {
        await tester.tap(find.text(name).last);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      for (var i = 0; i < 4; i += 1) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> pieces(WidgetTester tester, String n) async {
      await tester.enterText(
        find.byKey(const ValueKey<String>('cnc_order_pieces')),
        n,
      );
      await tester.pump();
    }

    /// Titles, what is in the fields and what is on the buttons: nothing on
    /// the parts side is a sentence (owner, 2026-12-14: "this side looks so
    /// text heavy, show only titles and in-field text").
    void onlyTitles(WidgetTester tester) {
      final said = tester
          .widgetList<Text>(
            find.descendant(
              of: find.byType(CncOrderPartPanel),
              matching: find.byType(Text),
            ),
          )
          .map((t) => t.data ?? '')
          .where((t) => t.length > 28);
      expect(said, isEmpty);
    }

    testWidgets(
      'each 3D file is its own part, with its own program and pieces, shown '
      'one at a time, and no item is made',
      (tester) async {
        repo = _Repo();
        await open(tester);

        // The normal form: its order details, and the parts in place of lines.
        expect(find.text('Create New Order'), findsOneWidget);
        // …and the pipeline it goes through, the standard one chosen.
        expect(find.text('Standard · 7 stages'), findsOneWidget);
        onlyTitles(tester);
        // …less a stage this order does not need.
        await tapAsync(tester, 'order_pipeline_stage_Polishing');
        onlyTitles(tester);
        expect(find.text('Standard · 6 of 7 stages'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('orders-editor-po-number-field')),
          findsOneWidget,
        );

        // Three files, three parts: the first one's fields, the others a click
        // away.
        await tapAsync(tester, 'cnc_order_pick_cad');
        expect(find.text('Parts · 3'), findsOneWidget);
        expect(find.text('housing.stl'), findsOneWidget);
        for (final i in [0, 1, 2]) {
          expect(
            find.byKey(ValueKey<String>('cnc_order_part_tab_$i')),
            findsOneWidget,
          );
        }

        // Its 3D file is a field; View shows it over the whole window.
        final canvas = find.byKey(const ValueKey<String>('cad-3d-canvas'));
        expect(canvas, findsNothing);
        await tapAsync(tester, 'cnc_order_view_cad');
        await tester.pump(const Duration(milliseconds: 400));
        expect(canvas, findsOneWidget);
        await tapAsync(tester, 'cad-3d-exit-fullscreen');
        await tester.pump(const Duration(milliseconds: 400));
        expect(canvas, findsNothing);

        // Part 1: its program and pieces. Which machine cuts it is not asked
        // here: the pieces are handed out in Production.
        await tapAsync(tester, 'cnc_order_pick_program');
        expect(
          find.byKey(const ValueKey<String>('cnc_order_program')),
          findsOneWidget,
        );
        await pieces(tester, '200');
        expect(find.text('Machine'), findsNothing);
        onlyTitles(tester);

        // Part 2: its own file, and its own blank program and pieces.
        await tapAsync(tester, 'cnc_order_part_tab_1');
        expect(find.text('lid.stl'), findsOneWidget);
        expect(find.text('housing.stl'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('cnc_order_program')),
          findsNothing,
          reason: 'part 1\'s program is part 1\'s',
        );
        await pieces(tester, '500');

        await pickClient(tester);
        await tester.enterText(
          find.byKey(const ValueKey<String>('orders-editor-order-no-field')),
          'CNC-0042',
        );
        await tester.enterText(
          find.byKey(const ValueKey<String>('orders-editor-po-number-field')),
          'PO-7781',
        );
        await tester.pump();

        // Part 3 has no pieces yet: nothing is saved.
        await tapAsync(tester, 'orders-editor-create-order');
        expect(repo.taken, isEmpty);

        await tapAsync(tester, 'cnc_order_part_tab_2');
        expect(find.text('cover.stl'), findsOneWidget);
        await pieces(tester, '50');
        // Back on part 1, what was typed for it is still there.
        await tapAsync(tester, 'cnc_order_part_tab_0');
        expect(find.text('200'), findsOneWidget);

        await tapAsync(tester, 'orders-editor-create-order');
        await tester.pump(const Duration(milliseconds: 400));

        final sent = repo.taken.single;
        expect(sent.orderNo, 'CNC-0042');
        expect(sent.poNumber, 'PO-7781');
        expect(sent.draft, isFalse);
        expect(sent.pipeline!.name, 'Standard', reason: 'nobody chose one');
        expect(sent.toJson()['pipelineId'], sent.pipeline!.id);
        expect(sent.toJson()['skipStageIds'], [
          sent.pipeline!.stages
              .firstWhere((s) => s.name == 'Polishing')
              .stageId,
        ]);
        expect(sent.parts.map((p) => p.cadFileName).toList(), [
          'housing.stl',
          'lid.stl',
          'cover.stl',
        ]);
        expect(sent.parts.map((p) => p.partName).toList(), [
          'housing',
          'lid',
          'cover',
        ]);
        expect(sent.parts.map((p) => p.quantity).toList(), [200, 500, 50]);
        expect(sent.parts.map((p) => p.programFileName).toList(), [
          'bracket.nc',
          '',
          '',
        ]);
        expect(find.byType(CncOrderPartPanel), findsNothing, reason: 'closed');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('with no file it says what is missing; a part can start from '
        'a program alone, as a draft', (tester) async {
      repo = _Repo();
      await open(tester);
      await pickClient(tester);
      await tapAsync(tester, 'orders-editor-create-order');
      expect(repo.taken, isEmpty);
      expect(
        find.byType(CncOrderPartPanel),
        findsOneWidget,
        reason: 'still open',
      );

      await tapAsync(tester, 'cnc_order_program_only');
      expect(
        find.byKey(const ValueKey<String>('cnc_order_view_cad')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('cnc_order_program')),
        findsOneWidget,
      );
      await pieces(tester, '50');
      await tapAsync(tester, 'orders-editor-save-draft');
      await tester.pump(const Duration(milliseconds: 400));
      final sent = repo.taken.single;
      expect(sent.draft, isTrue);
      expect(sent.parts.single.cadFileKey, isEmpty);
      expect(sent.parts.single.programFileName, 'bracket.nc');
      expect(
        sent.parts.single.partName,
        'bracket',
        reason: 'named after the program',
      );
    });

    testWidgets('a part started from its program is given its 3D file after', (
      tester,
    ) async {
      repo = _Repo();
      await open(tester);
      // Before there is a part its fields are there, and wait.
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const ValueKey<String>('cnc_order_pieces')),
            )
            .enabled,
        isFalse,
      );
      await tapAsync(tester, 'cnc_order_program_only');
      await pieces(tester, '50');
      await tapAsync(tester, 'cnc_order_attach_cad');
      expect(find.text('housing.stl'), findsOneWidget);
      expect(find.text('Parts · 1'), findsOneWidget);
      expect(find.text('bracket'), findsNWidgets(2), reason: 'keeps its name');
      await pickClient(tester);
      await tapAsync(tester, 'orders-editor-create-order');
      await tester.pump(const Duration(milliseconds: 400));
      final sent = repo.taken.single.parts.single;
      expect(sent.cadFileKey, 'key/housing.stl');
      expect(sent.programFileName, 'bracket.nc');
    });
  });
}
