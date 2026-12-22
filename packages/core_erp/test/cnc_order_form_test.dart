import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:core_erp/core/media/cnc_program.dart';
import 'package:core_erp/features/clients/data/repositories/api_client_repository.dart';
import 'package:core_erp/features/clients/presentation/providers/clients_provider.dart';
import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/marketplace/data/marketplace_store.dart';
import 'package:core_erp/features/work_orders/data/watched_folder.dart';
import 'package:core_erp/features/work_orders/data/work_order_repository.dart';
import 'package:core_erp/features/work_orders/domain/work_order_models.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/features/items/data/repositories/api_item_repository.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:core_erp/features/orders/data/repositories/api_order_repository.dart';
import 'package:core_erp/features/orders/presentation/providers/orders_provider.dart';
import 'package:core_erp/features/units/data/repositories/api_unit_repository.dart';
import 'package:core_erp/features/units/presentation/providers/units_provider.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/cnc_order_form.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/cnc_order_part_panel.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/cnc_part_side.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/order_files.dart';
import 'package:core_erp/core/utils/typed_date.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/finishes_pipeline.dart';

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
  final List<OrderFileSection> sections = <OrderFileSection>[
    const OrderFileSection(id: 1, name: '3D files'),
    const OrderFileSection(id: 2, name: '2D files'),
    const OrderFileSection(id: 3, name: 'G code'),
  ];

  @override
  Future<List<OrderFileSection>> fileSections() async => List.of(sections);

  @override
  Future<OrderFileSection> createFileSection(String name) async {
    if (sections.any((s) => s.name.toLowerCase() == name.toLowerCase())) {
      throw StateError('There is already a section called "$name".');
    }
    final made = OrderFileSection(id: sections.length + 10, name: name);
    sections.add(made);
    return made;
  }

  @override
  Future<OrderFileSection> renameFileSection(int id, String name) async {
    if (sections.any((s) => s.id != id && s.name == name)) {
      throw StateError('There is already a folder called "$name".');
    }
    final at = sections.indexWhere((s) => s.id == id);
    return sections[at] = OrderFileSection(id: id, name: name);
  }

  final List<OrderBench> benchList = <OrderBench>[];

  @override
  Future<List<OrderBench>> benches() async => List.of(benchList);

  @override
  Future<OrderBench> createBench(String name) async {
    final made = OrderBench(id: benchList.length + 1, name: name);
    benchList.add(made);
    return made;
  }

  @override
  Future<void> deleteFileSection(int id) async =>
      sections.removeWhere((s) => s.id == id);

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
    OrderFile file(String name) =>
        OrderFile(sectionId: 1, name: name, size: 1, key: 'key/$name');
    final draft = CncOrderDraft();
    expect(draft.missing, ['a part']);
    draft.startParts();
    expect(draft.missing, ['the part name', 'the number of pieces']);
    // A drawing and a program are files only; a 3D file is a part, in place
    // of the one nothing was said of.
    draft.addFile(file('housing.dxf'));
    draft.addFile(file('housing.nc'));
    expect(draft.parts.single.isBlank, isTrue);
    draft.addFile(file('housing.STEP'));
    final one = draft.parts.single;
    expect(one.partName.text, 'housing');
    expect(draft.missing, ['the number of pieces']);
    one.pieces.text = '200';
    expect(draft.missing, isEmpty);
    draft.addFile(file('lid.stl'));
    expect(draft.missing, ['lid: the number of pieces']);
    one.pieces.text = '2.5';
    expect(draft.missing, [
      'housing: the number of pieces',
      'lid: the number of pieces',
    ]);
    // Taken off again, a file takes its part along unless it was filled in.
    draft.removeFile(draft.files.last);
    expect(draft.parts, [one]);
    draft.removeFile(draft.files.last);
    expect(draft.parts, [one]);
    expect(one.file, isNull);
    expect(one.label, 'housing');
    expect(draft.files.map((f) => f.name), ['housing.dxf', 'housing.nc']);
    draft.dispose();
  });

  test('a day is typed as it is written here, or as how long after', () {
    final from = DateTime(2026, 12, 15);
    expect(parseTypedDay('5-1-2027', from: from), DateTime(2027, 1, 5));
    expect(parseTypedDay('05 / 01 / 2027', from: from), DateTime(2027, 1, 5));
    expect(parseTypedDay('14d', from: from), DateTime(2026, 12, 29));
    expect(parseTypedDay('1.5M', from: from), DateTime(2027, 1, 29));
    for (final wrong in ['', '31-2-2027', '0d', 'soon', '12-2027']) {
      expect(parseTypedDay(wrong, from: from), isNull, reason: wrong);
    }
    expect(formatDay(DateTime(2027, 1, 5)), '05-01-2027');
  });

  group('New Order from the customer\'s files: one column after another', () {
    late _Repo repo;
    late Map<String, Uint8List> stored;

    /// What the file dialog gives, by the folder it was opened for, when a
    /// test says.
    List<PickedOrderFile> Function(String folder)? picking;

    /// The watched folder, when a test lists one.
    WatchedFolder? watched;
    String? pickedFolder;

    /// The pipelines, when a test keeps its own.
    ProcessRouteService? routes;
    setUp(() {
      routes = null;
      picking = null;
      watched = null;
      pickedFolder = null;
      // The Marketplace's features off: a part's Upload shows the folders.
      SharedPreferences.setMockInitialValues(<String, Object>{});
      MarketplaceStore.instance.debugReset();
    });

    PickedOrderFile stl(String name) => PickedOrderFile(
      name: name,
      bytes: Uint8List.fromList(utf8.encode(_triangle)),
    );

    Future<void> open(
      WidgetTester tester, [
      Size screen = const Size(1700, 1000),
    ]) async {
      tester.view.physicalSize = screen;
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
        pipelines:
            routes ?? ProcessRouteService(baseUrl: '', useMockResponses: true),
        machines: () => const [
          OrderMachine(id: 4, name: 'VMC 1', kind: 'VMC-1'),
          OrderMachine(
            id: 5,
            name: 'VMC 2',
            statusLabel: 'Under maintenance',
            takesWork: false,
          ),
        ],
        uploadFile:
            ({
              required Uint8List bytes,
              required String fileName,
              required String contentType,
            }) async {
              stored['key/$fileName'] = bytes;
              return 'key/$fileName';
            },
        folder: watched,
        pickFolder: () async => pickedFolder,
        pickFiles: (label, extensions, {bool many = false}) async =>
            picking?.call(label) ??
            (label == 'G code'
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
                  ]),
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
                  onPressed: () => CncOrderForm.open(context, setup),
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
          .element(find.byType(CncOrderForm))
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

    Finder key(String name) => find.byKey(ValueKey<String>(name));

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 12; i += 1) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> type(WidgetTester tester, String field, String text) async {
      await tester.enterText(key(field), text);
      await tester.pump();
    }

    /// Past the order, with the client chosen and no files.
    Future<void> toParts(WidgetTester tester) async {
      await pickClient(tester);
      await tapAsync(tester, 'cnc_order_next');
      await settle(tester);
    }

    double width(WidgetTester tester) =>
        tester.getSize(key('cnc_order_form')).width;

    /// Titles, what is in the fields and what is on the buttons: nothing in
    /// the window is a sentence (owner, 2026-12-14: "show only titles and
    /// in-field text").
    void onlyTitles(WidgetTester tester) {
      final said = tester
          .widgetList<Text>(
            find.descendant(
              of: find.byType(CncOrderForm),
              matching: find.byType(Text),
            ),
          )
          .map((t) => t.data ?? '')
          .where((t) => t.length > 34);
      expect(said, isEmpty);
    }

    testWidgets('the order first, then its parts with the files beside them, '
        'by Enter alone', (tester) async {
      repo = _Repo();
      await open(tester);
      expect(find.text('Create New Order'), findsOneWidget);
      onlyTitles(tester);

      // One column, in the order it is asked for.
      final tops = [
        for (final title in const [
          'Order Date',
          'Client Name',
          'PO Number',
          'Completion Date',
          'Order Code',
        ])
          tester.getTopLeft(find.text(title)),
      ];
      for (var i = 1; i < tops.length; i += 1) {
        expect(tops[i].dy, greaterThan(tops[i - 1].dy));
        expect(tops[i].dx, tops[0].dx);
      }
      expect(key('order_files_panel'), findsNothing);
      final one = width(tester);

      // The cursor is in the date; Next does not open without a client.
      final today = find.descendant(
        of: key('orders-editor-start-date-field'),
        matching: find.byType(EditableText),
      );
      expect(tester.widget<EditableText>(today).focusNode.hasFocus, isTrue);
      expect(
        tester.widget<EditableText>(today).controller.text,
        formatDay(DateTime.now()),
      );
      await tapAsync(tester, 'cnc_order_next');
      expect(find.text('Whose order is it?'), findsOneWidget);
      expect(key('order_files_panel'), findsNothing);

      await pickClient(tester);
      await type(tester, 'orders-editor-po-number-field', 'PO-7781');
      Future<void> enterTwice() async {
        for (var i = 0; i < 2; i += 1) {
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
        }
      }

      await enterTwice();
      tester.testTextInput.enterText('14d');
      await tester.pump();
      await enterTwice();
      tester.testTextInput.enterText('CNC-0042');
      await tester.pump();
      await enterTwice();
      await settle(tester);
      // The parts come next, files or not (owner, 2026-12-15: "let's say they
      // don't have a 3D file for it, then what?"); the files stand beside.
      final two = width(tester);
      expect(two, greaterThan(one + 380));
      expect(find.text('Parts · 1'), findsOneWidget);
      // No Upload Files for the whole order (owner, 2026-12-17): the files
      // come in by a part's own Upload, into the folders every part shares.
      expect(key('cnc_order_upload'), findsNothing);
      expect(key('order_files_panel'), findsNothing);
      final partName = find.descendant(
        of: key('cnc_order_part_name_0'),
        matching: find.byType(EditableText),
      );
      expect(tester.widget<EditableText>(partName).focusNode.hasFocus, isTrue);
      onlyTitles(tester);

      picking = (folder) => [stl('housing.stl')];
      await tapAsync(tester, 'cnc_order_part_upload_0');
      await settle(tester);
      final three = width(tester);
      expect(three, greaterThan(two + 380));
      for (final section in const ['3D files', '2D files', 'G code']) {
        expect(find.text(section), findsOneWidget);
      }
      final parts = tester.getRect(find.byType(CncOrderPartPanel));
      expect(
        parts.right,
        lessThanOrEqualTo(tester.getRect(key('order_files_panel')).left + 1),
        reason: 'parts second, files third',
      );

      // The 3D file is the part's, and names it.
      await tapAsync(tester, 'order_section_add_3D files');
      await settle(tester);
      expect(width(tester), three);
      expect(find.text('Parts · 1'), findsOneWidget);
      expect(find.text('Files · 1'), findsOneWidget);
      expect(tester.widget<Text>(key('part_side_title')).data, 'housing');
      onlyTitles(tester);
      // Each part has its own pipeline, beside the parts in place of the
      // files, alone: its file is its Upload's (owner, 2026-12-16: one
      // button, one window); the default one until another is chosen.
      expect(find.text('Standard · 7 stages'), findsNothing);
      await tapAsync(tester, 'cnc_order_part_pipeline_0');
      await settle(tester);
      expect(width(tester), three);
      expect(key('order_files_panel'), findsNothing);
      expect(tester.widget<Text>(key('part_side_title')).data, 'housing');
      expect(key('order_file_preview'), findsNothing);
      expect(find.text('Standard · 7 stages'), findsOneWidget);
      onlyTitles(tester);
      // Clicked again, the column shuts.
      await tapAsync(tester, 'cnc_order_part_pipeline_0');
      await settle(tester);
      expect(width(tester), two);
      // The first two columns are still there to go back to.
      expect(find.text('PO-7781'), findsOneWidget);

      // Its pieces, then Enter alone creates.
      final pieces = find.descendant(
        of: key('cnc_order_pieces_0'),
        matching: find.byType(EditableText),
      );
      tester.widget<EditableText>(pieces).focusNode.requestFocus();
      await tester.pump();
      tester.testTextInput.enterText('200');
      await tester.pump();
      await enterTwice();
      expect(repo.taken, isEmpty);
      expect(find.text('Enter again creates'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await settle(tester);

      final sent = repo.taken.single.toJson();
      final day = DateTime.now();
      String iso(DateTime d) => d.toIso8601String().substring(0, 10);
      expect(sent['orderNo'], 'CNC-0042');
      expect(sent['poNumber'], 'PO-7781');
      expect(sent['startDate'], iso(day));
      expect(sent['endDate'], iso(DateTime(day.year, day.month, day.day + 14)));
      expect(sent.containsKey('status'), isFalse);
      expect(sent['parts'], [
        {
          'quantity': 200,
          'partName': 'housing',
          'cadFileKey': 'key/housing.stl',
          'cadFileName': 'housing.stl',
          // Its pipeline was looked at: it says which, and the version it
          // was looked at on (doc 21 P3).
          'pipelineId': 1,
          'pipelineVersionId': 1001,
        },
      ]);
      expect((sent['files'] as List).single, {
        'sectionId': 1,
        'fileKey': 'key/housing.stl',
        'fileName': 'housing.stl',
        'sizeBytes': _triangle.length,
      });
      expect(find.byType(CncOrderForm), findsNothing, reason: 'closed');
      expect(tester.takeException(), isNull);
    });

    testWidgets('a file is looked at among the others, not over the window, '
        'and a program stays a file', (tester) async {
      repo = _Repo();
      await open(tester);
      await pickClient(tester);
      await tapAsync(tester, 'cnc_order_next');
      await settle(tester);
      await tapAsync(tester, 'cnc_order_part_upload_0');
      await settle(tester);
      await tapAsync(tester, 'order_section_add_G code');
      await settle(tester);
      expect(find.text('Files · 1'), findsOneWidget);
      expect(
        find.text('Parts · 1'),
        findsOneWidget,
        reason: 'a program is no part',
      );
      // Under a part's Upload, every 3D file is that part's.
      await tapAsync(tester, 'order_section_add_3D files');
      await settle(tester);
      expect(find.text('Files · 4'), findsOneWidget);
      expect(find.text('Parts · 1'), findsOneWidget);

      // Beside each other.
      final tiles = [
        for (final name in const ['housing.stl', 'lid.stl', 'cover.stl'])
          tester.getRect(key('order_file_$name')),
      ];
      expect(tiles.map((t) => t.top).toSet(), hasLength(1));

      final column = tester.getRect(key('order_files_panel'));
      final form = tester.getRect(key('cnc_order_form'));
      await tapAsync(tester, 'order_file_lid.stl');
      final preview = tester.getRect(key('order_file_preview'));
      expect(preview.width, closeTo(column.width, 1));
      expect(preview.height, 190, reason: 'kept small');
      expect(preview.left, closeTo(column.left, 1));
      expect(tester.getRect(key('cnc_order_form')), form);

      // Its full screen grows out of the preview until it fills this window
      // and no more; Esc, or its button, shrinks it back (owner, 2026-12-16).
      await tester.tap(key('cad-3d-fullscreen'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      final growing = tester.getRect(key('cad-3d-expanding'));
      expect(growing.height, greaterThan(preview.height));
      expect(growing.height, lessThan(form.height));
      await settle(tester);
      expect(tester.getRect(key('cad-3d-expanding')), form);
      expect(
        find.descendant(
          of: key('cnc_order_form'),
          matching: key('cad-3d-expanded'),
        ),
        findsOneWidget,
        reason: 'in the window, not over it',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      expect(
        tester.getRect(key('cad-3d-expanding')).height,
        lessThan(form.height),
        reason: 'shrinking back',
      );
      await settle(tester);
      expect(key('cad-3d-expanded'), findsNothing);
      expect(key('order_file_preview'), findsOneWidget);
      expect(tester.getRect(key('cnc_order_form')), form);
      await tester.tap(key('cad-3d-fullscreen'));
      await settle(tester);
      await tester.tap(key('cad-3d-exit-fullscreen'));
      await settle(tester);
      expect(key('cad-3d-expanded'), findsNothing);
      expect(key('order_file_preview'), findsOneWidget);
      // The others are there to go on with, and the next takes its place.
      await tapAsync(tester, 'order_file_bracket.nc');
      expect(key('order_file_preview'), findsOneWidget);
      expect(
        find.descendant(
          of: key('order_file_preview'),
          matching: find.textContaining('O1001'),
        ),
        findsOneWidget,
      );
      await tapAsync(tester, 'order_file_preview_close');
      expect(key('order_file_preview'), findsNothing);

      // The same file again is refused; one taken off leaves the part.
      await tapAsync(tester, 'order_section_add_3D files');
      expect(find.text('Files · 4'), findsOneWidget);
      await tapAsync(tester, 'order_file_remove_cover.stl');
      expect(find.text('Files · 3'), findsOneWidget);
      expect(find.text('Parts · 1'), findsOneWidget);

      await type(tester, 'cnc_order_pieces_0', '5');
      await tapAsync(tester, 'orders-editor-save-draft');
      await settle(tester);
      final sent = repo.taken.single;
      expect(sent.draft, isTrue);
      expect(sent.files.map((f) => (f.sectionId, f.fileName)), [
        (3, 'bracket.nc'),
        (1, 'housing.stl'),
        (1, 'lid.stl'),
      ]);
      // Picked under the part's Upload, the program is the part's.
      expect(sent.parts.single.programFileKey, 'key/bracket.nc');
      // The refusals are still being said.
      await tester.pump(const Duration(seconds: 5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('sections are made and deleted where the files are', (
      tester,
    ) async {
      repo = _Repo();
      await open(tester);
      await pickClient(tester);
      await tapAsync(tester, 'cnc_order_next');
      await settle(tester);
      await tapAsync(tester, 'cnc_order_part_upload_0');
      await settle(tester);

      await tapAsync(tester, 'order_section_new');
      await type(tester, 'order_section_name', 'G code');
      await tapAsync(tester, 'order_section_save');
      expect(
        find.text('There is already a section called "G code".'),
        findsOneWidget,
      );
      await type(tester, 'order_section_name', 'Inspection');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(find.text('Inspection'), findsOneWidget);
      expect(key('order_section_name'), findsNothing);
      expect(find.byType(Dialog), findsOneWidget, reason: 'the order alone');

      await tapAsync(tester, 'order_section_delete_2D files');
      await settle(tester);
      expect(find.text('2D files'), findsNothing);
      expect(repo.sections.map((s) => s.name), [
        '3D files',
        'G code',
        'Inspection',
      ]);

      // One that holds files says why it cannot be.
      await tapAsync(tester, 'order_section_add_G code');
      await settle(tester);
      final delete = tester.widget<IconButton>(
        key('order_section_delete_G code'),
      );
      expect(delete.onPressed, isNull);
      expect(delete.tooltip, 'Take its files off first');

      // The folders are the same under every part's Upload (owner,
      // 2026-12-17: "folder structure will be common for all and will be
      // persistent").
      List<String> folders() => [
        for (final name in const ['3D files', '2D files', 'G code', 'Inspection'])
          if (find
              .descendant(
                of: key('order_files_panel'),
                matching: find.text(name),
              )
              .evaluate()
              .isNotEmpty)
            name,
      ];
      expect(folders(), ['3D files', 'G code', 'Inspection']);
      await tapAsync(tester, 'cnc_order_add_part');
      await tapAsync(tester, 'cnc_order_part_upload_1');
      await settle(tester);
      expect(folders(), ['3D files', 'G code', 'Inspection']);
      expect(find.text('Files · 0'), findsOneWidget);

      // And still there for the next order.
      await tapAsync(tester, 'cnc_order_cancel');
      await settle(tester);
      expect(find.byType(CncOrderForm), findsNothing);
      await tester.tap(key('new_order'));
      await settle(tester);
      await toParts(tester);
      await tapAsync(tester, 'cnc_order_part_upload_0');
      await settle(tester);
      expect(folders(), ['3D files', 'G code', 'Inspection']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a part is a name and how many, with no file at all', (
      tester,
    ) async {
      repo = _Repo();
      await open(tester);
      await toParts(tester);
      expect(find.text('Parts · 1'), findsOneWidget);
      await tapAsync(tester, 'orders-editor-create-order');
      expect(repo.taken, isEmpty);
      expect(find.text('What is this part?'), findsOneWidget);
      await type(tester, 'cnc_order_part_name_0', 'Spacer');
      await type(tester, 'cnc_order_pieces_0', '50');
      await tapAsync(tester, 'cnc_order_add_part');
      // Asked for again it is the same blank one, not a third.
      await tapAsync(tester, 'cnc_order_add_part');
      expect(find.text('Parts · 2'), findsOneWidget);
      await tapAsync(tester, 'cnc_order_remove_part_1');
      await tapAsync(tester, 'orders-editor-create-order');
      await settle(tester);
      expect(repo.taken.single.parts.map((p) => p.toJson()), [
        {'quantity': 50, 'partName': 'Spacer'},
      ]);
      expect(repo.taken.single.files, isEmpty);
    });

    // Owner, 2026-12-16: a part's Upload shows the order's folders (Create
    // folder, 3D files, 2D files, G code) with only that part's files; + opens
    // the file dialog and what is picked is the part's. One button, one
    // window. (The watched folder is kept for later.)
    testWidgets('a part\'s Upload shows the folders with its own files, and + '
        'picks files that are its own', (tester) async {
      repo = _Repo();
      picking = (folder) => folder == 'G code'
          ? [
              PickedOrderFile(
                name: 'housing.nc',
                bytes: Uint8List.fromList(utf8.encode(_program)),
              ),
            ]
          : [stl('housing.stl')];
      await open(tester);
      await toParts(tester);
      await type(tester, 'cnc_order_part_name_0', 'Housing');
      await type(tester, 'cnc_order_pieces_0', '20');
      await tapAsync(tester, 'cnc_order_add_part');
      await type(tester, 'cnc_order_part_name_1', 'Lid');
      await type(tester, 'cnc_order_pieces_1', '5');
      Finder inPanel(String text) => find.descendant(
        of: key('order_files_panel'),
        matching: find.text(text),
      );

      await tapAsync(tester, 'cnc_order_part_upload_0');
      await settle(tester);
      expect(tester.widget<Text>(key('part_side_title')).data, 'Housing');
      expect(key('order_section_new'), findsOneWidget);
      for (final folder in ['3D files', '2D files', 'G code']) {
        expect(inPanel(folder), findsOneWidget, reason: folder);
      }
      expect(inPanel('Files · 0'), findsOneWidget);
      expect(key('watched_folder_files'), findsNothing);
      onlyTitles(tester);

      // + opens the dialog; what is picked is Housing's, not a part of its own.
      await tapAsync(tester, 'order_section_add_3D files');
      await settle(tester);
      await tapAsync(tester, 'order_section_add_G code');
      await settle(tester);
      expect(stored.keys, ['key/housing.stl', 'key/housing.nc']);
      expect(find.text('Parts · 2'), findsOneWidget);
      expect(inPanel('Files · 2'), findsOneWidget);
      expect(inPanel('housing.stl'), findsOneWidget);
      expect(
        tester
            .widget<TextFormField>(key('cnc_order_part_name_0'))
            .controller!
            .text,
        'Housing',
        reason: 'named by hand',
      );

      // Lid's Upload: the same folders, none of Housing's files, and a folder
      // Housing has files in is not deleted from here.
      await tapAsync(tester, 'cnc_order_part_upload_1');
      await settle(tester);
      expect(tester.widget<Text>(key('part_side_title')).data, 'Lid');
      expect(inPanel('Files · 0'), findsOneWidget);
      expect(inPanel('housing.stl'), findsNothing);
      expect(
        tester
            .widget<IconButton>(key('order_section_delete_3D files'))
            .onPressed,
        isNull,
      );
      // Its pipeline takes the column's place.
      await tapAsync(tester, 'cnc_order_part_pipeline_1');
      await settle(tester);
      expect(key('order_files_panel'), findsNothing);
      expect(key('order_file_preview'), findsNothing);

      // Taken off from Housing's Upload, Housing stays, with its program.
      await tapAsync(tester, 'cnc_order_part_upload_0');
      await settle(tester);
      await tapAsync(tester, 'order_file_remove_housing.stl');
      await settle(tester);
      expect(find.text('Parts · 2'), findsOneWidget);
      expect(inPanel('Files · 1'), findsOneWidget);
      await tapAsync(tester, 'order_section_add_3D files');
      await settle(tester);

      await tapAsync(tester, 'orders-editor-create-order');
      await settle(tester);
      final sent = repo.taken.single.toJson();
      expect(sent['parts'], [
        {
          'quantity': 20,
          'partName': 'Housing',
          'cadFileKey': 'key/housing.stl',
          'cadFileName': 'housing.stl',
          'programFileKey': 'key/housing.nc',
          'programFileName': 'housing.nc',
        },
        // Its pipeline was looked at: the default one is sent.
        {
          'quantity': 5,
          'partName': 'Lid',
          'pipelineId': 1,
          'pipelineVersionId': 1001,
        },
      ]);
      expect([
        for (final f in sent['files'] as List) f['fileName'],
      ], unorderedEquals(['housing.stl', 'housing.nc']));
      expect(tester.takeException(), isNull);
    });

    // Owner, 2026-12-16: the Marketplace's Watched Folder, on, gives a part's
    // Upload the folder the PC downloads into, kept up to date, newest first,
    // under a place where the file clicked is seen; its tick uploads it and
    // shuts the column, its cross puts it back. "Choose a file" there is a
    // title and an information mark, not a sentence.
    testWidgets(
      'with the Watched Folder on, a part\'s Upload lists the folder; '
      'a file clicked is shown, and its tick makes it the part\'s own',
      (tester) async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          MarketplaceStore.prefsKey: <String>['watched_folder'],
        });
        MarketplaceStore.instance.debugReset();
        addTearDown(MarketplaceStore.instance.debugReset);
        repo = _Repo();
        final folder = _Folder()
          ..add('/home/me/Downloads', 'notes.txt', minutes: 90)
          ..add('/home/me/Downloads', 'housing.stl', minutes: 5);
        watched = folder;
        await open(tester);
        await toParts(tester);
        await tapAsync(tester, 'cnc_order_part_upload_0');
        await settle(tester);
        expect(key('order_files_panel'), findsNothing);
        expect(key('part_file_choose'), findsOneWidget);
        expect(find.text('Choose a file'), findsOneWidget);
        expect(key('part_file_choose_info'), findsOneWidget);
        expect(
          tester.widget<Text>(key('watched_folder_name')).data,
          'Downloads',
        );
        double top(String name) =>
            tester.getTopLeft(key('watched_file_$name')).dy;
        expect(
          top('housing.stl'),
          lessThan(top('notes.txt')),
          reason: 'newest',
        );
        onlyTitles(tester);

        // Something arrives while the column is open.
        folder
          ..add('/home/me/Downloads', 'lid.stl', minutes: 0)
          ..arrived.add(null);
        await settle(tester);
        expect(top('lid.stl'), lessThan(top('housing.stl')));

        // Clicked, it is only shown; its cross puts it back.
        await tapAsync(tester, 'watched_file_housing.stl');
        await settle(tester);
        expect(key('order_file_preview'), findsOneWidget);
        expect(stored, isEmpty);
        await tapAsync(tester, 'part_file_cancel');
        await settle(tester);
        expect(key('part_file_choose'), findsOneWidget);
        expect(stored, isEmpty);

        // Its tick stores it, names the part by it, and shuts the column.
        await tapAsync(tester, 'watched_file_housing.stl');
        await settle(tester);
        await tapAsync(tester, 'part_file_upload');
        await settle(tester);
        expect(stored.keys, ['key/housing.stl']);
        expect(find.text('housing'), findsWidgets);
        expect(key('watched_folder_files'), findsNothing);

        // Its Upload again shows the part's file, with a cross to take it off;
        // another file's tick takes its place.
        await tapAsync(tester, 'cnc_order_part_upload_0');
        await settle(tester);
        expect(key('part_file_remove'), findsOneWidget);
        await tapAsync(tester, 'watched_file_lid.stl');
        await settle(tester);
        await tapAsync(tester, 'part_file_upload');
        await settle(tester);
        expect(stored.keys, ['key/housing.stl', 'key/lid.stl']);
        expect(find.text('lid'), findsWidgets, reason: 'named by its file');
        expect(find.text('housing'), findsNothing);

        // Another folder is watched from here on.
        await tapAsync(tester, 'cnc_order_part_upload_0');
        await settle(tester);
        pickedFolder = '/home/me/Customers';
        folder.add('/home/me/Customers', 'bracket.step', minutes: 1);
        await tapAsync(tester, 'watched_folder_change');
        await settle(tester);
        expect(folder.chosen, '/home/me/Customers');
        expect(
          tester.widget<Text>(key('watched_folder_name')).data,
          'Customers',
        );
        expect(key('watched_file_bracket.step'), findsOneWidget);

        await type(tester, 'cnc_order_pieces_0', '12');
        await tapAsync(tester, 'orders-editor-create-order');
        await settle(tester);
        expect(repo.taken.single.toJson()['parts'], [
          {
            'quantity': 12,
            'partName': 'lid',
            'cadFileKey': 'key/lid.stl',
            'cadFileName': 'lid.stl',
          },
        ]);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('a smaller screen still reaches every column', (tester) async {
      repo = _Repo();
      await open(tester, const Size(1180, 720));
      await toParts(tester);
      await tapAsync(tester, 'cnc_order_part_upload_0');
      await settle(tester);
      expect(tester.takeException(), isNull);
      final form = tester.getRect(key('cnc_order_form'));
      expect(form.right, lessThanOrEqualTo(1180));
      final pieces = tester.getRect(key('cnc_order_pieces_0'));
      expect(pieces.right, lessThan(form.right));
      expect(
        tester.getRect(key('order_files_panel')).left,
        greaterThanOrEqualTo(form.left),
      );
      // The parts stand before the files (owner, 2026-12-15).
      final parts = tester.getRect(find.byType(CncOrderPartPanel));
      expect(parts.left, greaterThanOrEqualTo(form.left));
      expect(
        parts.right,
        lessThanOrEqualTo(tester.getRect(key('order_files_panel')).left + 1),
      );
    });

    testWidgets('an order goes through what an earlier one did, chosen by its '
        'number', (tester) async {
      final standard = (await ProcessRouteService(
        baseUrl: '',
        useMockResponses: true,
      ).pipelines()).first;
      int id(String name) =>
          standard.stages.firstWhere((s) => s.name == name).stageId;
      repo = _Repo();
      for (final (i, (no, part, out)) in [
        (
          'CNC-0007',
          'Flange',
          {id('Turning'), id('Drilling'), id('Polishing')},
        ),
        ('CNC-0008', 'Bracket', <int>{}),
      ].indexed) {
        repo.orders.add(
          WorkOrderRecord(
            id: 31 + i,
            woNo: 'WO-${31 + i}',
            orderItemId: 81 + i,
            orderNo: no,
            itemId: 91 + i,
            itemName: part,
            clientName: 'Atlas Pumps',
            targetQty: 5,
            machines: [
              HeldPieces(
                machineId: 3 + i,
                machineName: i == 0 ? 'Haas VF2' : 'Doosan Lynx',
                quantity: 5,
              ),
            ],
          ).withPipeline(standard, skip: out),
        );
      }
      await open(tester);
      await toParts(tester);
      await tapAsync(tester, 'cnc_order_part_pipeline_0');
      await settle(tester);
      await tapAsync(tester, 'order_pipeline_field');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Pipelines'), findsOneWidget);
      expect(find.text('Orders'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('CNC-0008 · Atlas Pumps')).dy,
        lessThan(tester.getTopLeft(find.text('CNC-0007 · Atlas Pumps')).dy),
        reason: 'newest first',
      );
      expect(find.text('Standard, all 7 stages'), findsOneWidget);
      expect(
        find.text('Standard without Turning, Drilling, Polishing'),
        findsOneWidget,
      );
      expect(find.text('Flange · Haas VF2'), findsOneWidget);

      // By its part, its machine, its number, or a word of each.
      for (final (typed, found) in [
        ('bracket', 'CNC-0008'),
        ('haas', 'CNC-0007'),
        ('atlas lynx', 'CNC-0008'),
        ('0007', 'CNC-0007'),
      ]) {
        await tester.enterText(
          find.byKey(const ValueKey<String>('searchable_select_search')),
          typed,
        );
        await tester.pump();
        for (final no in const ['CNC-0007', 'CNC-0008']) {
          expect(
            find.text('$no · Atlas Pumps'),
            no == found ? findsOneWidget : findsNothing,
            reason: typed,
          );
        }
        expect(find.textContaining('New pipeline "'), findsNothing);
      }
      await tester.enterText(
        find.byKey(const ValueKey<String>('searchable_select_search')),
        '',
      );
      await tester.pump();

      // Or by its machine alone. Nobody is recorded on an order yet, so
      // Worker says why it cannot be used.
      final worker = find.byKey(
        const ValueKey<String>('searchable_select_filter_Worker'),
      );
      expect(
        find.descendant(
          of: worker,
          matching: find.byTooltip(
            'Workers show here once they scan the machines they work on',
          ),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('searchable_select_filter_Machine')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Doosan Lynx'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.text('Haas VF2'));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('CNC-0008 · Atlas Pumps'), findsNothing);
      expect(find.text('Pipelines'), findsNothing);
      await tester.runAsync(() async {
        await tester.tap(find.text('CNC-0007 · Atlas Pumps'));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('CNC-0007 · 4 of 7 stages'), findsOneWidget);

      // One more left out, on this order alone.
      await tapAsync(tester, 'order_pipeline_skip_Pre-processing');
      expect(find.text('CNC-0007 · 3 of 7 stages'), findsOneWidget);

      await type(tester, 'cnc_order_part_name_0', 'Flange');
      await type(tester, 'cnc_order_pieces_0', '5');
      await tapAsync(tester, 'orders-editor-create-order');
      await tester.pump(const Duration(milliseconds: 400));
      final whole = repo.taken.single.toJson();
      expect(whole.containsKey('pipelineFromWorkOrderId'), isFalse);
      final sent = (whole['parts'] as List).single as Map<String, dynamic>;
      expect(sent['pipelineFromWorkOrderId'], 31);
      expect(sent.containsKey('pipelineId'), isFalse);
      expect((sent['skipStageIds'] as List).toSet(), {
        id('Turning'),
        id('Drilling'),
        id('Polishing'),
        id('Pre-processing'),
      });
    });

    testWidgets('two dots under a stage give it a machine and a bench, each on '
        'a branch of its own', (tester) async {
      repo = _Repo();
      await open(tester);
      await toParts(tester);
      await tapAsync(tester, 'cnc_order_part_pipeline_0');
      await settle(tester);
      Future<void> pick(String what) async {
        await tester.runAsync(() async {
          await tester.tap(find.text(what).last);
          await Future<void>.delayed(const Duration(milliseconds: 80));
        });
        await settle(tester);
      }

      Future<void> dot(String name) async {
        await tapAsync(tester, name);
        await settle(tester);
      }

      // A click leaves nothing out any more: it gives the two dots.
      expect(key('order_pipeline_machine_Milling'), findsNothing);
      await tapAsync(tester, 'order_pipeline_stage_Milling');
      expect(find.text('Standard · 7 stages'), findsOneWidget);
      final name = tester.getRect(find.text('Milling'));
      final first = tester.getRect(key('order_pipeline_machine_Milling'));
      final second = tester.getRect(key('order_pipeline_bench_Milling'));
      expect(first.top, greaterThanOrEqualTo(name.bottom));
      expect(second.left, greaterThanOrEqualTo(first.right));
      for (final (dot, says) in [('machine', 'Machine'), ('bench', 'Bench')]) {
        expect(
          find.descendant(
            of: key('order_pipeline_${dot}_Milling'),
            matching: find.text(says),
          ),
          findsOneWidget,
        );
      }

      // Put away unchosen, the list leaves no branch behind.
      await dot('order_pipeline_machine_Milling');
      expect(find.text('VMC 1'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(key('order_pipeline_machine_of_Milling'), findsNothing);

      // One that is down cannot be given work.
      await dot('order_pipeline_machine_Milling');
      await pick('VMC 2');
      expect(key('order_pipeline_machine_of_Milling'), findsNothing);
      expect(find.text('VMC 2: under maintenance.'), findsOneWidget);

      await dot('order_pipeline_machine_Milling');
      await pick('VMC 1');
      final on = tester.getRect(key('order_pipeline_machine_of_Milling'));
      expect(on.top, greaterThan(name.bottom), reason: 'below its stage');
      expect(on.left, greaterThan(name.left), reason: 'further in');

      // There is no bench yet: typing its name makes it.
      await dot('order_pipeline_bench_Milling');
      await tester.enterText(find.byType(TextField).last, 'Deburr bench');
      await tester.pump();
      await pick('New bench "Deburr bench"');
      expect(repo.benchList.single.name, 'Deburr bench');
      expect(key('order_pipeline_bench_of_Milling'), findsOneWidget);

      // Opening another stage keeps the branches; a stage left out has none.
      await tapAsync(tester, 'order_pipeline_stage_Polishing');
      expect(key('order_pipeline_machine_Milling'), findsNothing);
      expect(key('order_pipeline_machine_of_Milling'), findsOneWidget);
      await dot('order_pipeline_bench_Polishing');
      await pick('Deburr bench');
      await tapAsync(tester, 'order_pipeline_skip_Polishing');
      expect(key('order_pipeline_bench_of_Polishing'), findsNothing);
      onlyTitles(tester);

      // Where the material comes in: who brings it, at one click.
      const material = 'Material processing';
      await tapAsync(tester, 'order_pipeline_stage_$material');
      expect(key('order_pipeline_machine_$material'), findsNothing);
      expect(find.text('Self'), findsOneWidget);
      expect(find.text('Client Procured'), findsOneWidget);
      await tapAsync(tester, 'order_pipeline_self_$material');
      await tapAsync(tester, 'order_pipeline_client_$material');
      await tapAsync(tester, 'order_pipeline_stage_$material');
      expect(find.text('Self'), findsNothing, reason: 'one or the other');
      expect(
        find.descendant(
          of: key('order_pipeline_material_of_$material'),
          matching: find.text('Client Procured'),
        ),
        findsOneWidget,
      );

      await type(tester, 'cnc_order_part_name_0', 'Flange');
      await type(tester, 'cnc_order_pieces_0', '5');
      await tapAsync(tester, 'orders-editor-create-order');
      await settle(tester);
      final part = repo.taken.single.parts.single;
      final firstStage = part.pipeline!.stages.first;
      final stage = part.pipeline!.stages.firstWhere(
        (s) => s.name == 'Milling',
      );
      expect(part.toJson()['stagePlaces'], [
        {'stageId': firstStage.stageId, 'materialFrom': 'client'},
        {'stageId': stage.stageId, 'machineId': 4, 'benchId': 1},
      ]);
      expect(tester.takeException(), isNull);
    });

    // Owner, 2026-12-18: a main node holds nodes under it, and an order goes
    // through "any one of them".
    testWidgets('a part goes through one of the nodes under a main node, the '
        'first unless another is chosen', (tester) async {
      repo = _Repo();
      routes = ProcessRouteService(baseUrl: '', useMockResponses: true);
      final standard = (await routes!.pipelines()).first;
      await routes!.savePipeline(
        id: standard.id,
        name: standard.name,
        stages: [for (final stage in standard.stages) stage.name],
        options: {
          'Milling': ['Face milling', 'Slot milling'],
        },
        isDefault: true,
      );
      await open(tester);
      await toParts(tester);
      await tapAsync(tester, 'cnc_order_part_pipeline_0');
      await settle(tester);

      // The first is on the line, with its main node's name.
      expect(find.text('Milling · Face milling'), findsOneWidget);
      expect(key('order_pipeline_stage_Slot milling'), findsNothing);

      // Opened, it offers the others; one chosen takes its place.
      await tapAsync(tester, 'order_pipeline_stage_Face milling');
      expect(key('order_pipeline_way_Slot milling'), findsOneWidget);
      await tapAsync(tester, 'order_pipeline_way_Slot milling');
      await settle(tester);
      expect(find.text('Milling · Slot milling'), findsOneWidget);
      expect(find.text('Milling · Face milling'), findsNothing);

      // Given a machine, it is saved with the part.
      await tapAsync(tester, 'order_pipeline_machine_Slot milling');
      await settle(tester);
      await tester.runAsync(() async {
        await tester.tap(find.text('VMC 1').last);
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await settle(tester);
      expect(key('order_pipeline_machine_of_Slot milling'), findsOneWidget);

      await type(tester, 'cnc_order_part_name_0', 'Flange');
      await type(tester, 'cnc_order_pieces_0', '5');
      await tapAsync(tester, 'orders-editor-create-order');
      await settle(tester);
      final part = repo.taken.single.parts.single;
      final milling = part.pipeline!.stages.firstWhere(
        (s) => s.name == 'Milling',
      );
      final slot = milling.options.last;
      final sent = part.toJson();
      expect(sent['stageChoices'], [
        {'groupStageId': milling.stageId, 'stageId': slot.stageId},
      ]);
      expect(sent['stagePlaces'], [
        {'stageId': slot.stageId, 'machineId': 4},
      ]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a pipeline drawn with ways chosen with the order: a way is '
        'several stages and may hold a decision of its own, and the ways '
        'chosen go with the version they were chosen on', (tester) async {
      repo = _Repo();
      routes = ProcessRouteService(baseUrl: '', useMockResponses: true);
      final standard = (await routes!.pipelines()).first;
      final draft = await routes!.startPipelineDraft(standard.id);
      await routes!.savePipelineDraft(
        standard.id,
        finishesPipeline(standard.id),
        expectedRevision: draft.revision,
      );
      final v2 = await routes!.publishPipeline(standard.id);
      final listed = (await routes!.pipelines()).first;
      expect([listed.shape, listed.forOrders, listed.version], [
        'graph',
        true,
        2,
      ]);
      await open(tester);
      await toParts(tester);
      await tapAsync(tester, 'cnc_order_part_pipeline_0');
      await settle(tester);

      // The first ways: anodised, then sealed.
      expect(find.text('Finish · Anodising'), findsOneWidget);
      expect(find.text('Finish · Sealing'), findsOneWidget);
      expect(key('order_pipeline_stage_Painting'), findsNothing);

      // Painting chosen on the stage its way starts with: its own decision
      // comes with it.
      await tapAsync(tester, 'order_pipeline_stage_Anodising');
      await tapAsync(tester, 'order_pipeline_way_Painting');
      await settle(tester);
      expect(find.text('Finish · Painting'), findsOneWidget);
      expect(find.text('Coat · Powder coat'), findsOneWidget);
      expect(key('order_pipeline_stage_Sealing'), findsNothing);
      await tapAsync(tester, 'order_pipeline_stage_Powder coat');
      await tapAsync(tester, 'order_pipeline_way_Wet paint');
      await settle(tester);
      expect(find.text('Coat · Wet paint'), findsOneWidget);

      await type(tester, 'cnc_order_part_name_0', 'Bracket');
      await type(tester, 'cnc_order_pieces_0', '5');
      await tapAsync(tester, 'orders-editor-create-order');
      await settle(tester);
      final part = repo.taken.single.parts.single;
      int stageOf(String key) => v2.node(key)!.stageId!;
      final sent = part.toJson();
      expect(sent['pipelineVersionId'], v2.versionId);
      expect(
        (sent['stageChoices'] as List).toSet(),
        {
          {'groupStageId': stageOf('finish'), 'stageId': stageOf('paint')},
          {'groupStageId': stageOf('coat'), 'stageId': stageOf('wet')},
        },
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a folder and a file are renamed where they stand', (
      tester,
    ) async {
      repo = _Repo();
      await open(tester);
      await pickClient(tester);
      await tapAsync(tester, 'cnc_order_next');
      await settle(tester);
      await tapAsync(tester, 'cnc_order_part_upload_0');
      await settle(tester);

      Future<void> rename(String what, String to) async {
        await tester.tap(key(what));
        await tester.pump();
        await tester.pump();
        await tester.enterText(key('rename_field'), to);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await settle(tester);
      }

      await rename('order_section_rename_3D files', 'Models');
      expect(repo.sections.first.name, 'Models');
      expect(find.text('Models'), findsOneWidget);
      // Refused, it stays open to be put right; Esc leaves it as it was.
      await rename('order_section_rename_Models', 'G code');
      expect(
        find.text('There is already a folder called "G code".'),
        findsOneWidget,
      );
      expect(key('rename_field'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.text('Models'), findsOneWidget);
      expect(find.byType(CncOrderForm), findsOneWidget);

      await tapAsync(tester, 'order_section_add_Models');
      await settle(tester);
      // The part started from a file is called what the file is.
      await rename('order_file_name_housing.stl', 'Left half');
      expect(key('order_file_Left half.stl'), findsOneWidget);
      expect(
        tester.widget<Text>(key('part_side_title')).data,
        'Left half',
        reason: 'the part',
      );
      await rename('order_file_name_Left half.stl', 'LID');
      expect(find.text('LID.stl is in that folder already.'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);

      // The preview is small, with what it is looked at with in its corner.
      await tapAsync(tester, 'order_file_Left half.stl');
      expect(tester.getSize(key('order_file_preview')).height, 190);
      for (final tool in ['zoom-in', 'zoom-out', 'turn-back', 'lines']) {
        await tester.tap(key('cad-3d-$tool'));
        await tester.pump(const Duration(milliseconds: 300));
      }
      await tester.tap(key('order_file_preview_close'));
      await settle(tester);
      expect(key('order_file_preview'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a pipeline is made in the form, which stays its size however '
        'many stages it has, and saving the order keeps it', (tester) async {
      repo = _Repo();
      await open(tester);
      await toParts(tester);
      await tapAsync(tester, 'cnc_order_part_pipeline_0');
      await settle(tester);
      final form = tester.getRect(find.byType(PartPipelinePanel));
      await tapAsync(tester, 'order_pipeline_new');
      await tester.enterText(
        find.byKey(const ValueKey<String>('pipeline_name')),
        'Dies',
      );
      for (var i = 1; i <= 16; i += 1) {
        await tester.enterText(
          find.byKey(const ValueKey<String>('pipeline_new_stage')),
          'Stage $i',
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        await tester.pump();
      }
      expect(find.byType(Dialog), findsOneWidget, reason: 'the order alone');
      expect(tester.getRect(find.byType(PartPipelinePanel)), form);
      // The stage being typed is in sight, under the name that stays put.
      for (final key in ['pipeline_name', 'pipeline_new_stage']) {
        final at = tester.getRect(find.byKey(ValueKey<String>(key)));
        expect(at.top, greaterThanOrEqualTo(form.top), reason: key);
        expect(at.bottom, lessThanOrEqualTo(form.bottom), reason: key);
      }
      expect(tester.takeException(), isNull);

      await type(tester, 'cnc_order_part_name_0', 'Flange');
      await type(tester, 'cnc_order_pieces_0', '5');
      await tapAsync(tester, 'orders-editor-create-order');
      await tester.pump(const Duration(milliseconds: 400));
      final sent = repo.taken.single.parts.single;
      expect(repo.taken.single.pipeline, isNull, reason: 'the part has it');
      expect(sent.pipeline!.name, 'Dies');
      expect(sent.pipeline!.stages, hasLength(16));
      expect(sent.toJson()['pipelineId'], sent.pipeline!.id);
    });
  });
}

/// A watched folder in memory: files by folder, and a change said by hand.
class _Folder implements WatchedFolder {
  String? chosen;
  final Map<String, List<FolderFile>> _byPath = <String, List<FolderFile>>{};
  final StreamController<void> arrived = StreamController<void>.broadcast();

  void add(String folder, String name, {required int minutes}) =>
      (_byPath[folder] ??= <FolderFile>[]).add(
        FolderFile(
          path: '$folder/$name',
          name: name,
          size: _triangle.length,
          modified: DateTime.now().subtract(Duration(minutes: minutes)),
        ),
      );

  @override
  Future<FolderPlace> where() async => chosen == null
      ? (path: '/home/me/Downloads', chosen: false)
      : (path: chosen, chosen: true);

  @override
  Future<void> choose(String? path) async => chosen = path;

  @override
  Future<List<FolderFile>> files(String path) async =>
      [...?_byPath[path]]..sort((a, b) => b.modified.compareTo(a.modified));

  @override
  Stream<void> changes(String path) => arrived.stream;

  @override
  Future<Uint8List> read(FolderFile file) async =>
      Uint8List.fromList(utf8.encode(_triangle));
}


