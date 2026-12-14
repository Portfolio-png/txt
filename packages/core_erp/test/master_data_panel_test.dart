import 'package:flutter/services.dart';
import 'package:core_erp/core/app_flow_hooks.dart';
import 'package:core_erp/features/materials/domain/material_definition.dart';
import 'package:core_erp/features/production_pipelines/domain/pen_paper_baseline.dart';
import 'package:core_erp/features/production_pipelines/domain/raw_stock_form.dart';
import 'package:core_erp/features/production_pipelines/domain/sheet_part.dart';
import 'package:core_erp/features/production_pipelines/presentation/widgets/band_form_animation.dart';
import 'package:core_erp/features/production_pipelines/presentation/widgets/master_data_dialog.dart';
import 'package:core_erp/features/production_pipelines/presentation/widgets/pen_paper_baseline_widget.dart';
import 'package:core_erp/features/production_pipelines/presentation/widgets/raw_sheet_review.dart';
import 'package:core_erp/features/production_pipelines/presentation/widgets/sheet_dimension_figure.dart';
import 'package:core_erp/features/vendors/data/repositories/vendor_repository.dart';
import 'package:core_erp/features/vendors/domain/vendor_definition.dart';
import 'package:core_erp/features/vendors/domain/vendor_inputs.dart';
import 'package:core_erp/features/vendors/presentation/providers/vendors_provider.dart';
import 'package:flutter/material.dart';
import 'package:core_erp/core/widgets/app_button.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

VendorDefinition _vendor(int id, String name) => VendorDefinition(
  id: id,
  name: name,
  alias: '',
  gstNumber: '',
  address: '',
  contactName: '',
  phone: '',
  email: '',
  isArchived: false,
  usageCount: 0,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

/// The Vendors master, in memory.
class _Vendors implements VendorRepository {
  final List<VendorDefinition> rows = [_vendor(1, 'Tata Steel')];

  @override
  Future<void> init() async {}

  @override
  Future<List<VendorDefinition>> getVendors() async => List.of(rows);

  @override
  Future<VendorDefinition?> getVendor(int id) async =>
      rows.where((v) => v.id == id).firstOrNull;

  @override
  Future<VendorDefinition> createVendor(CreateVendorInput input) async {
    final created = _vendor(rows.length + 1, input.name);
    rows.add(created);
    return created;
  }

  @override
  Future<VendorDefinition> updateVendor(UpdateVendorInput input) =>
      throw UnimplementedError();

  @override
  Future<void> deleteVendor(int id) async {}
}

/// The Master Data editor without a dialog around it: the same panel the
/// dialog shows, set into a narrow side panel. It has to lay out in the room it
/// is given, report through its callbacks rather than popping a route, and —
/// while read only — follow the record when it is saved somewhere else.
void main() {
  const materials = <MaterialDefinition>[
    MaterialDefinition(id: 1, name: 'Steel / MS', densityGCm3: 7.85),
  ];
  const parts = <SheetPart>[
    SheetPart(id: 7, name: 'Bracket blank', widthMm: 60, heightMm: 40),
  ];

  // A 4' x 8' sheet at 1.6 mm, sheared into four 300 mm strips, the first one
  // blanked — enough of a plan to fill every block of the controls column.
  const planned = PenPaperBaseline(
    sheetWidthInches: 48,
    sheetHeightInches: 96,
    sheetThicknessMm: 1.6,
    bands: [SheetCutGroup(sizeMm: 300, count: 4)],
    subCuts: {
      0: [SheetCutGroup(sizeMm: 40, count: 10)],
    },
    kerfMm: 3,
    edgeTrimMm: 5,
    materialName: 'Steel / MS',
  );

  Future<void> mount(
    WidgetTester tester, {
    PenPaperBaseline baseline = planned,
    bool readOnly = false,
    ValueChanged<PenPaperBaseline>? onSave,
    VoidCallback? onCancel,
    VoidCallback? onEdit,
    bool showHeader = true,
    String? alloy,
    String? grade,
    String? thickness,
    ValueChanged<String>? onThicknessChanged,
    VendorsProvider? vendors,
    String? dieLabel,
    double? linerSizeMm,
  }) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Widget app(Widget child) => vendors == null
        ? child
        : ChangeNotifierProvider<VendorsProvider>.value(
            value: vendors,
            child: child,
          );
    await tester.pumpWidget(
      app(
        MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                const Expanded(child: SizedBox()),
                SizedBox(
                  width: 520,
                  child: MasterDataPanel(
                    key: const ValueKey<String>('panel'),
                    alloy: alloy,
                    grade: grade,
                    thickness: thickness,
                    onThicknessChanged: onThicknessChanged,
                    dieLabel: dieLabel,
                    linerSizeMm: linerSizeMm,
                    // These tests are about a plan whose form was picked (the pick itself is
                    // tested on its own: 'no form is the form until one is picked').
                    baseline: baseline.copyWith(formChosen: true),
                    itemName: 'Alloy - 16A - MS Sheet',
                    pipelineName: 'Cut → Punch',
                    parts: parts,
                    materials: materials,
                    readOnly: readOnly,
                    embedded: true,
                    showHeader: showHeader,
                    onSave: onSave ?? (_) {},
                    onCancel: onCancel,
                    onEdit: onEdit,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('lays out in a 520 x 900 side panel on every step', (
    tester,
  ) async {
    await mount(tester, onCancel: () {});
    expect(tester.takeException(), isNull);
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(SheetDimensionFigure), findsOneWidget);
    expect(find.text('THE SHEET'), findsOneWidget);

    // The controls stack under the drawing, and scroll rather than overflow.
    await tester.drag(find.byType(ListView).first, const Offset(0, -2000));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Material data'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Input Raw Material'), findsOneWidget);

    // The step bar scrolls in a side panel; Review sits past its edge.
    await tester.ensureVisible(find.text('Review'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('AS IT WILL BE RECORDED'), findsOneWidget);
  });

  testWidgets('without a header or a cancel it is only the editor and Save', (
    tester,
  ) async {
    await mount(tester, showHeader: false);
    expect(tester.takeException(), isNull);
    expect(find.text('Master Data'), findsNothing);
    expect(find.byTooltip('Close'), findsNothing);
    expect(find.text('Cancel'), findsNothing);
    expect(find.text('Save Raw Sheet'), findsOneWidget);
  });

  testWidgets('Save and Cancel report instead of popping a route', (
    tester,
  ) async {
    PenPaperBaseline? saved;
    var cancelled = 0;
    await mount(
      tester,
      onSave: (value) => saved = value,
      onCancel: () => cancelled++,
    );

    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(cancelled, 1);
    await tester.tap(find.byTooltip('Close'));
    await tester.pump();
    expect(cancelled, 2);

    // Width is the first field, length the second.
    await tester.enterText(find.byType(TextField).at(0), '50');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save Raw Sheet'));
    await tester.pump();

    expect(saved, isNotNull);
    expect(saved!.sheetWidthInches, 50);
    expect(saved!.sheetHeightInches, 96);
    // The blank typing rows are not part of the record.
    expect(saved!.bands.every((group) => group.isComplete), isTrue);
    // The panel is still there — nothing was popped.
    expect(find.byKey(const ValueKey<String>('panel')), findsOneWidget);
  });

  testWidgets('read only, it follows the record when it is saved elsewhere', (
    tester,
  ) async {
    await mount(tester, readOnly: true);
    expect(find.text('48'), findsOneWidget);

    await mount(
      tester,
      readOnly: true,
      baseline: planned.copyWith(sheetWidthInches: 60),
    );
    expect(find.text('60'), findsOneWidget);
    expect(find.text('48'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('while editing, the working copy is kept', (tester) async {
    await mount(tester);
    await tester.enterText(find.byType(TextField).at(0), '50'); // the width
    await tester.pumpAndSettle();

    await mount(tester, baseline: planned.copyWith(sheetHeightInches: 120));
    // What was typed survives; the incoming record does not overwrite it.
    expect(find.text('50'), findsOneWidget);
    expect(find.text('120'), findsNothing);
  });

  // --- Material data follows the sheet plan ---------------------------------

  final following = planned.copyWith(materialFromPlan: true);

  Future<void> openStep(WidgetTester tester, String title) async {
    await tester.ensureVisible(find.text(title));
    await tester.pumpAndSettle();
    await tester.tap(find.text(title));
    await tester.pumpAndSettle();
  }

  String text(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(ValueKey<String>(key))).data ?? '';

  testWidgets('the input is the sheet, the output the part — not a guess', (
    tester,
  ) async {
    await mount(tester, baseline: following);
    await openStep(tester, 'Material data');

    expect(text(tester, 'material-input-name'), contains('Steel / MS'));
    // Length × width, as the fields are typed.
    expect(text(tester, 'material-input-name'), contains('48 × 96 in'));
    expect(text(tester, 'material-output-name'), 'Alloy - 16A - MS Sheet');
    expect(find.text('TYPE'), findsNothing);
    // Inside Material data: the form switcher above has a "Sheet" tile.
    expect(
      find.descendant(
        of: find.byType(PenPaperBaselineWidget),
        matching: find.text('Sheet'),
      ),
      findsNothing,
      reason: 'the old noun guess',
    );

    final sheets = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('material-input-sheets')),
        matching: find.byType(TextField),
      ),
    );
    expect(sheets.controller!.text, '1');
    final pieces = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('material-output-pieces')),
    );
    expect(pieces.controller!.text, '${planned.pieceCount}');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Save from the first step records the plan, not 100 kg in', (
    tester,
  ) async {
    PenPaperBaseline? saved;
    await mount(tester, baseline: following, onSave: (b) => saved = b);
    await tester.tap(find.text('Save Raw Sheet'));
    await tester.pump();

    final row = saved!.stageReconciliations.single;
    expect(row.inputSheets, 1);
    expect(row.outputPieces, planned.pieceCount);
    // Nothing weighed, nothing claimed: no density makes up a weight.
    expect(row.inputKg, 0);
    expect(row.scrapKg, 0);
    expect(row.outputLabel, 'Alloy - 16A - MS Sheet');
    expect(saved!.bands, isNotEmpty);
  });

  testWidgets('Material data: input beside output, weight over qty, boxes a '
      'number wide; the three losses under both', (tester) async {
    await mount(tester, baseline: following);
    await openStep(tester, 'Material data');

    expect(find.text('Input Raw Material'), findsOneWidget);
    expect(find.text('Output Product'), findsOneWidget);
    expect(find.text('MATERIAL'), findsNothing, reason: 'the title says it');
    expect(find.text('PART NAME'), findsOneWidget);

    for (final (weight, qty) in [
      ('material-input-kg', 'material-input-sheets'),
      ('material-output-kg', 'material-output-pieces'),
    ]) {
      final w = tester.getRect(find.byKey(ValueKey<String>(weight)));
      final q = tester.getRect(find.byKey(ValueKey<String>(qty)));
      expect(q.top, greaterThan(w.bottom), reason: '$qty under $weight');
      expect(q.left, closeTo(w.left, 1), reason: 'in one column');
      expect(w.width, lessThanOrEqualTo(150.5), reason: 'a number\'s width');
      expect(q.width, lessThanOrEqualTo(150.5));
    }
    final inKg = tester.getRect(
      find.byKey(const ValueKey<String>('material-input-kg')),
    );
    final outKg = tester.getRect(
      find.byKey(const ValueKey<String>('material-output-kg')),
    );
    expect(outKg.left, greaterThan(inKg.right), reason: 'output beside input');
    expect(outKg.top, closeTo(inKg.top, 30), reason: 'level with it');
    final lastQty = tester.getRect(
      find.byKey(const ValueKey<String>('material-output-pieces')),
    );

    final scrap = tester.getRect(find.text('Scrap'));
    final rejection = tester.getRect(find.text('Rejection'));
    final loss = tester.getRect(find.text('Weight loss'));
    expect(rejection.top, closeTo(scrap.top, 1));
    expect(loss.top, closeTo(scrap.top, 1));
    expect(
      scrap.top,
      greaterThan(lastQty.bottom),
      reason: 'the losses under both',
    );
    expect(
      scrap.left,
      lessThan(outKg.left),
      reason: 'across the width, from the left',
    );
    expect(rejection.left, greaterThan(scrap.right));
    expect(loss.left, greaterThan(rejection.right));
    // Each box under its own name.
    final scrapBox = tester.getRect(
      find.byKey(const ValueKey<String>('material-scrap-kg')),
    );
    expect(scrapBox.top, greaterThan(scrap.bottom));
    expect(scrapBox.left, lessThan(rejection.left));
    expect(tester.takeException(), isNull);
  });

  testWidgets('typed pieces are saved; Refill brings the plan back', (
    tester,
  ) async {
    PenPaperBaseline? saved;
    await mount(tester, baseline: following, onSave: (b) => saved = b);
    await openStep(tester, 'Material data');

    await tester.enterText(
      find.byKey(const ValueKey<String>('material-output-pieces')),
      '2900',
    );
    await tester.pumpAndSettle();
    expect(find.text('= 2900 Pc'), findsNothing);
    await tester.tap(find.text('Save Raw Sheet'));
    await tester.pump();
    expect(saved!.stageReconciliations.single.outputPieces, 2900);
    expect(saved!.materialFromPlan, isFalse);

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('material-refill')),
    );
    await tester.tap(find.byKey(const ValueKey<String>('material-refill')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save Raw Sheet'));
    await tester.pump();
    expect(saved!.stageReconciliations.single.outputPieces, planned.pieceCount);
    expect(saved!.materialFromPlan, isTrue);
  });

  testWidgets('Stage by Stage is kept, and keeps the sheet plan', (
    tester,
  ) async {
    PenPaperBaseline? saved;
    await mount(tester, baseline: following, onSave: (b) => saved = b);
    await openStep(tester, 'Material data');
    await tester.tap(find.text('Stage by Stage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save Raw Sheet'));
    await tester.pump();

    expect(saved!.isGranular, isTrue);
    expect(saved!.sheetWidthInches, 48);
    expect(saved!.bands, isNotEmpty, reason: 'used to be wiped to defaults');
  });

  testWidgets('Next beside Edit walks the steps: planning, material, review', (
    tester,
  ) async {
    await mount(tester, baseline: following, readOnly: true, onEdit: () {});
    final next = find.byKey(const ValueKey<String>('master-data-next'));
    expect(next, findsOneWidget);
    expect(find.text('THE SHEET'), findsOneWidget);

    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('Input Raw Material'), findsOneWidget);

    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('AS IT WILL BE RECORDED'), findsOneWidget);

    // The last step: Next is Save there (owner, 2026-12-04) — read only,
    // drawn off and saying why, not hidden.
    final button = tester.widget<AppButton>(next);
    expect(button.label, 'Save');
    expect(button.onPressed, isNull);
    expect(find.byTooltip('Read only — press Edit first'), findsOneWidget);
  });

  testWidgets('read only, the footer offers Edit and the notes are shut', (
    tester,
  ) async {
    var edits = 0;
    await mount(
      tester,
      baseline: following,
      readOnly: true,
      onEdit: () {
        edits++;
      },
    );
    expect(find.text('Save Raw Sheet'), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('master-data-edit')));
    expect(edits, 1);

    await openStep(tester, 'Material data');
    final notes = tester.widget<TextField>(
      find.descendant(
        of: find
            .byWidgetPredicate((w) => w is TextFormField, description: 'notes')
            .last,
        matching: find.byType(TextField),
      ),
    );
    expect(notes.enabled, isFalse);
  });

  testWidgets('Review states the plan and prints the same page', (
    tester,
  ) async {
    await mount(tester, baseline: following);
    await openStep(tester, 'Review');
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey<String>('raw-review-card')),
      findsOneWidget,
    );
    expect(find.text('Alloy - 16A - MS Sheet'), findsOneWidget);
    expect(find.text('${planned.pieceCount} pcs'), findsWidgets);
    expect(find.text('Steel / MS'), findsOneWidget, reason: 'the Alloy row');
    expect(find.text('Weights per sheet'.toUpperCase()), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('raw-review-print')),
      findsOneWidget,
    );
  });

  test('the printed review builds a PDF', () async {
    final sections = rawSheetReviewSections(
      baseline: following,
      partName: 'Dolly Patti',
      sheetLabel: 'Steel / MS · 48 × 96 in · 1.6 mm',
    );
    expect(sections.map((s) => s.title), isNot(contains('Weights per sheet')));
    final sheet = sections.firstWhere((s) => s.title == 'Sheet');
    // Only what was entered: this record names its alloy but no grade or
    // vendor, so neither gets a "Not set" line.
    expect(sheet.rows.map((r) => r.$1), contains('Alloy'));
    expect(sheet.rows.map((r) => r.$2), isNot(contains('Not set')));
    final bytes = await buildRawSheetReviewPdf(
      baseline: following,
      sections: sections,
      partName: 'Dolly Patti',
    );
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');
  });

  test('a coil\'s record is about the coil: no sheet, no zeros', () {
    // User, 2026-11-24: weights typed for a coil showed a SHEET heading, a
    // CUT PLAN saying nothing was planned and "In 0 × sheet".
    final coil = PenPaperBaseline.blank()
        .copyWith(
          materialName: 'Aluminium',
          lastForm: RawForm.coil,
          formChosen: true,
        )
        .withForm(
          RawForm.coil,
          const RawStockForm(
            widthNm: 45800000,
            grade: '3rd',
            // The coil's own material in and out (2026-12-11).
            reconciliation: PenPaperStageReconciliation(
              stageId: 'whole_pipeline',
              stageName: 'Raw material',
              inputKg: 100,
              outputKg: 90,
              scrapKg: 5,
              rejectionKg: 3,
              weightLossKg: 2,
            ),
          ),
        );
    final sections = rawSheetReviewSections(
      baseline: coil,
      partName: 'Dolly Patti',
      sheetLabel: 'Aluminium',
    );
    final titles = sections.map((s) => s.title).toList();
    expect(titles, isNot(contains('Sheet')));
    expect(titles, isNot(contains('Cut plan')));
    expect(titles, isNot(contains('Shearing plan')), reason: 'nothing sheared');
    expect(titles, contains('Coil'));
    final lines = [for (final s in sections) ...s.rows];
    final labels = lines.map((r) => r.$1).toList();
    expect(
      labels,
      isNot(contains('In')),
      reason: 'no count typed: no "0 × sheet"',
    );
    expect(
      labels,
      isNot(contains('Out')),
      reason: 'no pieces typed: no "0 Pc"',
    );
    expect(lines.map((r) => r.$2), isNot(contains('Not set')));
    expect(
      labels,
      containsAll(['Width', 'Alloy', 'Grade', 'Weight in', 'Weight out']),
    );
  });

  test(
    'a part with no raw sheet starts blank, and sample notes are not shown',
    () {
      final blank = PenPaperBaseline.blank();
      expect(blank.notes, isEmpty);
      expect(blank.stageReconciliations.single.inputKg, 0);
      final titles = rawSheetReviewSections(
        baseline: blank,
        partName: 'Dolly Patti',
        sheetLabel: '',
      ).map((s) => s.title).toList();
      expect(
        titles,
        isNot(contains('Material in and out')),
        reason: 'nothing typed',
      );
      // A record saved from the old sample still carries its note: not shown.
      final old = PenPaperBaseline.createDefault();
      final oldTitles = rawSheetReviewSections(
        baseline: old,
        partName: 'Dolly Patti',
        sheetLabel: '',
      ).map((s) => s.title);
      expect(oldTitles, isNot(contains('Notes')));
    },
  );

  test('a sheet with pieces planned calls it the shearing plan', () {
    final sections = rawSheetReviewSections(
      baseline: following,
      partName: 'Dolly Patti',
      sheetLabel: 'Steel / MS · 48 × 96 in · 1.6 mm',
    );
    final titles = sections.map((s) => s.title).toList();
    expect(titles, contains('Shearing plan'));
    expect(titles, isNot(contains('Cut plan')));
  });

  // --- alloy from the part, scrap from the balance, vendor -----------------

  testWidgets('the alloy is the part\'s: shown, not picked, and stamped', (
    tester,
  ) async {
    PenPaperBaseline? saved;
    await mount(tester, alloy: 'Brass', onSave: (b) => saved = b);
    expect(find.byKey(const ValueKey<String>('sheet-material')), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('sheet-alloy')),
        matching: find.text('Brass'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Save Raw Sheet'));
    await tester.pump();
    expect(saved!.materialName, 'Brass', reason: 'over the old Steel / MS');
  });

  testWidgets('scrap follows the balance, and offers it back once typed over', (
    tester,
  ) async {
    PenPaperBaseline? saved;
    await mount(tester, baseline: following, onSave: (b) => saved = b);
    await openStep(tester, 'Material data');

    Finder field(String key) => find.descendant(
      of: find.byKey(ValueKey<String>(key)),
      matching: find.byType(TextField),
    );
    String scrap() =>
        tester.widget<TextField>(field('material-scrap-kg')).controller!.text;

    await tester.enterText(field('material-input-kg'), '4');
    await tester.pump();
    await tester.enterText(field('material-output-kg'), '3');
    await tester.pump();
    expect(scrap(), '1.0', reason: '4 in − 3 out');

    await tester.ensureVisible(field('material-scrap-kg'));
    await tester.enterText(field('material-scrap-kg'), '0.5');
    await tester.pump();
    final use = find.byKey(
      const ValueKey<String>('material-scrap-use-balance'),
    );
    expect(use, findsOneWidget);
    expect(find.text('Use 1.0 kg'), findsOneWidget);

    // Typed over, a new weight leaves it alone…
    await tester.enterText(field('material-output-kg'), '2');
    await tester.pump();
    expect(scrap(), '0.5');

    // …until the balance is taken back.
    await tester.tap(use);
    await tester.pump();
    expect(scrap(), '2.0');
    expect(use, findsNothing);

    await tester.tap(find.text('Save Raw Sheet'));
    await tester.pump();
    final row = saved!.stageReconciliations.single;
    expect(row.scrapKg, 2);
    expect(saved!.materialFromPlan, isTrue, reason: 'a weight is not a count');
  });

  testWidgets('a vendor is picked from the master, or added to it', (
    tester,
  ) async {
    final repo = _Vendors();
    final vendors = VendorsProvider(repository: repo);
    await vendors.refresh();
    PenPaperBaseline? saved;
    await mount(tester, vendors: vendors, onSave: (b) => saved = b);

    await tester.tap(find.byKey(const ValueKey<String>('sheet-vendor')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tata Steel').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save Raw Sheet'));
    await tester.pump();
    expect(saved!.vendorId, 1);
    expect(saved!.vendorName, 'Tata Steel');

    await tester.tap(find.byKey(const ValueKey<String>('sheet-vendor')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Jindal');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add vendor "Jindal"'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save Raw Sheet'));
    await tester.pump();
    expect(saved!.vendorName, 'Jindal');
    expect(repo.rows.map((v) => v.name), contains('Jindal'));
  });

  testWidgets('an unloaded vendor list is fetched after the first frame', (
    tester,
  ) async {
    // Fetched from initState, the refresh notified mid-build and threw —
    // found by the end-to-end run, where the list starts empty.
    final vendors = VendorsProvider(repository: _Vendors());
    await mount(tester, vendors: vendors);
    expect(tester.takeException(), isNull);
    expect(vendors.vendors.map((v) => v.name), ['Tata Steel']);
  });

  group('the four forms', () {
    testWidgets(
      'Sheet, Strip, Coil and Roll sit side by side, the sheet dotted',
      (tester) async {
        await mount(tester);
        for (final form in RawForm.values) {
          expect(
            find.byKey(ValueKey<String>('raw-form-${form.name}')),
            findsOneWidget,
          );
        }
        // The plan above has a sheet and nothing else.
        expect(
          find.byKey(const ValueKey<String>('raw-form-dot-sheet')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('raw-form-dot-coil')),
          findsNothing,
        );
        expect(find.text('Sheet planning'), findsOneWidget);
      },
    );

    testWidgets('the sheet is quoted Width, then Length — and has no pitch', (
      tester,
    ) async {
      await mount(tester);
      // The labels are drawn in capitals.
      expect(find.text('HEIGHT'), findsNothing);
      final width = tester.getTopLeft(find.text('WIDTH').first).dx;
      final length = tester.getTopLeft(find.text('LENGTH').first).dx;
      expect(width, lessThan(length), reason: 'Width sits first again');
      expect(find.text('PITCH'), findsNothing);
      expect(find.byKey(const ValueKey<String>('sheet-kerf')), findsNothing);
      expect(find.text('EDGE TRIM'), findsOneWidget);
    });

    testWidgets('a strip, coil or roll is its own stock, animated once — '
        'never shown as cut from the sheet', (tester) async {
      await mount(tester);
      for (final form in [RawForm.strip, RawForm.coil, RawForm.roll]) {
        await tester.tap(find.byKey(ValueKey<String>('raw-form-${form.name}')));
        await tester.pump();
        expect(
          find.byKey(ValueKey<String>('band-animation-${form.name}')),
          findsOneWidget,
        );
        // Mid-way, then to rest: it plays once and stops.
        await tester.pump(const Duration(milliseconds: 700));
        expect(tester.hasRunningAnimations, isTrue);
        await tester.pumpAndSettle();
        expect(find.textContaining('From the sheet'), findsNothing);
        expect(find.byType(SheetDimensionFigure), findsNothing);
      }
      await tester.tap(
        find.byKey(const ValueKey<String>('band-animation-replay')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        tester.hasRunningAnimations,
        isTrue,
        reason: 'replay plays it again',
      );
      await tester.pumpAndSettle();
    });

    /// Scrolls the step until [key] is built and on screen: in a side panel
    /// the step is one tall list, and a list builds only what it shows.
    Future<void> reveal(WidgetTester tester, String key) async {
      await tester.scrollUntilVisible(
        find.byKey(ValueKey<String>(key)),
        150,
        scrollable: find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first,
      );
      await tester.pumpAndSettle();
    }

    // Feeders are machines in the default Feeders group (owner, 2026-12-02:
    // "show machines from the feeder [group] and let the user select it
    // there"). The press is a machine too, and is not a feeder.
    const feeders = [
      MachineSheetDraft(
        machineId: '7',
        assetId: 'F-1',
        name: 'Servo feeder',
        machineMake: 'Kaiser',
      ),
      MachineSheetDraft(
        machineId: '8',
        assetId: 'F-2',
        name: 'Air feeder',
        machineMake: 'Vasant',
      ),
    ];
    const press = MachineSheetDraft(
      machineId: '1',
      assetId: 'PP-1',
      name: 'Power press',
    );

    testWidgets('a coil or roll picks its FEEDER from the Feeders group; a '
        'sheet or strip has none', (tester) async {
      AppFlowHooks.machineSheetSuggestions = (context) async =>
          const MachineSheetSuggestions(machines: [press], feeders: feeders);
      addTearDown(() => AppFlowHooks.machineSheetSuggestions = null);
      PenPaperBaseline? saved;
      await mount(tester, onSave: (b) => saved = b);

      for (final form in [RawForm.sheet, RawForm.strip]) {
        await tester.tap(find.byKey(ValueKey<String>('raw-form-${form.name}')));
        await tester.pumpAndSettle();
        expect(find.text('FEEDER'), findsNothing, reason: form.label);
      }
      await tester.tap(find.byKey(const ValueKey<String>('raw-form-roll')));
      await tester.pumpAndSettle();
      await reveal(tester, 'roll-feeder');
      expect(find.text('FEEDER'), findsOneWidget, reason: 'a roll is fed');

      await tester.tap(find.byKey(const ValueKey<String>('raw-form-coil')));
      await tester.pumpAndSettle();
      await reveal(tester, 'coil-feeder');
      expect(find.text('FEEDER'), findsOneWidget);
      // In Operation, above the pitch.
      await reveal(tester, 'coil-pitch');
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('coil-feeder'))).dy,
        lessThan(
          tester.getTopLeft(find.byKey(const ValueKey('coil-pitch'))).dy,
        ),
      );

      // The Feeders group's machines are offered — and only those.
      await tester.tap(find.byKey(const ValueKey('coil-feeder')));
      await tester.pumpAndSettle();
      expect(find.text('F-2 · Air feeder (Vasant)'), findsWidgets);
      expect(
        find.textContaining('PP-1'),
        findsNothing,
        reason: 'a press is not a feeder',
      );
      await tester.tap(find.text('F-1 · Servo feeder (Kaiser)').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Save Raw Sheet'));
      await tester.pump();
      final coil = saved!.formOf(RawForm.coil);
      expect(coil.feederMachineId, '7');
      expect(coil.feederName, 'F-1 · Servo feeder');
      expect(coil.feederMake, 'Kaiser', reason: "the feeder's own make");
      expect(saved!.formOf(RawForm.roll).feederMachineId, isNull);
      // Kept through the record.
      final back = PenPaperBaseline.fromJson(
        saved!.toJson(),
      ).formOf(RawForm.coil);
      expect(back.feederMachineId, '7');
      expect(back.feederName, 'F-1 · Servo feeder');
      expect(tester.takeException(), isNull);
    });

    testWidgets('no feeders yet, or read only: drawn, and saying why', (
      tester,
    ) async {
      AppFlowHooks.machineSheetSuggestions = (context) async =>
          const MachineSheetSuggestions(machines: [press]);
      addTearDown(() => AppFlowHooks.machineSheetSuggestions = null);
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey<String>('raw-form-coil')));
      await tester.pumpAndSettle();
      await reveal(tester, 'coil-feeder');
      expect(find.text('FEEDER'), findsOneWidget);
      expect(
        find.byTooltip(
          'No feeders yet — add a machine to the Feeders group on the Machines screen',
        ),
        findsOneWidget,
      );

      AppFlowHooks.machineSheetSuggestions = (context) async =>
          const MachineSheetSuggestions(feeders: feeders);
      await mount(tester, readOnly: true, onEdit: () {});
      await tester.tap(find.byKey(const ValueKey<String>('raw-form-coil')));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Press Edit to change the feeder'), findsOneWidget);
    });

    test('the review names a coil\'s feeder; a strip has none to name', () {
      final plan = PenPaperBaseline.blank()
          .copyWith(lastForm: RawForm.coil, formChosen: true)
          .withForm(
            RawForm.coil,
            const RawStockForm(
              widthNm: 250000000,
              feederMachineId: '7',
              feederName: 'F-1 · Servo feeder',
              feederMake: 'Kaiser',
            ),
          )
          .withForm(
            RawForm.strip,
            const RawStockForm(widthNm: 40000000, feederMake: 'Kaiser'),
          );
      final sections = rawSheetReviewSections(
        baseline: plan,
        partName: 'Patti',
        sheetLabel: '',
      );
      final coil = sections.firstWhere((s) => s.title == 'Coil');
      expect(coil.rows, contains(('Feeder', 'F-1 · Servo feeder')));
      expect(coil.rows, contains(('Feeder make', 'Kaiser')));
      final strip = sections.firstWhere((s) => s.title == 'Strip');
      expect(strip.rows.map((r) => r.$1), isNot(contains('Feeder')));
      expect(strip.rows.map((r) => r.$1), isNot(contains('Feeder make')));
    });

    testWidgets('a coil is laid out like the sheet: width, an undefined '
        'length, the thickness, and an operation', (tester) async {
      PenPaperBaseline? saved;
      await mount(
        tester,
        baseline: planned.copyWith(plannedPartId: 7),
        onSave: (b) => saved = b,
        alloy: 'Brass',
      );
      await tester.tap(find.byKey(const ValueKey<String>('raw-form-coil')));
      await tester.pumpAndSettle();
      expect(find.text('Coil planning'), findsOneWidget);

      await reveal(tester, 'coil-width');
      expect(
        find.byKey(const ValueKey<String>('coil-length-undefined')),
        findsOneWidget,
      );
      expect(find.text('Undefined'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('raw-thickness')),
        findsOneWidget,
      );
      // No edge trim and no parts across on a band.
      expect(find.text('EDGE TRIM'), findsNothing);
      expect(find.text('ACROSS'), findsNothing);
      expect(find.byKey(const ValueKey<String>('coil-trim')), findsNothing);
      expect(find.byKey(const ValueKey<String>('coil-lanes')), findsNothing);

      await tester.enterText(
        find.byKey(const ValueKey<String>('coil-width')),
        '250',
      );
      await reveal(tester, 'coil-pitch');
      expect(find.text('OPERATION'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey<String>('coil-pitch')),
        '3',
      );
      await reveal(tester, 'coil-yield');
      expect(find.text('One part every 3 mm of coil.'), findsOneWidget);

      // The day the length is known, it is a count.
      await reveal(tester, 'coil-length');
      await tester.tap(find.byKey(const ValueKey<String>('coil-length')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Known length'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey<String>('coil-length-value')),
        '2000',
      );
      await reveal(tester, 'coil-yield');
      expect(
        find.text('≈ 666 parts from 2000 mm of coil — one every 3 mm.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Save Raw Sheet'));
      await tester.pump();
      final coil = saved!.formOf(RawForm.coil);
      expect(coil.widthNm, 250 * 1000000);
      expect(coil.lengthNm, 2000 * 1000000);
      expect(coil.pitchNm, 3 * 1000000);
      expect(coil.thicknessNm, 1600000, reason: 'the part’s, stamped on');
      expect(saved!.lastForm, RawForm.coil);
      // The sheet is untouched, and has no pitch any more.
      expect(saved!.sheetWidthInches, 48);
      expect(saved!.kerfMm, 0);
    });

    testWidgets('back to Undefined clears the length', (tester) async {
      PenPaperBaseline? saved;
      await mount(
        tester,
        baseline: planned
            .withForm(
              RawForm.strip,
              const RawStockForm(
                widthNm: 40 * 1000000,
                lengthNm: 900 * 1000000,
              ),
            )
            .copyWith(lastForm: RawForm.strip),
        onSave: (b) => saved = b,
      );
      await reveal(tester, 'strip-length');
      expect(
        find.byKey(const ValueKey<String>('strip-length-value')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey<String>('strip-length')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Undefined').last);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('strip-length-undefined')),
        findsOneWidget,
      );
      await tester.tap(find.text('Save Raw Sheet'));
      await tester.pump();
      expect(saved!.formOf(RawForm.strip).lengthNm, isNull);
    });

    testWidgets('the animation carries the measures as typed', (tester) async {
      await mount(
        tester,
        thickness: '1.6 mm',
        baseline: planned
            .withForm(
              RawForm.coil,
              const RawStockForm(widthNm: 250 * 1000000, pitchNm: 45 * 1000000),
            )
            .copyWith(lastForm: RawForm.coil),
      );
      BandFormPainter painter() =>
          tester
                  .widget<CustomPaint>(
                    find
                        .descendant(
                          of: find.byKey(
                            const ValueKey<String>('band-animation-coil'),
                          ),
                          matching: find.byType(CustomPaint),
                        )
                        .last,
                  )
                  .painter!
              as BandFormPainter;
      expect(painter().widthLabel, '250 mm');
      expect(painter().thicknessLabel, '1.6 mm');
      expect(painter().pitchLabel, '45 mm');
      expect(painter().lengthMm, isNull, reason: 'undefined');

      await reveal(tester, 'coil-width');
      await tester.enterText(
        find.byKey(const ValueKey<String>('coil-width')),
        '300',
      );
      await tester.pump();
      expect(painter().widthLabel, '300 mm', reason: 'follows the typing');
      expect(painter().t, 1, reason: 'without playing again');
    });

    testWidgets('every form has the operation, with the part’s alloy and '
        'grade read-only', (tester) async {
      PenPaperBaseline? saved;
      await mount(
        tester,
        alloy: 'Brass',
        grade: 'A',
        onSave: (b) => saved = b,
        baseline: planned.withForm(
          RawForm.roll,
          const RawStockForm(widthNm: 100 * 1000000, grade: 'Old'),
        ),
      );
      for (final form in RawForm.values) {
        await tester.tap(find.byKey(ValueKey<String>('raw-form-${form.name}')));
        await tester.pumpAndSettle();
        await reveal(tester, 'part-grade');
        expect(find.text('OPERATION'), findsOneWidget, reason: form.label);
        expect(
          find.byKey(const ValueKey<String>('sheet-part')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('sheet-alloy')),
            matching: find.text('Brass'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('part-grade')),
            matching: find.text('A'),
          ),
          findsOneWidget,
        );
        // Read-only: no grade picker of the panel's own.
        expect(
          find.byKey(ValueKey<String>('${form.name}-grade')),
          findsNothing,
        );
      }
      await tester.tap(find.text('Save Raw Sheet'));
      await tester.pump();
      expect(saved!.materialGrade, 'A');
      expect(saved!.formOf(RawForm.roll).grade, 'A');
    });

    testWidgets('a part with no grade says where to give it one', (
      tester,
    ) async {
      await mount(tester, alloy: 'Brass', grade: '');
      await reveal(tester, 'part-grade');
      expect(
        find.text('Not set — add a Grade column in Properties'),
        findsOneWidget,
      );
    });

    testWidgets('the thickness is the part’s: it opens on it, follows it, '
        'and sends back what is typed', (tester) async {
      final sent = <String>[];
      await mount(tester, thickness: '1.2 mm', onThicknessChanged: sent.add);
      final field = find.descendant(
        of: find.byKey(const ValueKey<String>('raw-thickness')),
        matching: find.byType(TextField),
      );
      expect(tester.widget<TextField>(field).controller!.text, '1.2');

      // Changed in the Thickness column: the panel follows.
      await mount(tester, thickness: '18 Gauge', onThicknessChanged: sent.add);
      expect(tester.widget<TextField>(field).controller!.text, '18');
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('raw-thickness')),
          matching: find.text('ga'),
        ),
        findsOneWidget,
      );

      // Typed here: the Thickness column is told, in its own words.
      await tester.enterText(field, '20');
      await tester.pump();
      expect(sent.last, '20 Gauge');

      await mount(tester, thickness: 'thick', onThicknessChanged: sent.add);
      expect(
        find.text('“thick” in the Thickness column is not a measurement.'),
        findsNothing,
        reason: 'not while the field is being typed in',
      );
    });

    group('strip cut at the die\'s liner (owner, 2026-12-04)', () {
      Future<void> typeWidth(WidgetTester tester, String mm) async {
        await tester.enterText(
          find.descendant(
            of: find.byKey(const ValueKey<String>('sheet-width')),
            matching: find.byType(TextField),
          ),
          mm,
        );
        await tester.pump();
      }

      String text(String key) => tester_text(find.byKey(ValueKey<String>(key)));

      testWidgets(
        '1000 mm ÷ 120 mm liner: 8 strips, 40 mm edge trim, 20 a side',
        (tester) async {
          await mount(
            tester,
            baseline: planned.copyWith(faceUnit: 'mm', sheetWidthInches: 0),
            dieLabel: 'D1',
            linerSizeMm: 120,
          );
          await tester.tap(find.byKey(const ValueKey('raw-form-sheet')));
          await tester.pumpAndSettle();
          await typeWidth(tester, '1000');

          expect(find.byKey(const ValueKey('strip-cut')), findsOneWidget);
          expect(
            text('strip-cut-sum'),
            '1000 mm ÷ 120 mm liner (die D1) = 8.33',
          );
          expect(text('strip-cut-strips'), '8');
          expect(text('strip-cut-trim'), '40 mm');
          expect(text('strip-cut-side'), '20 mm');
          expect(find.textContaining('4.0% of the sheet'), findsOneWidget);

          // The edge trim is the liner's, not typed: 20 a side, left & right.
          final trim = tester.widget<TextField>(
            find.byKey(const ValueKey<String>('sheet-trim')),
          );
          expect(trim.readOnly, isTrue);
          expect(trim.controller!.text, '20');

          // Another width, another cut.
          await typeWidth(tester, '960');
          expect(text('strip-cut-strips'), '8');
          expect(text('strip-cut-trim'), '0 mm');
        },
      );

      testWidgets(
        'a STRIP is cut at the liner by its own width: Patti No. 1, '
        '87 mm strip on an 87 mm liner, is 1 strip and no edge trim',
        (tester) async {
          // Owner, 2026-12-04: "for action dolly patti 1, edit the edge trim
          // … and give that maths there" — a strip showed no STRIP CUT.
          await mount(
            tester,
            baseline: PenPaperBaseline.blank()
                .copyWith(lastForm: RawForm.strip, formChosen: true)
                .withForm(
                  RawForm.strip,
                  const RawStockForm(widthNm: 87000000, widthUnit: 'mm'),
                ),
            dieLabel: 'CDADPM23G1SFH1',
            linerSizeMm: 87,
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('strip-cut')), findsOneWidget);
          expect(
            text('strip-cut-sum'),
            '87 mm ÷ 87 mm liner (die CDADPM23G1SFH1) = 1',
          );
          expect(text('strip-cut-strips'), '1');
          expect(text('strip-cut-trim'), '0 mm');
          expect(text('strip-cut-side'), '0 mm');

          // A wider strip: the rest is edge trim, half a side.
          await tester.enterText(
            find.descendant(
              of: find.byKey(const ValueKey<String>('strip-width')),
              matching: find.byType(TextField),
            ),
            '100',
          );
          await tester.pump();
          expect(text('strip-cut-strips'), '1');
          expect(text('strip-cut-trim'), '13 mm');
          expect(text('strip-cut-side'), '6.5 mm');
          expect(find.textContaining('13.0% of the strip'), findsOneWidget);
        },
      );

      testWidgets('Material data counts the edge trim as part of the scrap', (
        tester,
      ) async {
        await mount(
          tester,
          baseline: planned.copyWith(faceUnit: 'mm', sheetWidthInches: 0),
          dieLabel: 'D1',
          linerSizeMm: 120,
        );
        await tester.tap(find.byKey(const ValueKey('raw-form-sheet')));
        await tester.pumpAndSettle();
        await typeWidth(tester, '1000');
        await openStep(tester, 'Material data');
        await tester.enterText(
          find.descendant(
            of: find.byKey(const ValueKey<String>('material-input-kg')),
            matching: find.byType(TextField),
          ),
          '50',
        );
        await tester.pump();
        expect(
          text('material-edge-trim'),
          startsWith(
            'Edge trim takes 4.0% of the sheet: ≈ 2.0 kg of the 50.0 kg in, '
            'part of the scrap',
          ),
        );
      });

      testWidgets('Alloy and Grade sit on one row, the strip cut under them', (
        tester,
      ) async {
        await mount(
          tester,
          alloy: 'MS',
          grade: 'CRCA',
          dieLabel: 'D1',
          linerSizeMm: 120,
        );
        await tester.tap(find.byKey(const ValueKey('raw-form-sheet')));
        await tester.pumpAndSettle();
        final alloy = tester.getRect(find.byKey(const ValueKey('sheet-alloy')));
        final grade = tester.getRect(find.byKey(const ValueKey('part-grade')));
        expect(grade.top, alloy.top, reason: 'one row');
        expect(grade.left, greaterThan(alloy.right));
        final cut = tester.getRect(find.byKey(const ValueKey('strip-cut')));
        expect(cut.top, greaterThan(alloy.bottom), reason: 'below them');
      });

      testWidgets(
        'a die with no liner size says so; the edge trim stays typed',
        (tester) async {
          await mount(tester, dieLabel: 'D1');
          await tester.tap(find.byKey(const ValueKey('raw-form-sheet')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('strip-cut-no-liner')),
            findsOneWidget,
          );
          final trim = tester.widget<TextField>(
            find.byKey(const ValueKey<String>('sheet-trim')),
          );
          expect(trim.readOnly, isFalse);
        },
      );
    });

    testWidgets('the Width is typed on every form — a die no longer fills it', (
      tester,
    ) async {
      await mount(tester);
      for (final form in RawForm.values) {
        await tester.tap(find.byKey(ValueKey<String>('raw-form-${form.name}')));
        await tester.pumpAndSettle();
        final key = form.isBand ? '${form.name}-width' : 'sheet-width';
        final field = tester.widget<TextField>(
          find.descendant(
            of: find.byKey(ValueKey<String>(key)),
            matching: find.byType(TextField),
          ),
        );
        expect(field.readOnly, isFalse, reason: form.label);
      }
      expect(
        find.byKey(const ValueKey<String>('raw-width-from-die')),
        findsNothing,
      );
    });

    testWidgets('a Thickness cell that is not a measurement says so', (
      tester,
    ) async {
      await mount(tester, thickness: 'thick');
      expect(
        find.text('“thick” in the Thickness column is not a measurement.'),
        findsOneWidget,
      );
    });

    testWidgets(
      'a vendor and grade on the coil are the coil\'s, not the sheet\'s',
      (tester) async {
        final vendors = VendorsProvider(repository: _Vendors());
        await vendors.refresh();
        PenPaperBaseline? saved;
        await mount(
          tester,
          vendors: vendors,
          baseline: planned.copyWith(materialGrade: 'First'),
          onSave: (b) => saved = b,
        );
        await tester.tap(find.byKey(const ValueKey<String>('raw-form-coil')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey<String>('coil-vendor')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Tata Steel').last);
        await tester.pumpAndSettle();
        // Below the sheet-to-coil picture, so scrolled to first.
        await tester.ensureVisible(
          find.byKey(const ValueKey<String>('coil-grade')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('coil-grade')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Third grade').last);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Save Raw Sheet'));
        await tester.pump();
        expect(saved!.formOf(RawForm.coil).vendorName, 'Tata Steel');
        expect(saved!.formOf(RawForm.coil).grade, 'Third');
        expect(saved!.vendorId, isNull, reason: 'the sheet has no vendor yet');
        expect(saved!.materialGrade, 'First');
      },
    );

    testWidgets('it reopens on the form last worked on, and Review lists it', (
      tester,
    ) async {
      await mount(
        tester,
        baseline: planned
            .withForm(
              RawForm.roll,
              const RawStockForm(widthNm: 100 * 1000000, grade: 'Second'),
            )
            .copyWith(lastForm: RawForm.roll),
      );
      expect(find.text('Roll planning'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('roll-width')), findsOneWidget);

      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
      expect(find.text('Roll'), findsWidgets);
      expect(find.text('Second grade'), findsOneWidget);
    });

    // Owner, 2026-12-11: "while entering different raw material data for coil
    // or sheet … material in/out will also be different, don't count same
    // material data". Supersedes 2026-11-04's one record for every form.
    testWidgets('material in and out is each form\'s own', (tester) async {
      PenPaperBaseline? saved;
      await mount(tester, onSave: (b) => saved = b);

      Future<void> openMaterial(String form) async {
        await tester.tap(find.byKey(ValueKey<String>('raw-form-$form')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Material data'));
        await tester.pumpAndSettle();
      }

      double shownWeightIn() {
        final field = tester.widget<TextField>(
          find.descendant(
            of: find.byKey(const ValueKey<String>('material-input-kg')),
            matching: find.byType(TextField),
          ),
        );
        return double.tryParse(field.controller!.text) ?? 0;
      }

      await openMaterial('coil');
      expect(find.text('coils'), findsOneWidget);
      expect(find.text('Stage by Stage'), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey<String>('material-input-kg')),
        '120',
      );
      await tester.pumpAndSettle();

      // Not the roll's: its own is still empty, and takes its own figure.
      await openMaterial('roll');
      expect(shownWeightIn(), 0, reason: 'the coil\'s 120 is not the roll\'s');
      await tester.enterText(
        find.byKey(const ValueKey<String>('material-input-kg')),
        '45',
      );
      await tester.pumpAndSettle();

      // Back on the coil, its own figure is still there.
      await openMaterial('coil');
      expect(shownWeightIn(), 120);

      await tester.tap(find.byKey(const ValueKey<String>('master-data-next')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save Raw Sheet'));
      await tester.pump();
      expect(saved!.formOf(RawForm.coil).reconciliation.inputKg, 120);
      expect(saved!.formOf(RawForm.roll).reconciliation.inputKg, 45);
      expect(
        saved!.stageReconciliations.firstOrNull?.inputKg ?? 0,
        0,
        reason: 'nothing typed for the sheet',
      );
      expect(saved!.toJson()['inOutPerForm'], isTrue);
      expect(saved!.totalInputKg, 120, reason: 'the form the record is for');
    });

    test('the review gives each form its own in and out', () {
      PenPaperStageReconciliation row(double kg) => PenPaperStageReconciliation(
        stageId: 'raw',
        stageName: 'Raw',
        inputKg: kg,
        outputKg: kg - 1,
      );
      final plan = PenPaperBaseline.blank()
          .copyWith(lastForm: RawForm.coil, formChosen: true)
          .withForm(
            RawForm.coil,
            RawStockForm(widthNm: 10 * 1000000, reconciliation: row(40)),
          )
          .withForm(
            RawForm.roll,
            RawStockForm(widthNm: 12 * 1000000, reconciliation: row(23)),
          );
      final sections = rawSheetReviewSections(
        baseline: plan,
        partName: 'Patti',
        sheetLabel: '',
      );
      final byTitle = {for (final s in sections) s.title: s.rows};
      expect(byTitle['Coil in and out'], contains(('Weight in', '40.0 kg')));
      expect(byTitle['Roll in and out'], contains(('Weight in', '23.0 kg')));
      expect(byTitle.containsKey('Material in and out'), isFalse);

      // One form's figures need no name on them.
      final one = rawSheetReviewSections(
        baseline: plan.withForm(RawForm.roll, RawStockForm.empty),
        partName: 'Patti',
        sheetLabel: '',
      );
      expect(
        one.map((s) => s.title),
        contains('Material in and out'),
      );
    });

    group('a plan saved while material in and out was one record', () {
      const typed = PenPaperStageReconciliation(
        stageId: 'raw',
        stageName: 'Raw',
        inputKg: 50,
        outputKg: 48,
      );
      Map<String, dynamic> band([double? kg]) =>
          const RawStockForm(widthNm: 10 * 1000000)
              .copyWith(
                reconciliation: kg == null
                    ? PenPaperStageReconciliation.empty
                    : PenPaperStageReconciliation(
                        stageId: 'raw',
                        stageName: 'Raw',
                        inputKg: kg,
                        outputKg: kg - 1,
                      ),
              )
              .toJson();

      test('typed for a roll with no sheet planned: they are the roll\'s', () {
        final plan = PenPaperBaseline.fromJson({
          'stageReconciliations': [typed.toJson()],
          'lastForm': 'roll',
          'forms': {'roll': band()},
        });
        expect(plan.formOf(RawForm.roll).reconciliation.inputKg, 50);
        expect(plan.stageReconciliations.first.inputKg, 0);
        // Saved again, it is not moved a second time.
        final again = PenPaperBaseline.fromJson(plan.toJson());
        expect(again.formOf(RawForm.roll).reconciliation.inputKg, 50);
        expect(again.stageReconciliations.first.inputKg, 0);
      });

      test('with a sheet planned too, nobody knows whose: they stay', () {
        final plan = PenPaperBaseline.fromJson({
          'sheetWidthInches': 48.0,
          'sheetHeightInches': 14.0,
          'stageReconciliations': [typed.toJson()],
          'lastForm': 'roll',
          'forms': {'roll': band()},
        });
        expect(plan.stageReconciliations.first.inputKg, 50);
        expect(plan.formOf(RawForm.roll).reconciliation.inputKg, 0);
      });

      test('a form that already has its own keeps it, and the sheet its', () {
        final plan = PenPaperBaseline.fromJson({
          'stageReconciliations': [typed.toJson()],
          'lastForm': 'roll',
          'forms': {'roll': band(23), 'coil': band(40)},
        });
        expect(plan.stageReconciliations.first.inputKg, 50);
        expect(plan.formOf(RawForm.roll).reconciliation.inputKg, 23);
        expect(plan.formOf(RawForm.coil).reconciliation.inputKg, 40);
      });

      test('figures the cut plan filled in are the sheet\'s: not moved', () {
        final plan = PenPaperBaseline.fromJson({
          'stageReconciliations': [typed.toJson()],
          'materialFromPlan': true,
          'lastForm': 'roll',
          'forms': {'roll': band()},
        });
        expect(plan.stageReconciliations.first.inputKg, 50);
        expect(plan.formOf(RawForm.roll).reconciliation.inputKg, 0);
      });

      test('a plan saved since is read as it was written', () {
        final plan = PenPaperBaseline.fromJson({
          'inOutPerForm': true,
          'stageReconciliations': [typed.toJson()],
          'lastForm': 'roll',
          'forms': {'roll': band()},
        });
        expect(plan.stageReconciliations.first.inputKg, 50);
        expect(plan.formOf(RawForm.roll).reconciliation.inputKg, 0);
      });

      test('stage by stage: nothing is moved, nothing is cleared', () {
        final plan = PenPaperBaseline.fromJson({
          'isGranular': true,
          'stageReconciliations': [typed.toJson()],
          'lastForm': 'roll',
          'forms': {'roll': band()},
        });
        expect(plan.stageReconciliations.first.inputKg, 50);
        expect(plan.formOf(RawForm.roll).reconciliation.inputKg, 0);
      });
    });
  });

  // Owner, 2026-11-25: with the die's Liner Size filling Width, the Sheet the
  // panel opened on "takes the saving and review shows sheet as the form even
  // if user wants other forms". No form is the form until one is picked.
  // Owner, 2026-11-30: from picking the form to Save Raw Sheet on the
  // keyboard — in each field Enter keeps it, a second Enter goes on.
  group('Enter through the raw sheet', () {
    /// The key of the field holding the cursor, among [keys].
    String? focused(List<String> keys) {
      final context = FocusManager.instance.primaryFocus?.context;
      if (context == null) return null;
      String? hit;
      void check(Element e) {
        final k = e.widget.key;
        if (hit == null && k is ValueKey<String> && keys.contains(k.value)) {
          hit = k.value;
        }
      }

      check(context as Element);
      context.visitAncestorElements((e) {
        check(e);
        return hit == null;
      });
      return hit;
    }

    Future<void> enter(WidgetTester tester) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump();
    }

    const planning = [
      'sheet-width',
      'sheet-length',
      'raw-thickness',
      'sheet-trim',
    ];
    const material = [
      'material-input-kg',
      'material-input-sheets',
      'material-output-kg',
      'material-output-pieces',
      'material-scrap-kg',
      'material-rejection-pct',
      'material-weight-loss-kg',
    ];

    testWidgets('form picked → Width; Enter keeps, Enter again goes on, to '
        'Material data, to Review, and Enter there saves', (tester) async {
      PenPaperBaseline? saved;
      await mount(tester, onSave: (b) => saved = b);
      await tester.tap(find.byKey(const ValueKey<String>('raw-form-sheet')));
      await tester.pump();
      await tester.pump();
      expect(
        focused(planning),
        'sheet-width',
        reason: 'the cursor goes down to Width',
      );

      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('sheet-width')),
          matching: find.byType(TextField),
        ),
        '40',
      );
      await enter(tester);
      expect(
        focused(planning),
        'sheet-width',
        reason: 'the first Enter keeps it',
      );
      await enter(tester);
      expect(focused(planning), 'sheet-length', reason: 'the second goes on');
      await enter(tester);
      await enter(tester);
      expect(focused(planning), 'raw-thickness');
      await enter(tester);
      await enter(tester);
      expect(focused(planning), 'sheet-trim');
      await enter(tester);
      await enter(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Material data'), findsWidgets);
      expect(
        focused(material),
        'material-input-kg',
        reason: 'on to Material data',
      );

      // Input weight, qty, output weight, output qty, scrap — rejection and
      // weight loss are not ticked, so not stopped at.
      for (final next in [
        'material-input-sheets',
        'material-output-kg',
        'material-output-pieces',
        'material-scrap-kg',
      ]) {
        await enter(tester);
        await enter(tester);
        expect(focused(material), next);
      }
      await enter(tester);
      await enter(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.text('AS IT WILL BE RECORDED'),
        findsOneWidget,
        reason: 'Review',
      );
      expect(saved, isNull);
      await enter(tester);
      expect(saved, isNotNull, reason: 'Enter on Review is Save Raw Sheet');
      expect(saved!.sheetWidthInches * 25.4, closeTo(40 * 25.4, 1e-6));
      expect(tester.takeException(), isNull);
    });

    testWidgets('typing between the two Enters starts the pair again', (
      tester,
    ) async {
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey<String>('raw-form-sheet')));
      await tester.pump();
      await tester.pump();
      await enter(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit5);
      await tester.pump();
      await enter(tester);
      expect(focused(planning), 'sheet-width', reason: 'kept, not moved on');
      await enter(tester);
      expect(focused(planning), 'sheet-length');
    });

    testWidgets('a coil: Width, Thickness (Length undefined), Feeder — '
        'Enter opens its list, a pick and Enter go on — then Pitch', (
      tester,
    ) async {
      AppFlowHooks.machineSheetSuggestions = (context) async =>
          const MachineSheetSuggestions(
            feeders: [
              MachineSheetDraft(
                machineId: '7',
                assetId: 'F-1',
                name: 'Servo feeder',
                machineMake: 'Kaiser',
              ),
            ],
          );
      addTearDown(() => AppFlowHooks.machineSheetSuggestions = null);
      PenPaperBaseline? saved;
      await mount(tester, onSave: (b) => saved = b);
      await tester.tap(find.byKey(const ValueKey<String>('raw-form-coil')));
      await tester.pumpAndSettle();
      const coil = [
        'coil-width',
        'coil-length-value',
        'raw-thickness',
        'coil-feeder',
        'coil-pitch',
      ];
      expect(focused(coil), 'coil-width');
      await enter(tester);
      await enter(tester);
      expect(
        focused(coil),
        'raw-thickness',
        reason: 'an undefined length is passed over',
      );
      await enter(tester);
      await enter(tester);
      expect(focused(coil), 'coil-feeder');

      await tester.sendKeyEvent(LogicalKeyboardKey.enter); // opens its list
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter); // picks F-1
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter); // and goes on
      await tester.pumpAndSettle();
      expect(focused(coil), 'coil-pitch');

      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('coil-pitch')),
          matching: find.byType(TextField),
        ),
        '3',
      );
      await enter(tester);
      await enter(tester);
      await tester.pumpAndSettle();
      expect(find.text('Material data'), findsWidgets);
      await tester.tap(find.text('Save Raw Sheet'));
      await tester.pump();
      expect(saved!.formOf(RawForm.coil).feederMachineId, '7');
      expect(saved!.formOf(RawForm.coil).feederMake, 'Kaiser');
      expect(saved!.formOf(RawForm.coil).pitchNm, 3 * 1000000);
      // The list's search takes the cursor on a desktop, as in the app.
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    test('scrap is recorded by default; rejection and weight loss are not', () {
      const row = PenPaperStageReconciliation(stageId: 's', stageName: 'S');
      expect(row.recordScrap, isTrue);
      expect(row.recordRejection, isFalse);
      expect(row.recordWeightLoss, isFalse);
    });
  });

  group('no form is the form until one is picked', () {
    Future<List<PenPaperBaseline>> fresh(
      WidgetTester tester, {
      PenPaperBaseline baseline = const PenPaperBaseline(),
    }) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final saved = <PenPaperBaseline>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                const Expanded(child: SizedBox()),
                SizedBox(
                  width: 520,
                  child: MasterDataPanel(
                    // Beside the sheet, as the item sheet mounts it.
                    embedded: true,
                    baseline: baseline,
                    itemName: 'Patti No. 1',
                    onSave: saved.add,
                    onCancel: () {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return saved;
    }

    AppButton button(WidgetTester tester, String key) =>
        tester.widget<AppButton>(find.byKey(ValueKey<String>(key)));

    testWidgets('on Review, Next is Save and saves the plan', (tester) async {
      // Owner, 2026-12-04: "in review make the next button to be save so
      // that it saves the changes also".
      PenPaperBaseline? saved;
      await mount(
        tester,
        baseline: PenPaperBaseline.blank()
            .copyWith(lastForm: RawForm.strip, formChosen: true)
            .withForm(RawForm.strip, const RawStockForm(widthNm: 87000000)),
        onSave: (b) => saved = b,
      );
      expect(
        tester.widget<AppButton>(
          find.byKey(const ValueKey<String>('master-data-next')),
        ).label,
        'Next',
      );
      await tester.ensureVisible(find.text('Review'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
      final next = tester.widget<AppButton>(
        find.byKey(const ValueKey<String>('master-data-next')),
      );
      expect(next.label, 'Save');
      await tester.tap(find.byKey(const ValueKey<String>('master-data-next')));
      await tester.pump();
      expect(saved, isNotNull);
      expect(saved!.formOf(RawForm.strip).widthNm, 87000000);
    });

    testWidgets('on Review, read only: Save is drawn but off', (tester) async {
      await mount(
        tester,
        readOnly: true,
        baseline: PenPaperBaseline.blank()
            .copyWith(lastForm: RawForm.strip, formChosen: true)
            .withForm(RawForm.strip, const RawStockForm(widthNm: 87000000)),
      );
      await tester.ensureVisible(find.text('Review'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
      final next = tester.widget<AppButton>(
        find.byKey(const ValueKey<String>('master-data-next')),
      );
      expect(next.label, 'Save');
      expect(next.onPressed, isNull);
    });

    testWidgets(
      'a new plan: nothing picked, the steps wait, Save and Next are off',
      (tester) async {
        final saved = await fresh(tester);
        expect(
          find.byKey(const ValueKey<String>('raw-pick-form')),
          findsOneWidget,
        );
        expect(button(tester, 'master-data-save').onPressed, isNull);
        expect(button(tester, 'master-data-next').onPressed, isNull);
        expect(
          find.byTooltip('Pick the form first — Sheet, Strip, Coil or Roll'),
          findsWidgets,
        );
        expect(saved, isEmpty);
      },
    );

    testWidgets('picking Strip: Strip is what is saved', (tester) async {
      final saved = await fresh(tester);
      await tester.tap(find.byKey(const ValueKey<String>('raw-form-strip')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('raw-pick-form')), findsNothing);
      expect(button(tester, 'master-data-save').onPressed, isNotNull);
      await tester.tap(find.byKey(const ValueKey<String>('master-data-save')));
      await tester.pumpAndSettle();
      final record = saved.single;
      expect(record.formChosen, isTrue);
      expect(
        record.lastForm,
        RawForm.strip,
        reason: 'not the Sheet it opened on',
      );
    });

    testWidgets('the Sheet it opened on is picked by a click on it too', (
      tester,
    ) async {
      final saved = await fresh(tester);
      await tester.tap(find.byKey(const ValueKey<String>('raw-form-sheet')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('master-data-save')));
      await tester.pumpAndSettle();
      expect(saved.single.lastForm, RawForm.sheet);
      expect(saved.single.formChosen, isTrue);
    });

    test('a plan saved before the pick was asked for keeps its form', () {
      expect(
        PenPaperBaseline.fromJson(const {'lastForm': 'coil'}).formChosen,
        isTrue,
      );
      expect(
        PenPaperBaseline.fromJson(const {'lastForm': 'coil'}).lastForm,
        RawForm.coil,
      );
      expect(
        PenPaperBaseline.fromJson(const <String, dynamic>{}).formChosen,
        isFalse,
      );
      expect(PenPaperBaseline.blank().formChosen, isFalse);
      final round = PenPaperBaseline.fromJson(
        const PenPaperBaseline(
          formChosen: true,
          lastForm: RawForm.roll,
        ).toJson(),
      );
      expect(round.formChosen, isTrue);
      expect(round.lastForm, RawForm.roll);
    });

    testWidgets('clicking x on a selected raw form clears and deselects it', (
      tester,
    ) async {
      await fresh(tester);
      expect(
        find.byKey(const ValueKey<String>('raw-pick-form')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey<String>('raw-form-strip')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('raw-pick-form')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('raw-form-clear-strip')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('raw-form-clear-strip')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('raw-pick-form')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('raw-form-clear-strip')),
        findsNothing,
      );
    });
  });
}

/// The text of the [Text] at [finder].
String tester_text(Finder finder) {
  final widget = finder.evaluate().single.widget as Text;
  return widget.data ?? widget.textSpan?.toPlainText() ?? '';
}
