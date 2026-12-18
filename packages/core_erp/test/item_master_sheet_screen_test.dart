import 'dart:io';
import 'dart:async';
import 'package:flutter/rendering.dart';
import 'dart:ui' show AppExitResponse;

import 'package:core_erp/core/widgets/app_button.dart';
import 'package:core_erp/core/utils/stamp_format.dart';
import 'package:core_erp/features/groups/data/repositories/group_repository.dart';
import 'package:core_erp/features/groups/domain/group_definition.dart';
import 'package:core_erp/features/items/data/repositories/item_repository.dart';
import 'package:core_erp/features/items/domain/developed_for.dart';
import 'package:core_erp/features/items/domain/item_definition.dart';
import 'package:core_erp/features/items/domain/item_inputs.dart';
import 'package:core_erp/features/production_pipelines/presentation/widgets/master_data_dialog.dart';
import 'package:core_erp/features/production_pipelines/domain/pen_paper_baseline.dart';
import 'package:core_erp/features/production_pipelines/domain/raw_stock_form.dart';
import 'package:core_erp/core/app_flow_hooks.dart';
import 'package:core_erp/core/sync/die_raw_plan_local_store.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';
import 'package:core_erp/core/services/entity_photos.dart';
import 'package:core_erp/features/items/presentation/widgets/part_die_section.dart';
import 'package:core_erp/features/items/presentation/widgets/part_machine_section.dart';
import 'package:core_erp/features/items/presentation/widgets/deal_people_form.dart';
import 'package:core_erp/features/items/presentation/widgets/part_rows_form.dart';
import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/process_routes/domain/part_route.dart';
import 'package:core_erp/features/process_routes/presentation/widgets/route_creation_panel.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:core_erp/features/items/presentation/screens/item_master_sheet_screen.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'dart:convert';

import 'package:core_erp/core/network/sitting_scope.dart';
import 'package:core_erp/core/services/socket_service.dart';
import 'package:core_erp/sheet/sheet.dart';
import 'package:core_erp/sheet/widgets/tucked_save_row.dart';
import 'package:core_erp/features/items/presentation/widgets/existing_part_conflict_dialog.dart';
import 'package:core_erp/core/widgets/pick_or_type_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

// The real item-master sheet screen, and the generic rail beside it.
//
// The prototype this copies holds its records in four in-memory lists, seeds
// five groups and four companies nobody created, and its sidebar read cells by
// literal column id with `?? 'Gold Medal'` behind the party name. These tests
// are mostly about the things that made that unusable for any other sheet.

class _FakeGroupRepository implements GroupRepository {
  _FakeGroupRepository(this.groups);
  final List<GroupDefinition> groups;

  @override
  Future<void> init() async {}

  @override
  Future<List<GroupDefinition>> getGroups({bool withCovers = false}) async =>
      List.of(groups);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeItemRepository implements ItemRepository {
  _FakeItemRepository(this.stored);
  final List<ItemDefinition> stored;

  @override
  Future<void> init() async {}

  @override
  Future<List<ItemDefinition>> getItems() async {
    reads += 1;
    return List.of(stored);
  }

  @override
  Future<ItemDefinition?> getItemFresh(int id) async {
    freshReads.add(id);
    return stored.where((item) => item.id == id).firstOrNull;
  }

  final List<Map<String, String>> savedTrees = [];
  int reads = 0;
  final List<int> freshReads = [];
  final List<UpdateItemInput> updated = [];

  /// Refuses every save that links dies — a link that does not go through.
  bool refuseDieLinks = false;

  @override
  Future<ItemDefinition> updateItem(UpdateItemInput input) async {
    if (refuseDieLinks && input.dieIds.isNotEmpty) {
      throw Exception('link refused');
    }
    updated.add(input);
    return stored.firstWhere((i) => i.id == input.id);
  }

  final List<CreateItemInput> created = [];

  @override
  Future<ItemDefinition> createItem(CreateItemInput input) async {
    created.add(input);
    final made = _item(
      id: 900 + created.length,
      name: input.name,
      groupId: input.groupId,
    );
    stored.add(made);
    return made;
  }

  @override
  Future<ItemDefinition> saveSectionTree(
    int itemId,
    Map<String, String> tree,
  ) async {
    savedTrees.add(Map.of(tree));
    final at = stored.indexWhere((i) => i.id == itemId);
    final current = stored[at];
    final updated = ItemDefinition(
      id: current.id,
      name: current.name,
      alias: current.alias,
      displayName: current.displayName,
      partNo: current.partNo,
      partCode: current.partCode,
      quantity: current.quantity,
      groupId: current.groupId,
      unitId: current.unitId,
      developedFor: current.developedFor,
      isArchived: false,
      usageCount: 0,
      createdAt: current.createdAt,
      updatedAt: current.updatedAt,
      variationTree: const [],
      sectionTree: Map.of(tree),
    );
    stored[at] = updated;
    return updated;
  }

  /// Each die's raw plan, by part then die.
  final Map<int, Map<int, PenPaperBaseline>> diePlans = {};
  final List<(int, int, PenPaperBaseline)> savedDiePlans = [];

  @override
  Future<Map<int, PenPaperBaseline>> getDieRawPlans(int itemId) async =>
      Map.of(diePlans[itemId] ?? const {});

  @override
  Future<PenPaperBaseline> saveDieRawPlan(
    int itemId,
    int dieId,
    PenPaperBaseline baseline,
  ) async {
    savedDiePlans.add((itemId, dieId, baseline));
    (diePlans[itemId] ??= {})[dieId] = baseline;
    return baseline;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

GroupDefinition _group({
  required int id,
  required String name,
  int? parentGroupId,
}) => GroupDefinition(
  id: id,
  name: name,
  groupType: 'item',
  groupStructure: 'Standard',
  parentGroupId: parentGroupId,
  unitId: 7,
  isArchived: false,
  usageCount: 0,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

ItemDefinition _item({
  required int id,
  required String name,
  required int groupId,
  String partCode = 'SADP48',
  List<ItemVariationNodeDefinition> variationTree = const [],
  List<ItemDieLink> dies = const [],
  List<ItemMachineLink> machines = const [],
  DevelopedFor developedFor = DevelopedFor.empty,
  List<DevelopedFor> deals = const [],
}) => ItemDefinition(
  id: id,
  name: name,
  alias: '',
  displayName: name,
  partNo: 48,
  partCode: partCode,
  quantity: 0,
  groupId: groupId,
  unitId: 7,
  developedFor: developedFor,
  deals: deals,
  isArchived: false,
  usageCount: 0,
  createdAt: DateTime(2026, 5, 15, 10, 5),
  updatedAt: DateTime(2026, 5, 15, 10, 5),
  variationTree: variationTree,
  dies: dies,
  machines: machines,
);

Future<void> _pumpScreen(
  WidgetTester tester, {
  List<ItemDefinition> initialItems = const [],
  List<ItemDefinition> stored = const [],
  Size? size,
  _FakeItemRepository? repository,
  // Subscribed to the change stream, as the app's provider is after start-up.
  bool live = false,
  ProcessRouteService? routes,
  EntityPhotosProvider? photos,
  Set<String> foldedOnOpen = const {},
}) async {
  // The die tabs are drawn only where a die can be made, and the raw material
  // follows the open die tab — so the screen gets a die hook unless the test
  // brought its own. Nothing here is written through it.
  if (AppFlowHooks.createDieFromSheet == null) {
    AppFlowHooks.createDieFromSheet = (context, draft) async =>
        throw UnimplementedError('no die is made in this test');
    addTearDown(() => AppFlowHooks.createDieFromSheet = null);
  }
  final groups = GroupsProvider(
    repository: _FakeGroupRepository([
      _group(id: 10, name: 'Switch Action'),
      _group(id: 11, name: 'Dolly', parentGroupId: 10),
    ]),
  );
  await groups.initialize();

  // A desktop screen, tested at a desktop size. 800x600 is not a window this
  // sheet is ever opened in, and testing it there measures the wrong thing.
  final itemsProvider = ItemsProvider(
    repository: repository ?? _FakeItemRepository(List.of(stored)),
  );
  if (live) {
    await tester.runAsync(itemsProvider.initialize);
    // Its listeners are on the app-wide stream; leaving them would deliver
    // the next test's events to this one's provider.
    addTearDown(itemsProvider.dispose);
  } else if (repository != null) {
    await tester.runAsync(itemsProvider.refresh);
  }

  tester.view.physicalSize = size ?? const Size(1600, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<ItemsProvider>.value(value: itemsProvider),
        ChangeNotifierProvider<GroupsProvider>.value(value: groups),
        if (routes != null) Provider<ProcessRouteService>.value(value: routes),
        if (photos != null)
          ChangeNotifierProvider<EntityPhotosProvider>.value(value: photos),
      ],
      child: MaterialApp(
        home: ItemMasterSheetScreen(
          initialItems: initialItems,
          // These tests reach into every section; the app opens the masters
          // folded (tested on its own below).
          foldedOnOpen: foldedOnOpen,
        ),
      ),
    ),
  );
  // Not pumpAndSettle: the top bar shows a spinner while reference data loads
  // and a spinner keeps frames scheduled forever.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
}

SheetController _controllerWith({
  Map<int, CellValue> values = const {},
  List<ColumnDef>? columns,
  Map<String, int> counters = const {},
}) => SheetController(
  sheetDef: SheetDef(
    id: 1,
    key: 'item',
    title: 'Item',
    columns: columns ?? itemSheetColumns,
  ),
  initialDraft: SheetDraft(sheetKey: 'item', values: values),
  counters: counters,
);

/// A pick-or-type field ([fieldKey]): its controller's text.
String _pickText(WidgetTester tester, String fieldKey) => tester
    .widget<PickOrTypeField>(
      find
          .ancestor(
            of: find.byKey(ValueKey<String>(fieldKey)),
            matching: find.byType(PickOrTypeField),
          )
          .first,
    )
    .controller
    .text;

/// Types [value] into a pick-or-type field the way a person does: open it,
/// type in its search, take "Use".
/// Links dies as the server does: the part read back lists them.
class _DieLinkingRepository extends _FakeItemRepository {
  _DieLinkingRepository(super.items);

  @override
  Future<ItemDefinition> updateItem(UpdateItemInput input) async {
    await super.updateItem(input);
    final at = stored.indexWhere((i) => i.id == input.id);
    final current = stored[at];
    final linked = _item(
      id: current.id,
      name: current.name,
      groupId: current.groupId,
      dies: [
        for (final id in input.dieIds)
          ItemDieLink(id: id, toolCode: 'CD-$id', dieType: 'cutting'),
      ],
    );
    stored[at] = linked;
    return linked;
  }
}

/// Die plans read on demand: held until [answer], or refused.
class _SlowPlansRepository extends _FakeItemRepository {
  _SlowPlansRepository(super.items);

  Completer<void> gate = Completer<void>();
  bool refuse = false;

  @override
  Future<Map<int, PenPaperBaseline>> getDieRawPlans(int itemId) async {
    await gate.future;
    if (refuse) throw Exception('no connection');
    return super.getDieRawPlans(itemId);
  }
}

Future<void> _pickOrType(
  WidgetTester tester,
  String fieldKey,
  String value,
) async {
  // Pumps, not pumpAndSettle: the heading's clock never lets this screen
  // settle.
  Future<void> settle() async {
    for (var i = 0; i < 6; i += 1) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  await tester.ensureVisible(find.byKey(ValueKey<String>(fieldKey)));
  await tester.pump();
  await tester.tap(find.byKey(ValueKey<String>(fieldKey)));
  await settle();
  await tester.enterText(find.byType(TextField).last, value);
  await settle();
  final use = find.text('Use "$value"');
  await tester.tap(use.evaluate().isNotEmpty ? use : find.text(value).last);
  await settle();
}

/// The raw panel asks which form the material comes in before anything is
/// typed, saved or reviewed (owner, 2026-11-25). These tests are about a plan
/// whose form is picked, so they pick Sheet as a person would.
Future<void> _pickSheetForm(WidgetTester tester) async {
  if (find.byKey(const ValueKey('raw-pick-form')).evaluate().isEmpty) return;
  final sheet = find.byKey(const ValueKey('raw-form-sheet'));
  await tester.ensureVisible(sheet);
  await tester.tap(sheet);
  await tester.pump();
}

/// Opens the die's tab under Die Process Master by its code — the raw
/// material follows the open die tab (owner, 2026-12-04).
Finder _dieTab(String code) => find.ancestor(
  of: find.text(code),
  matching: find.byWidgetPredicate((w) {
    final key = w.key;
    return key is ValueKey<String> &&
        RegExp(r'^die_tab_\d+$').hasMatch(key.value);
  }),
);

String _rawTitle(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('raw_title'))).data ?? '';

bool _sectionFolded(WidgetTester tester, String id) =>
    (tester
                .widget<IconButton>(find.byKey(ValueKey<String>('section_toggle_$id')))
                .tooltip ??
            '')
        .startsWith('Open');

Future<void> _pickRawDie(WidgetTester tester, String code) async {
  // While a die's raw material has the cursor only its tab is drawn; a click
  // anywhere else brings the others back, as this does.
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
  await tester.pump();
  final tab = _dieTab(code).first;
  await tester.ensureVisible(tab);
  await tester.pump();
  await tester.tap(tab);
  // The tab opens, the raw material follows it, then the cursor goes in:
  // a frame each.
  for (var i = 0; i < 4; i += 1) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  tearDown(SittingScope.reset);

  group('SheetSidebar', () {
    testWidgets('reads the name and code through their bindings', (
      tester,
    ) async {
      // The whole identity chain, because the code column is derived — a code
      // written straight into the draft is recomputed away.
      final controller = _controllerWith(
        values: {
          1: const CellValue(columnId: 1, optionLabel: 'Switch Action'),
          2: const CellValue(columnId: 2, optionLabel: 'Dolly'),
          3: const CellValue(columnId: 3, optionLabel: 'Patti'),
        },
        counters: {'Switch Action › Dolly › Patti': 47},
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SheetSidebar(
              controller: controller,
              sections: const [
                SheetSection(
                  id: 'a',
                  title: 'First',
                  subtitle: 'One',
                  icon: Icons.circle,
                ),
              ],
              activeSection: 'a',
              onSelectSection: (_) {},
            ),
          ),
        ),
      );

      expect(find.text('Patti'), findsWidgets);
      // The letters and a dash: the number is given on save (doc 20).
      expect(find.text('SADP-…'), findsWidgets);
    });

    testWidgets('showIdentity: false leaves the naming to the host', (
      tester,
    ) async {
      // The item sheet pins the part above its content, so the rail naming it
      // too said it twice. The flag existed from the start and was never read.
      final controller = _controllerWith(
        values: {
          1: const CellValue(columnId: 1, optionLabel: 'Switch Action'),
          2: const CellValue(columnId: 2, optionLabel: 'Dolly'),
          3: const CellValue(columnId: 3, optionLabel: 'Patti'),
        },
        counters: {'Switch Action › Dolly › Patti': 47},
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SheetSidebar(
              controller: controller,
              sections: const [],
              activeSection: '',
              onSelectSection: (_) {},
              showIdentity: false,
            ),
          ),
        ),
      );

      expect(find.text('SECTIONS'), findsOneWidget);
      expect(find.text('Patti'), findsNothing);
      expect(find.text('SADP48'), findsNothing);
    });

    testWidgets('an unnamed row says so rather than showing a name nobody '
        'typed', (tester) async {
      final controller = _controllerWith();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SheetSidebar(
              controller: controller,
              sections: const [],
              activeSection: '',
              onSelectSection: (_) {},
            ),
          ),
        ),
      );

      expect(find.text('Unnamed'), findsOneWidget);
      expect(find.text('New Item'), findsNothing);
      expect(find.text('Not filed under a group yet'), findsOneWidget);
    });

    testWidgets('never invents a party', (tester) async {
      final controller = _controllerWith();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SheetSidebar(
              controller: controller,
              sections: const [],
              activeSection: '',
              onSelectSection: (_) {},
            ),
          ),
        ),
      );

      // The old sidebar's footnote was
      // `draft.get(20)?.optionLabel ?? 'Gold Medal'`.
      expect(find.textContaining('Gold Medal'), findsNothing);
    });

    testWidgets('its sections are whatever it is given', (tester) async {
      final controller = _controllerWith();
      addTearDown(controller.dispose);
      final tapped = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SheetSidebar(
              controller: controller,
              sections: const [
                SheetSection(
                  id: 'tooling',
                  title: 'Tooling',
                  subtitle: 'Dies for this part',
                  icon: Icons.build,
                ),
                SheetSection(
                  id: 'liners',
                  title: 'Liners',
                  subtitle: 'Sizes in nanometres',
                  icon: Icons.straighten,
                ),
              ],
              activeSection: 'tooling',
              onSelectSection: tapped.add,
            ),
          ),
        ),
      );

      expect(find.text('Tooling'), findsOneWidget);
      expect(find.text('Liners'), findsOneWidget);
      // Four section names the old sidebar had typed into it.
      expect(find.text('Group Item'), findsNothing);
      expect(find.text('Die Process Master'), findsNothing);

      await tester.tap(find.text('Liners'));
      expect(tapped, ['liners']);
    });

    testWidgets('the column tree names the sheet’s own properties', (
      tester,
    ) async {
      // The old tree had the words Alloy, Thickness and Finish written into the
      // build method, so any other sheet showed the item sheet's properties.
      final controller = _controllerWith(
        columns: const [
          ColumnDef(
            id: 1,
            sheetId: 9,
            label: 'Die Group',
            kind: ColumnKind.list,
            role: ColumnRole.group,
            position: 0,
            bindsTo: SheetBindsTo.group,
          ),
          ColumnDef(
            id: 2,
            sheetId: 9,
            label: 'Tool Code',
            kind: ColumnKind.code,
            role: ColumnRole.item,
            parentId: 1,
            position: 1,
            bindsTo: SheetBindsTo.name,
          ),
          ColumnDef(
            id: 3,
            sheetId: 9,
            label: 'Liner Size',
            kind: ColumnKind.number,
            position: 2,
            bindsTo: '${SheetBindsTo.variationPrefix}Liner Size',
          ),
        ],
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SheetSidebar(
              controller: controller,
              sections: const [],
              activeSection: '',
              onSelectSection: (_) {},
            ),
          ),
        ),
      );

      expect(find.textContaining('Liner Size'), findsWidgets);
      expect(find.textContaining('Alloy'), findsNothing);
      expect(find.textContaining('Thickness'), findsNothing);
    });

    testWidgets('no text below the house floor', (tester) async {
      final controller = _controllerWith(
        values: {3: const CellValue(columnId: 3, optionLabel: 'Patti')},
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SheetSidebar(
              controller: controller,
              sections: const [
                SheetSection(
                  id: 'a',
                  title: 'First',
                  subtitle: 'One',
                  icon: Icons.circle,
                ),
              ],
              activeSection: 'a',
              onSelectSection: (_) {},
            ),
          ),
        ),
      );

      // The original ran 9–12pt throughout.
      final small = <String>[];
      for (final element in find.byType(Text).evaluate()) {
        final widget = element.widget as Text;
        final size = widget.style?.fontSize;
        if (size != null && size < 13) {
          small.add('"${widget.data}" at $size');
        }
      }
      expect(small, isEmpty, reason: small.join(', '));
    });
  });

  group('ItemMasterSheetScreen', () {
    testWidgets('the rail offers four sections and shows one', (tester) async {
      // One section at a time now. Four grids competing for one width is what
      // made the screen cramped; the rail already knew which was active and
      // only ever scrolled to it.
      await _pumpScreen(tester);

      for (final section in [
        'Item Master',
        'Developed For',
        'Die Process Master',
        'Machines',
      ]) {
        expect(
          find.text(section),
          findsWidgets,
          reason: '$section in the rail',
        );
      }

      // The Item Master grid is on screen; the others are not built at all.
      expect(
        find.byKey(const ValueKey('mini_table_add_properties_item')),
        findsOneWidget,
      );
      expect(find.text('The deal'), findsNothing);
    });

    testWidgets('the masters under the part open folded; the part does not', (
      tester,
    ) async {
      await _pumpScreen(
        tester,
        foldedOnOpen: ItemMasterSheetScreen.defaultFoldedOnOpen,
      );
      // The part's own fields are there to type into.
      expect(find.byKey(const ValueKey('part_line_0')), findsOneWidget);
      // Each master shows its heading and one line of what it holds, nothing more.
      expect(find.text('No dies yet'), findsOneWidget);
      expect(find.text('No machines yet'), findsOneWidget);
      expect(find.text('No route yet'), findsOneWidget);
      expect(
        find.text('Quotation (₹)'),
        findsNothing,
        reason: 'Developed For folded',
      );

      await tester.tap(
        find.byKey(const ValueKey('section_toggle_client_vendor')),
      );
      await tester.pump();
      expect(
        find.text('Quotation (₹)'),
        findsOneWidget,
        reason: 'one click opens it',
      );
    });

    testWidgets('a part saves with Developed For folded and nobody chosen', (
      tester,
    ) async {
      final repo = _FakeItemRepository([]);
      await _pumpScreen(
        tester,
        repository: repo,
        size: const Size(1700, 3200),
        foldedOnOpen: ItemMasterSheetScreen.defaultFoldedOnOpen,
      );
      final sheet = tester
          .widget<PartRowsForm>(find.byType(PartRowsForm))
          .sheet;
      final def = sheet.sheetDef;
      final group = def.groupColumn!;
      final trunk = sheet.options.firstWhere((o) => o.columnId == group.id);
      sheet.updateValue(
        group.id,
        CellValue(
          columnId: group.id,
          optionId: trunk.id,
          optionLabel: trunk.label,
        ),
      );
      final type = def.columns.firstWhere((c) => c.parentId == group.id);
      final kind = sheet.options.firstWhere(
        (o) => o.columnId == type.id && o.parentOptionId == trunk.id,
      );
      sheet.updateValue(
        type.id,
        CellValue(
          columnId: type.id,
          optionId: kind.id,
          optionLabel: kind.label,
        ),
      );
      final name = def.itemColumn!;
      sheet.updateValue(
        name.id,
        CellValue(columnId: name.id, optionLabel: 'Folded Patti', isNew: true),
      );
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('row_save_0')));
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await tester.pump();
      expect(
        repo.created.map((c) => c.name),
        contains('Folded Patti'),
        reason: 'nothing hidden behind the fold may block the save',
      );
    });

    testWidgets('every section is on one page, nested like a file tree', (
      tester,
    ) async {
      await _pumpScreen(tester);
      // All four at once — the rail no longer switches between them.
      expect(
        find.byKey(const ValueKey('mini_table_add_properties_item')),
        findsOneWidget,
      );
      expect(find.text('Quotation (₹)'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('section_toggle_die_master')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('section_toggle_machine_master')),
        findsOneWidget,
      );

      // Each level sits further right than the one it is nested in.
      double left(String id) =>
          tester.getTopLeft(find.byKey(ValueKey('section_toggle_$id'))).dx;
      expect(left('client_vendor'), greaterThan(left('group_item')));
      expect(left('die_master'), greaterThan(left('client_vendor')));
      expect(left('machine_master'), greaterThan(left('die_master')));
    });

    testWidgets(
      'folding a section folds only it, into one row of what it holds',
      (tester) async {
        await _pumpScreen(tester, size: const Size(1600, 3200));
        await tester.tap(
          find.byKey(const ValueKey('section_toggle_client_vendor')),
        );
        await tester.pump();
        // The fold slides shut (owner, 2026-12-18).
        await tester.pump(SheetFold.duration);

        expect(
          find.text('Quotation (₹)'),
          findsNothing,
          reason: 'its body is folded',
        );
        expect(
          find.byKey(const ValueKey('section_summary_client_vendor')),
          findsOneWidget,
        );
        expect(find.text('No company chosen yet'), findsOneWidget);
        // What is nested under it stays on the page.
        expect(
          find.byKey(const ValueKey('section_toggle_die_master')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('section_toggle_machine_master')),
          findsOneWidget,
        );

        // Tapping the summary opens it again.
        await tester.tap(
          find.byKey(const ValueKey('section_summary_client_vendor')),
        );
        await tester.pump();
        expect(find.text('Quotation (₹)'), findsOneWidget);
      },
    );

    testWidgets(
      'the breadcrumb names the open part, and its deal says when it was recorded',
      (tester) async {
        final at = DateTime.utc(2026, 11, 3, 9, 15);
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          developedFor: DevelopedFor(
            kind: DevelopedForKind.client,
            clientId: 5,
            companyName: 'Gold Medal',
            at: at,
          ),
        );
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
        );
        expect(
          find.text('Patti No. 48 · SADP48'),
          findsOneWidget,
          reason: 'a saved part used to read "New part"',
        );
        expect(find.text('New part'), findsNothing);
        expect(find.textContaining(partStampDate(at)), findsWidgets);
        expect(find.textContaining(partStampTime(at)), findsWidgets);
        expect(
          find.textContaining('Set on save'),
          findsNothing,
          reason: 'the deal is saved, so it has a stamp',
        );
      },
    );

    testWidgets(
      'a part line\'s dropdown: type to search, Enter picks, focus stays',
      (tester) async {
        await _pumpScreen(tester, size: const Size(1700, 3200));
        final sheet = tester
            .widget<PartRowsForm>(find.byType(PartRowsForm))
            .sheet;
        sheet.focusCell(1, row: 0);
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.keyS, character: 's');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.text('Select Group'),
          findsOneWidget,
          reason: 'the letter opened it',
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        final group = sheet.draftAt(0).get(1);
        expect(group?.optionLabel, 'Switch Action');
        expect(
          group?.isNew,
          isFalse,
          reason: 'an existing group, not a new one',
        );

        // Typed in full and Enter: still the one that exists, not a duplicate.
        sheet.focusCell(1, row: 0);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.enterText(find.byType(TextField).last, 'switch action');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump(const Duration(milliseconds: 300));
        expect(sheet.draftAt(0).get(1)?.isNew, isFalse);
        expect(
          sheet.options.where(
            (o) => o.columnId == 1 && o.label.toLowerCase() == 'switch action',
          ),
          hasLength(1),
          reason: 'Enter on an existing name used to file a second one',
        );
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'a die typed and not held survives a fold, and the leave warning names it',
      (tester) async {
        await _pumpScreen(tester, size: const Size(1700, 3200));
        final before = tester.state(find.byType(PartDieSection));

        // Folding used to dispose the section, and the typed die with it.
        await tester.tap(
          find.byKey(const ValueKey('section_toggle_die_master')),
        );
        await tester.pump();
        expect(
          find.byType(PartDieSection, skipOffstage: false),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('section_summary_die_master')),
        );
        await tester.pump();
        expect(tester.state(find.byType(PartDieSection)), same(before));

        // The section says a die is half typed; leaving names it.
        tester
            .widget<PartDieSection>(find.byType(PartDieSection))
            .onDirtyChanged!(true);
        tester
            .widget<PartMachineSection>(find.byType(PartMachineSection))
            .onDirtyChanged!(true);
        await tester.pump();
        await tester.tap(find.byTooltip('Back').first);
        await tester.pump();
        await tester.pump();
        expect(find.text('Leave with unsaved work?'), findsOneWidget);
        expect(find.textContaining('a die being typed'), findsOneWidget);
        expect(find.textContaining('a machine being typed'), findsOneWidget);
      },
    );

    testWidgets(
      'Refresh: a clear sheet with one new part, the open part let go',
      (tester) async {
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [ItemDieLink(id: '31', toolCode: 'NEW')],
        );
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
        );
        final before = tester.state(find.byType(ItemMasterSheetScreen));
        expect(find.byKey(const ValueKey('row_edit_0')), findsOneWidget);

        // Nothing unsaved: no question, straight to a clear sheet.
        await tester.tap(find.byKey(const ValueKey('sheet_refresh_btn')));
        await tester.pump();
        await tester.pump();
        expect(find.text('Start fresh with unsaved work?'), findsNothing);
        // Archive part is off the sheet (owner, 2026-11-25).
        expect(find.byKey(const ValueKey('archive_part_btn')), findsNothing);
        expect(find.text('Archive part'), findsNothing);
        final screen = find.byType(ItemMasterSheetScreen);
        expect(screen, findsOneWidget);
        expect(tester.state(screen), isNot(same(before)), reason: 'a new one');
        expect(
          tester.widget<ItemMasterSheetScreen>(screen).initialItems,
          isEmpty,
        );
        expect(
          find.byKey(const ValueKey('row_save_0')),
          findsOneWidget,
          reason: 'one new part, not saved',
        );
        expect(find.byKey(const ValueKey('row_save_1')), findsNothing);
        expect(find.byKey(const ValueKey('row_edit_0')), findsNothing);
        expect(
          find.text('NEW'),
          findsNothing,
          reason: 'Patti\'s die went with it',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Refresh with unsaved work asks first, and Keep editing stays',
      (tester) async {
        await _pumpScreen(tester, size: const Size(1700, 3200));
        final before = tester.state(find.byType(ItemMasterSheetScreen));
        tester
            .widget<PartDieSection>(find.byType(PartDieSection))
            .onDirtyChanged!(true);
        await tester.pump();

        await tester.tap(find.byKey(const ValueKey('sheet_refresh_btn')));
        await tester.pump();
        await tester.pump();
        expect(find.text('Start fresh with unsaved work?'), findsOneWidget);
        expect(find.textContaining('a die being typed'), findsOneWidget);
        expect(find.text('Save and start fresh'), findsOneWidget);
        await tester.tap(find.text('Keep editing'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester.state(find.byType(ItemMasterSheetScreen)),
          same(before),
          reason: 'nothing thrown away',
        );

        await tester.tap(find.byKey(const ValueKey('sheet_refresh_btn')));
        await tester.pump();
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('leave_discard')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester.state(find.byType(ItemMasterSheetScreen)),
          isNot(same(before)),
          reason: 'Discard: a clear sheet',
        );
        expect(find.text('Start fresh with unsaved work?'), findsNothing);
      },
    );

    testWidgets('an edited raw sheet folded away is kept, not thrown out', (
      tester,
    ) async {
      final patti = _item(
        id: 500,
        name: 'Patti',
        groupId: 11,
        dies: const [ItemDieLink(id: '31', toolCode: 'D1')],
      );
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: _FakeItemRepository([patti]),
        size: const Size(1700, 3200),
      );
      await _pickRawDie(tester, 'D1');
      await _pickSheetForm(tester);
      final before = tester.state(find.byType(MasterDataPanel));

      await tester.tap(find.byKey(const ValueKey('raw_panel_close')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('raw_panel')),
        findsNothing,
        reason: 'folded, as far as anyone can see',
      );
      expect(
        find.byType(MasterDataPanel, skipOffstage: false),
        findsOneWidget,
        reason: 'but still holding what was typed',
      );

      await tester.tap(find.byKey(const ValueKey('raw_panel_open')));
      await tester.pump();
      expect(tester.state(find.byType(MasterDataPanel)), same(before));
    });

    testWidgets('a part with no thickness does not wipe the raw sheet\'s own', (
      tester,
    ) async {
      final patti = _item(id: 500, name: 'Patti', groupId: 11);
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: _FakeItemRepository([patti]),
        size: const Size(1700, 3200),
      );
      final panel = tester.widget<MasterDataPanel>(
        find.byType(MasterDataPanel),
      );
      expect(
        panel.thickness,
        isNull,
        reason: "'' told the panel the part's thickness is 0",
      );
    });

    testWidgets(
      'a folded die or machine line says what was filled, with when',
      (tester) async {
        // "1 die: JDHH1" said there was a die and nothing about it.
        final ordered = DateTime(2026, 10, 2, 9, 30);
        final arrived = DateTime(2026, 10, 9, 16, 15);
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: [
            ItemDieLink(
              id: '31',
              toolCode: 'CDPGESP1',
              dieType: 'cutting',
              madeBy: 'Ashok Dies',
              poAt: ordered,
              dateInAt: arrived,
              noOfSet: 2,
              rackNo: 'R-12',
            ),
          ],
          machines: const [
            ItemMachineLink(
              id: '41',
              name: 'Press 1',
              assetId: 'PP-7',
              machineMake: 'Kirloskar',
            ),
          ],
        );
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
        );
        for (final id in ['die_master', 'machine_master']) {
          await tester.tap(find.byKey(ValueKey('section_toggle_$id')));
          await tester.pump();
        }

        String line(String id) => tester
            .widget<Text>(
              find.descendant(
                of: find.byKey(ValueKey('section_summary_$id')),
                matching: find.byType(Text),
              ),
            )
            .textSpan!
            .toPlainText();

        expect(
          line('die_master'),
          allOf(
            startsWith('CDPGESP1'),
            contains('Type Cutting'),
            contains('Made by Ashok Dies'),
            contains('Ordered ${partStamp(ordered)}'),
            contains('Arrived ${partStamp(arrived)}'),
            contains('Sets 2'),
            contains('Kept Rack R-12'),
          ),
        );
        expect(
          line('machine_master'),
          allOf(
            startsWith('PP-7'),
            contains('Name Press 1'),
            contains('Make Kirloskar'),
          ),
        );
        expect(tester.takeException(), isNull);
      },
    );

    double left(WidgetTester tester, String id) =>
        tester.getTopLeft(find.byKey(ValueKey('section_toggle_$id'))).dx;

    testWidgets(
      'sections carry no pencil — saving is per row; the part itself has no bin',
      (tester) async {
        await _pumpScreen(tester, size: const Size(1600, 3200));
        for (final id in [
          'group_item',
          'client_vendor',
          'die_master',
          'machine_master',
        ]) {
          expect(
            find.byKey(ValueKey('section_edit_$id')),
            findsNothing,
            reason: id,
          );
          expect(
            find.byKey(ValueKey('section_save_$id')),
            findsNothing,
            reason: id,
          );
        }
        // Never pressable on the part itself, so not drawn.
        expect(
          find.byKey(const ValueKey('section_clear_group_item')),
          findsNothing,
        );
        // A blank new row has nothing to save yet: drawn, disabled, saying why.
        final save = tester.widget<AppButton>(
          find.byKey(const ValueKey('row_save_0')),
        );
        expect(save.onPressed, isNull);
        expect(find.byTooltip('Type a part name first'), findsOneWidget);
      },
    );

    testWidgets('the side column folds to icons and opens again', (
      tester,
    ) async {
      await _pumpScreen(tester, size: const Size(1600, 3200));
      expect(find.byKey(const ValueKey('rail_collapsed')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('rail_collapse')));
      await tester.pump();
      expect(find.byKey(const ValueKey('rail_collapsed')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('rail_icon_machine_master')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('rail_expand')));
      await tester.pump();
      expect(find.byKey(const ValueKey('rail_collapsed')), findsNothing);
    });

    testWidgets('outdent moves a section out a level; undo puts it back', (
      tester,
    ) async {
      await _pumpScreen(tester, size: const Size(1600, 3200));
      expect(
        left(tester, 'machine_master'),
        greaterThan(left(tester, 'die_master')),
      );

      await tester.tap(
        find.byKey(const ValueKey('section_outdent_machine_master')),
      );
      await tester.pump();
      expect(
        left(tester, 'machine_master'),
        left(tester, 'die_master'),
        reason: 'now a sibling of Die, both under Client',
      );
      expect(find.byKey(const ValueKey('tree_dirty_bar')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('tree_undo')));
      await tester.pump();
      expect(
        left(tester, 'machine_master'),
        greaterThan(left(tester, 'die_master')),
      );
      expect(find.byKey(const ValueKey('tree_dirty_bar')), findsNothing);
    });

    Future<void> dragOnto(
      WidgetTester tester,
      String dragged,
      String target,
    ) async {
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(ValueKey('section_drag_$dragged'))),
      );
      await gesture.moveBy(const Offset(0, 20));
      await tester.pump();
      await gesture.moveTo(
        tester.getCenter(find.byKey(ValueKey('section_toggle_$target'))),
      );
      await tester.pump();
      await gesture.up();
      await tester.pump();
    }

    testWidgets('dragging a section onto another nests it there', (
      tester,
    ) async {
      await _pumpScreen(tester, size: const Size(1600, 3200));
      await dragOnto(tester, 'machine_master', 'group_item');
      expect(
        left(tester, 'machine_master'),
        left(tester, 'client_vendor'),
        reason: 'directly under the part, beside Client',
      );
      expect(find.byKey(const ValueKey('tree_dirty_bar')), findsOneWidget);
    });

    testWidgets('a section cannot be dropped inside its own subtree', (
      tester,
    ) async {
      await _pumpScreen(tester, size: const Size(1600, 3200));
      await dragOnto(tester, 'client_vendor', 'machine_master');
      expect(find.byKey(const ValueKey('tree_dirty_bar')), findsNothing);
      expect(
        left(tester, 'machine_master'),
        greaterThan(left(tester, 'client_vendor')),
      );
    });

    testWidgets('a saved row is closed until its Edit; the nesting saves', (
      tester,
    ) async {
      final patti = _item(id: 500, name: 'Patti', groupId: 11);
      final repo = _FakeItemRepository([patti]);
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: repo,
        size: const Size(1600, 3200),
      );

      // Loaded saved: the row shows Edit, not Save.
      expect(find.byKey(const ValueKey('row_edit_0')), findsOneWidget);
      expect(find.byKey(const ValueKey('row_save_0')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('row_edit_0')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('row_save_0')),
        findsOneWidget,
        reason: 'Edit opens the row and its Save takes the button\'s place',
      );

      // In-house part: Client is not drawn, so Die sits under the part and
      // Machines under Die. Outdent Machines and save the nesting.
      await tester.tap(
        find.byKey(const ValueKey('section_outdent_machine_master')),
      );
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('tree_save')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      expect(repo.savedTrees, hasLength(1));
      expect(
        repo.savedTrees.single['machine_master'],
        'client_vendor',
        reason: 'one level out from Die is Die\'s parent, Client',
      );
      expect(find.byKey(const ValueKey('tree_dirty_bar')), findsNothing);
    });

    testWidgets(
      'the raw sheet panel waits for the part, then edits and saves on it',
      (tester) async {
        // A new part: the panel is drawn, but there is nowhere to store it yet.
        await _pumpScreen(tester, size: const Size(1700, 3200));
        expect(find.byKey(const ValueKey('raw_panel')), findsOneWidget);
        expect(
          find.textContaining('Save the part to plan its raw sheet'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('master-data-edit')), findsNothing);
      },
    );

    testWidgets(
      'a part with ONE die opens its tab, and the raw material is that die\'s, '
      'open to type',
      (tester) async {
        // Owner, 2026-12-04: "if there's only one die attached to the item
        // then select that automatically", then "whatever die is selected,
        // directly open the raw material to edit … remove that select die
        // dropdown … remove select die first warning too".
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [ItemDieLink(id: '31', toolCode: 'D1')],
        );
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
        );
        await tester.pump();
        MasterDataPanel panel() =>
            tester.widget<MasterDataPanel>(find.byType(MasterDataPanel));
        expect(find.byKey(const ValueKey('raw_die_menu')), findsNothing);
        expect(find.byKey(const ValueKey('raw_pick_die_banner')), findsNothing);
        expect(find.text('Select a die first'), findsNothing);
        expect(panel().readOnly, isFalse, reason: 'its only die is open');
        expect(_rawTitle(tester), 'Raw material · D1');

        // + opens a new die: no die open, so nothing to type into — and no
        // warning about it either.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        await tester.ensureVisible(find.byKey(const ValueKey('die_add')));
        await tester.tap(find.byKey(const ValueKey('die_add')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(panel().readOnly, isTrue);
        expect(_rawTitle(tester), 'Raw material');
        expect(find.byKey(const ValueKey('raw_pick_die_banner')), findsNothing);
      },
    );

    testWidgets('a saved part: pick a die, Save writes that die\'s raw sheet', (
      tester,
    ) async {
      // Two dies: the first opens by itself, its raw material with it
      // (owner, 2026-12-18: "editing an already made item adds a new die
      // directly and shows no raw material data … don't add new tab in die
      // section"). It used to sit on a blank New die tab.
      final patti = _item(
        id: 500,
        name: 'Patti',
        groupId: 11,
        dies: const [
          ItemDieLink(id: '31', toolCode: 'D1'),
          ItemDieLink(id: '32', toolCode: 'D2'),
        ],
      );
      final repo = _FakeItemRepository([patti]);
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: repo,
        size: const Size(1700, 3200),
      );
      await tester.pump();
      expect(find.byType(MasterDataPanel), findsOneWidget);
      expect(_rawTitle(tester), 'Raw material · D1');
      expect(
        find.byKey(const ValueKey('die_tab_new')),
        findsNothing,
        reason: 'no new die nobody asked for',
      );
      expect(find.text('Select a die first'), findsNothing);
      expect(
        find.byKey(const ValueKey('master-data-edit')),
        findsNothing,
        reason: 'no Edit: the die opens it',
      );

      await _pickRawDie(tester, 'D2');
      expect(_rawTitle(tester), 'Raw material · D2');
      await _pickSheetForm(tester);
      final panel = tester.widget<MasterDataPanel>(
        find.byType(MasterDataPanel),
      );
      expect(panel.readOnly, isFalse);

      await tester.runAsync(() async {
        // The record as Save sends it once a form is picked (2026-11-25).
        panel.onSave(panel.baseline.copyWith(formChosen: true));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(
        repo.savedDiePlans.single.$3,
        isNotNull,
        reason: 'the baseline is written for the die picked',
      );
      expect(repo.savedDiePlans.single.$1, 500);
      expect(repo.savedDiePlans.single.$2, 32);
      expect(repo.updated, isEmpty, reason: 'the part itself is not rewritten');
    });

    testWidgets(
      'an already made part whose dies are read after the sheet opens still '
      'opens on its first die, not on a blank New die tab',
      (tester) async {
        // Owner, 2026-12-18: the list's copy of a part can come without its
        // dies; the full record brings them a moment later.
        final bare = _item(id: 500, name: 'Patti', groupId: 11);
        final full = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [
            ItemDieLink(id: '31', toolCode: 'D1'),
            ItemDieLink(id: '32', toolCode: 'D2'),
          ],
        );
        final repo = _FakeItemRepository([bare]);
        await _pumpScreen(
          tester,
          initialItems: [bare],
          repository: repo,
          size: const Size(1700, 3200),
        );
        await tester.pump();
        expect(_rawTitle(tester), 'Raw material', reason: 'no die yet');

        final items = Provider.of<ItemsProvider>(
          tester.element(find.byType(ItemMasterSheetScreen)),
          listen: false,
        );
        repo.stored
          ..clear()
          ..add(full);
        await tester.runAsync(items.refresh);
        for (var i = 0; i < 4; i += 1) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(_rawTitle(tester), 'Raw material · D1');
        expect(find.byKey(const ValueKey('die_tab_new')), findsNothing);

        // + still makes a new die, and it stays a new die.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        await tester.ensureVisible(find.byKey(const ValueKey('die_add')));
        await tester.tap(find.byKey(const ValueKey('die_add')));
        for (var i = 0; i < 4; i += 1) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.byKey(const ValueKey('die_tab_new')), findsOneWidget);
        expect(_rawTitle(tester), 'Raw material');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'beside the sheet too: the form picked puts the cursor in Width, and '
      'Enter twice goes on to Length',
      (tester) async {
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [ItemDieLink(id: '31', toolCode: 'D1')],
        );
        final repo = _FakeItemRepository([patti]);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: repo,
          size: const Size(1700, 3200),
        );
        await _pickRawDie(tester, 'D1');
        await tester.tap(find.byKey(const ValueKey('raw-form-sheet')));
        await tester.pump();
        await tester.pump();
        bool inField(String key) {
          final context = FocusManager.instance.primaryFocus?.context;
          if (context == null) return false;
          var hit = false;
          context.visitAncestorElements((e) {
            if (e.widget.key == ValueKey<String>(key)) hit = true;
            return !hit;
          });
          return hit;
        }

        expect(inField('sheet-width'), isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(inField('sheet-width'), isTrue, reason: 'the first Enter keeps');
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pump();
        expect(inField('sheet-length'), isTrue, reason: 'the second goes on');
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets('an edited raw sheet says it is unsaved, until its own Save', (
      tester,
    ) async {
      final patti = _item(
        id: 500,
        name: 'Patti',
        groupId: 11,
        dies: const [ItemDieLink(id: '31', toolCode: 'D1')],
      );
      final repo = _FakeItemRepository([patti]);
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: repo,
        size: const Size(1700, 3200),
      );
      expect(find.byKey(const ValueKey('raw_unsaved')), findsNothing);
      await _pickRawDie(tester, 'D1');
      await _pickSheetForm(tester);
      final panel = tester.widget<MasterDataPanel>(
        find.byType(MasterDataPanel),
      );
      expect(find.text('Save Raw Sheet'), findsOneWidget);

      // The panel reports a working copy that differs from the record.
      panel.onDirtyChanged!(true);
      await tester.pump();
      expect(find.byKey(const ValueKey('raw_unsaved')), findsOneWidget);

      await tester.runAsync(() async {
        // The record as Save sends it once a form is picked (2026-11-25).
        panel.onSave(panel.baseline.copyWith(formChosen: true));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(
        find.byKey(const ValueKey('raw_unsaved')),
        findsNothing,
        reason: 'saved, and out of edit mode',
      );
    });

    testWidgets(
      'the raw sheet panel runs on the part\'s route — the route is its pipeline',
      (tester) async {
        final patti = _item(id: 500, name: 'Patti', groupId: 11);
        final routes = ProcessRouteService(baseUrl: '', useMockResponses: true);
        await routes.save(500, const [
          RouteStep(stageId: 1, seq: 1, stageCode: 'die', stageName: 'Die'),
          RouteStep(
            stageId: 2,
            seq: 2,
            stageCode: 'shearing',
            stageName: 'Shearing',
          ),
        ]);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
          routes: routes,
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();

        final panel = tester.widget<MasterDataPanel>(
          find.byType(MasterDataPanel),
        );
        expect(panel.pipelineId, startsWith('route:'));
        // The offline mock names no pipeline, so the title falls back to
        // "Route"; the server's derived name is read in part_route_test.
        expect(panel.pipelineName, 'Route v1');
        expect(panel.stageNodes.map((node) => node.name), ['Die', 'Shearing']);
      },
    );

    // Owner, 2026-11-25: "after minimising route or saving the route,
    // there's no minimised version for routes, show that too".
    testWidgets('a routed part shows its route minimised, stages in order', (
      tester,
    ) async {
      final patti = _item(id: 500, name: 'Patti', groupId: 11);
      final routes = ProcessRouteService(baseUrl: '', useMockResponses: true);
      await routes.save(500, const [
        // The mock names stages from its own master: 1 is Die, 2 Shearing.
        RouteStep(stageId: 1, seq: 1, stageCode: 'die', stageName: 'Die'),
        RouteStep(
          stageId: 2,
          seq: 2,
          stageCode: 'shearing',
          stageName: 'Shearing',
        ),
      ]);
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: _FakeItemRepository([patti]),
        size: const Size(1700, 3200),
        routes: routes,
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();

      final card = find.byKey(const ValueKey<String>('route_card'));
      expect(card, findsOneWidget);
      expect(
        find.descendant(of: card, matching: find.text('1  Die')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.text('2  Shearing')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.text('v1 · Active')),
        findsOneWidget,
      );
      expect(
        find.text('This part can be routed through the process stages.'),
        findsNothing,
      );

      // Edit route opens the editor; Minimise folds it back to the card.
      await tester.ensureVisible(
        find.byKey(const ValueKey<String>('route_card_open')),
      );
      await tester.tap(find.byKey(const ValueKey<String>('route_card_open')));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      expect(find.byType(RouteCreationPanel), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('route_card')), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('route_save')),
        findsOneWidget,
        reason: 'the sheet\'s Save Route',
      );

      await tester.ensureVisible(
        find.byKey(const ValueKey<String>('route_minimise')),
      );
      await tester.tap(find.byKey(const ValueKey<String>('route_minimise')));
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('route_card')), findsOneWidget);
      expect(
        find.byType(RouteCreationPanel, skipOffstage: false),
        findsOneWidget,
        reason: 'kept, hidden, so what is laid out survives',
      );
      expect(find.text('1  Die'), findsOneWidget);
    });

    testWidgets(
      'an unrouted part says to author a route, not to pick a pipeline',
      (tester) async {
        final patti = _item(id: 500, name: 'Patti', groupId: 11);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
          routes: ProcessRouteService(baseUrl: '', useMockResponses: true),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();

        final panel = tester.widget<MasterDataPanel>(
          find.byType(MasterDataPanel),
        );
        expect(panel.pipelineId, isNull);
        expect(panel.unattachedHint, contains('Author route'));
      },
    );

    testWidgets(
      'each die tab has its own raw sheet; the open one is typed into, the '
      'other dies wait',
      (tester) async {
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [
            ItemDieLink(id: '30', toolCode: 'OLD', linerSizeNm: 80 * 1000000),
            ItemDieLink(id: '31', toolCode: 'NEW', linerSizeNm: 120 * 1000000),
          ],
        );
        final repo = _FakeItemRepository([patti]);
        repo.diePlans[500] = {
          31: PenPaperBaseline.blank().copyWith(
            materialGrade: 'D-NEW',
            formChosen: true,
          ),
        };
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: repo,
          size: const Size(1700, 3200),
        );
        await tester.pump(const Duration(milliseconds: 50));
        MasterDataPanel panel() =>
            tester.widget<MasterDataPanel>(find.byType(MasterDataPanel));
        // The first die opens by itself, never a blank New die tab (owner,
        // 2026-12-18): OLD has no plan yet, so its raw sheet is blank.
        expect(_rawTitle(tester), 'Raw material · OLD');
        expect(panel().baseline.materialGrade, isNot('D-NEW'));
        expect(find.byKey(const ValueKey('die_tab_new')), findsNothing);

        // The NEW die's tab: its plan, open to type, the cursor in it.
        await _pickRawDie(tester, 'NEW');
        expect(panel().baseline.materialGrade, 'D-NEW');
        expect(panel().readOnly, isFalse);
        expect(_rawTitle(tester), 'Raw material · NEW');
        // The other die keeps its tab while this one's raw material is
        // typed: on a part with two dies it used to vanish at each click
        // and come back when the cursor left (owner, 2026-12-11).
        expect(_dieTab('OLD'), findsOneWidget);
        expect(_sectionFolded(tester, 'machine_master'), isTrue);
        expect(_sectionFolded(tester, 'die_master'), isFalse);

        // Straight to the other die, the cursor still in the raw material:
        // one click, and the other masters stay folded through it.
        await tester.ensureVisible(_dieTab('OLD'));
        await tester.pump();
        await tester.tap(_dieTab('OLD'));
        for (var i = 0; i < 6; i += 1) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(_dieTab('NEW'), findsOneWidget);
          expect(
            _sectionFolded(tester, 'machine_master'),
            isTrue,
            reason: 'no unfold and fold between two dies (frame $i)',
          );
        }
        expect(_rawTitle(tester), 'Raw material · OLD');
        await _pickRawDie(tester, 'NEW');
        expect(_rawTitle(tester), 'Raw material · NEW');

        // The OLD die has no plan yet: a blank one, asking for its form.
        await _pickRawDie(tester, 'OLD');
        expect(_dieTab('NEW'), findsOneWidget);
        expect(panel().baseline.materialGrade, '');
        expect(panel().baseline.formChosen, isFalse);
        await _pickSheetForm(tester);
        await tester.runAsync(() async {
          panel().onSave(
            panel().baseline.copyWith(materialGrade: 'D-OLD', formChosen: true),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        expect(repo.savedDiePlans.single.$1, 500);
        expect(repo.savedDiePlans.single.$2, 30);
        expect(repo.savedDiePlans.single.$3.materialGrade, 'D-OLD');
        expect(
          repo.updated,
          isEmpty,
          reason: 'the part\'s own plan is left alone',
        );

        // The cursor out of the raw material: every die back, the masters
        // open again.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        await tester.pump();
        expect(_dieTab('NEW'), findsOneWidget);
        expect(_sectionFolded(tester, 'machine_master'), isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Express edit: the only die opens before its plan is read, and shows '
      'the plan once it is',
      (tester) async {
        // Owner, 2026-12-04: "if I click express edit for MS patti no. 1
        // #298 then I don't see the changes for raw material". The die tab
        // opened at once, its panel was built empty, and an editing panel
        // does not take the plan that lands after.
        final patti = _item(
          id: 298,
          name: 'Patti',
          groupId: 11,
          dies: const [
            ItemDieLink(
              id: '48',
              toolCode: 'CDADPM23G1SFH1',
              dieType: 'cutting',
              linerSizeNm: 87000000,
            ),
          ],
        );
        final repo = _SlowPlansRepository([patti]);
        repo.diePlans[298] = {
          48: PenPaperBaseline.blank()
              .copyWith(lastForm: RawForm.strip, formChosen: true)
              .withForm(
                RawForm.strip,
                const RawStockForm(widthNm: 87000000, widthUnit: 'mm'),
              ),
        };
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: repo,
          size: const Size(1700, 3200),
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        MasterDataPanel panel() =>
            tester.widget<MasterDataPanel>(find.byType(MasterDataPanel));
        expect(_rawTitle(tester), 'Raw material · CDADPM23G1SFH1');
        expect(
          panel().readOnly,
          isTrue,
          reason: 'nothing to type into until the saved plan is read',
        );

        repo.gate.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(panel().readOnly, isFalse);
        final width = find.descendant(
          of: find.byKey(const ValueKey<String>('strip-width')),
          matching: find.byType(TextField),
        );
        await tester.ensureVisible(width);
        expect(
          tester.widget<TextField>(width).controller!.text,
          '87',
          reason: 'the saved strip, on screen',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'a slow read shows the copy this computer kept (read only), then the '
      'server\'s plan',
      (tester) async {
        // Owner, 2026-12-04: "keep the recent a months data on client's
        // computer".
        final dir = Directory.systemTemp.createTempSync('paper-plans-');
        final store = DieRawPlanLocalStore.instance
          ..directory = dir
          ..namespace = 'test__1';
        addTearDown(() {
          store
            ..namespace = null
            ..directory = null;
          dir.deleteSync(recursive: true);
        });
        // Read off the disk outside the test clock, as a launch would have.
        await tester.runAsync(() => store.putAll(298, {
          48: PenPaperBaseline.blank()
              .copyWith(lastForm: RawForm.strip, formChosen: true)
              .withForm(
                RawForm.strip,
                const RawStockForm(widthNm: 80000000, widthUnit: 'mm'),
              ),
        }));
        final patti = _item(
          id: 298,
          name: 'Patti',
          groupId: 11,
          dies: const [ItemDieLink(id: '48', toolCode: 'CDADPM23G1SFH1')],
        );
        final repo = _SlowPlansRepository([patti]);
        repo.diePlans[298] = {
          48: PenPaperBaseline.blank()
              .copyWith(lastForm: RawForm.strip, formChosen: true)
              .withForm(
                RawForm.strip,
                const RawStockForm(widthNm: 87000000, widthUnit: 'mm'),
              ),
        };
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: repo,
          size: const Size(1700, 3200),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        MasterDataPanel panel() =>
            tester.widget<MasterDataPanel>(find.byType(MasterDataPanel));
        String width() => tester
            .widget<TextField>(
              find.descendant(
                of: find.byKey(const ValueKey<String>('strip-width')),
                matching: find.byType(TextField),
              ),
            )
            .controller!
            .text;
        expect(
          find.byKey(const ValueKey('raw_loading_cached')),
          findsOneWidget,
        );
        expect(panel().readOnly, isTrue, reason: 'a view until the server');
        expect(width(), '80', reason: 'this computer\'s copy, on screen');

        repo.gate.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.byKey(const ValueKey('raw_loading')), findsNothing);
        expect(panel().readOnly, isFalse);
        expect(width(), '87', reason: 'the server\'s plan replaces it');
        final kept = await tester.runAsync(() => store.read(298));
        expect(
          kept!.plans[48]!.formOf(RawForm.strip).widthNm,
          87000000,
          reason: 'and is what this computer keeps now',
        );
      },
    );

    testWidgets(
      'a slow or failed read: a loading cover, tries again until the plan '
      'is read, then the plan — never an empty plan to save over it',
      (tester) async {
        // Owner, 2026-12-04: "if the network is slow then show a loading
        // animation and fetch that data till then".
        final patti = _item(
          id: 298,
          name: 'Patti',
          groupId: 11,
          dies: const [ItemDieLink(id: '48', toolCode: 'CDADPM23G1SFH1')],
        );
        final repo = _SlowPlansRepository([patti])..refuse = true;
        repo.diePlans[298] = {
          48: PenPaperBaseline.blank()
              .copyWith(lastForm: RawForm.strip, formChosen: true)
              .withForm(
                RawForm.strip,
                const RawStockForm(widthNm: 87000000, widthUnit: 'mm'),
              ),
        };
        repo.gate.complete();
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: repo,
          size: const Size(1700, 3200),
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        MasterDataPanel panel() =>
            tester.widget<MasterDataPanel>(find.byType(MasterDataPanel));
        expect(_rawTitle(tester), 'Raw material · CDADPM23G1SFH1');
        expect(find.byKey(const ValueKey('raw_loading')), findsOneWidget);
        expect(panel().readOnly, isTrue);
        expect(
          find.byKey(const ValueKey('raw_loading_retry')),
          findsOneWidget,
          reason: 'says it is trying again',
        );

        // Still failing: still covered, still trying, nothing saved.
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const ValueKey('raw_loading')), findsOneWidget);
        expect(repo.savedDiePlans, isEmpty);

        // The connection comes back: the next try reads the plan.
        repo.refuse = false;
        await tester.pump(const Duration(seconds: 3));
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.byKey(const ValueKey('raw_loading')), findsNothing);
        expect(panel().readOnly, isFalse);
        final width = find.descendant(
          of: find.byKey(const ValueKey<String>('strip-width')),
          matching: find.byType(TextField),
        );
        await tester.ensureVisible(width);
        expect(tester.widget<TextField>(width).controller!.text, '87');
        expect(repo.savedDiePlans, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Save Die keeps that die open — its raw material stays on screen',
      (tester) async {
        // Owner, 2026-12-04 (production, part #300): "I just saved raw
        // material data, but when I come back … data is wiped out". The plan
        // was saved (three PUTs, all in the database); Save Die closed the
        // die's tab, so the raw panel fell back to the part's own, empty
        // plan.
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [
            ItemDieLink(
              id: '52',
              toolCode: 'CDADPB23G1SFH2-3',
              dieType: 'cutting',
              linerSizeNm: 59500000,
            ),
          ],
        );
        final repo = _FakeItemRepository([patti]);
        repo.diePlans[500] = {
          52: PenPaperBaseline.blank().copyWith(
            materialGrade: '2nd',
            formChosen: true,
          ),
        };
        final sent = <DieSheetDraft>[];
        AppFlowHooks.createDieFromSheet = (context, draft) async {
          sent.add(draft);
          return const DieCreateOutcome.created(
            CreatedRecord(id: '52', title: 'CDADPB23G1SFH2-3'),
          );
        };
        addTearDown(() => AppFlowHooks.createDieFromSheet = null);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: repo,
          size: const Size(1700, 3200),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        await tester.pump();
        MasterDataPanel panel() =>
            tester.widget<MasterDataPanel>(find.byType(MasterDataPanel));
        // The only die opened by itself, and its raw material with it.
        expect(_rawTitle(tester), 'Raw material · CDADPB23G1SFH2-3');
        expect(panel().baseline.materialGrade, '2nd');

        // A die field corrected, then Save Die.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        final save = find.text('Save Die');
        await tester.ensureVisible(save);
        await tester.tap(save);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(sent.single.dieId, '52', reason: 'saved as the same die');
        expect(
          _rawTitle(tester),
          'Raw material · CDADPB23G1SFH2-3',
          reason: 'the die just saved is still the open one',
        );
        expect(panel().baseline.materialGrade, '2nd');
        expect(panel().readOnly, isFalse);
        expect(_dieTab('CDADPB23G1SFH2-3'), findsOneWidget);
        expect(find.text('Die CDADPB23G1SFH2-3 is saved.'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'a NEW die saved on the item sheet opens, with its raw material',
      (tester) async {
        AppFlowHooks.createDieFromSheet = (context, draft) async =>
            const DieCreateOutcome.created(CreatedRecord(id: '31', title: 'D'));
        addTearDown(() => AppFlowHooks.createDieFromSheet = null);
        final patti = _item(id: 500, name: 'Patti', groupId: 11);
        final repo = _DieLinkingRepository([patti]);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: repo,
          size: const Size(1700, 3200),
        );
        await tester.pump(const Duration(milliseconds: 50));
        MasterDataPanel panel() =>
            tester.widget<MasterDataPanel>(find.byType(MasterDataPanel));
        expect(panel().readOnly, isTrue, reason: 'no die yet');

        await tester.tap(
          find
              .descendant(
                of: find.byType(PartDieSection),
                matching: find.text('Cutting'),
              )
              .first,
        );
        await tester.pump();
        await tester.runAsync(() async {
          await tester.tap(find.byKey(const ValueKey('quick-entry-add-die')));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(
          panel().readOnly,
          isFalse,
          reason: 'the new die is the open one; its raw material is typed',
        );
        expect(_rawTitle(tester), startsWith('Raw material · '));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'another die tab neither saves nor overwrites: what was typed is held, '
      'and back with its tab',
      (tester) async {
        // Owner, 2026-12-04: "don't overwrite or automatically save current
        // data if another die is selected".
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [
            ItemDieLink(id: '30', toolCode: 'OLD'),
            ItemDieLink(id: '31', toolCode: 'NEW'),
          ],
        );
        final repo = _FakeItemRepository([patti]);
        var diesWritten = 0;
        AppFlowHooks.createDieFromSheet = (context, draft) async {
          diesWritten += 1;
          throw UnimplementedError('nothing is saved in this test');
        };
        addTearDown(() => AppFlowHooks.createDieFromSheet = null);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: repo,
          size: const Size(1700, 3200),
        );
        await tester.pump(const Duration(milliseconds: 50));
        MasterDataPanel panel() =>
            tester.widget<MasterDataPanel>(find.byType(MasterDataPanel));
        bool tabUnsaved(String code) => find
            .descendant(of: _dieTab(code), matching: find.byTooltip('Not saved yet'))
            .evaluate()
            .isNotEmpty;

        // OLD: a form picked in its raw material, and its liner typed over.
        await _pickRawDie(tester, 'OLD');
        await _pickSheetForm(tester);
        // The panel reports a working copy that differs from the record.
        panel().onDirtyChanged!(true);
        await tester.pump();
        expect(find.byKey(const ValueKey('raw_unsaved')), findsOneWidget);
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        await tester.pump();
        final liner = find.byKey(const ValueKey('quick-entry-die-liner-field'));
        await _pickOrType(tester, 'quick-entry-die-liner-field', '125');
        bool linerShows(String v) => find
            .descendant(of: liner, matching: find.text(v))
            .evaluate()
            .isNotEmpty;
        expect(linerShows('125'), isTrue);

        // NEW: nothing asked, nothing saved, nothing of OLD's on screen.
        await _pickRawDie(tester, 'NEW');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        expect(find.text('Leave this raw sheet unsaved?'), findsNothing);
        expect(repo.savedDiePlans, isEmpty, reason: 'never saved by a switch');
        expect(diesWritten, 0);
        expect(_rawTitle(tester), 'Raw material · NEW');
        expect(panel().baseline.formChosen, isFalse, reason: 'NEW\'s own');
        expect(find.byKey(const ValueKey('raw_unsaved')), findsNothing);
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        await tester.pump();
        expect(
          linerShows('125'),
          isFalse,
          reason: 'NEW\'s liner, not what was typed on OLD',
        );
        expect(tabUnsaved('OLD'), isTrue, reason: 'OLD says it holds edits');

        // Back to OLD: both edits as they were left, still unsaved.
        await _pickRawDie(tester, 'OLD');
        expect(panel().baseline.formChosen, isTrue);
        expect(find.byKey(const ValueKey('raw_unsaved')), findsOneWidget);
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        await tester.pump();
        expect(linerShows('125'), isTrue, reason: 'OLD\'s typed liner kept');
        expect(repo.savedDiePlans, isEmpty);
        expect(diesWritten, 0);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Save Part, Company, Die and Machine end at one column, photos shown',
      (tester) async {
        // Owner, 2026-11-25 (a screenshot with a line drawn down it): Save Die
        // sat left of the die's photo tile, out of line with Save Company.
        AppFlowHooks.createDieFromSheet = (context, draft) async =>
            const DieCreateOutcome.created(CreatedRecord(id: '31', title: 'D'));
        AppFlowHooks.createMachineFromSheet = (context, draft) async =>
            const MachineCreateOutcome.created(
              CreatedRecord(id: '41', title: 'M'),
            );
        addTearDown(() {
          AppFlowHooks.createDieFromSheet = null;
          AppFlowHooks.createMachineFromSheet = null;
        });
        final routes = ProcessRouteService(baseUrl: '', useMockResponses: true);
        await routes.save(500, const [
          RouteStep(stageId: 1, seq: 1, stageCode: 'die', stageName: 'Die'),
        ]);
        final photos = EntityPhotosProvider(
          repository: EntityPhotoRepository(
            baseUrl: '',
            useMockResponses: true,
          ),
        );
        addTearDown(photos.dispose);
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [ItemDieLink(id: '31', toolCode: 'NEW')],
          developedFor: DevelopedFor(
            kind: DevelopedForKind.client,
            clientId: 5,
            companyName: 'Gold Medal',
            at: DateTime(2026, 5, 15),
          ),
        );
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
          photos: photos,
          routes: routes,
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        expect(find.text('Die photos'), findsOneWidget);
        expect(find.text('Machine photos'), findsOneWidget);

        double right(String key) =>
            tester.getTopRight(find.byKey(ValueKey<String>(key))).dx;
        // A saved part shows Edit where its Save Part is, in the same place.
        final part = right('row_edit_0');
        for (final key in [
          'deal_edit',
          'quick-entry-add-die',
          'quick-entry-add-machine',
          'route_card_open',
        ]) {
          expect(right(key), closeTo(part, 1), reason: key);
        }
        // Open, the route's Save in the same column.
        await tester.ensureVisible(
          find.byKey(const ValueKey<String>('route_card_open')),
        );
        await tester.tap(find.byKey(const ValueKey<String>('route_card_open')));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        expect(right('route_save'), closeTo(part, 1), reason: 'route_save');
      },
    );

    testWidgets(
      'Save Die and Save Machine go up onto their last line of fields',
      (tester) async {
        // Owner, 2026-11-25: "shift Save Die and Save Machine a little above
        // to save space" — beside Arrived, beside Die Type.
        AppFlowHooks.createDieFromSheet = (context, draft) async =>
            const DieCreateOutcome.created(CreatedRecord(id: '31', title: 'D'));
        AppFlowHooks.createMachineFromSheet = (context, draft) async =>
            const MachineCreateOutcome.created(
              CreatedRecord(id: '41', title: 'M'),
            );
        addTearDown(() {
          AppFlowHooks.createDieFromSheet = null;
          AppFlowHooks.createMachineFromSheet = null;
        });
        final photos = EntityPhotosProvider(
          repository: EntityPhotoRepository(
            baseUrl: '',
            useMockResponses: true,
          ),
        );
        addTearDown(photos.dispose);
        final patti = _item(id: 500, name: 'Patti', groupId: 11);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
          photos: photos,
        );
        await tester.pump(const Duration(milliseconds: 50));
        final rows = tester
            .renderObjectList<RenderTuckedSaveRow>(find.byType(TuckedSaveRow))
            .toList();
        expect(rows, hasLength(2));
        // The die's last line (… Ordered, Arrived) leaves room: up beside it.
        final die = find.byKey(const ValueKey('quick-entry-add-die'));
        final arrived = find
            .byKey(const ValueKey('quick-entry-die-date-in-field'))
            .first;
        expect(rows.first.tucked, isTrue, reason: 'room after Arrived');
        expect(
          tester.getCenter(die).dy,
          closeTo(tester.getCenter(arrived).dy, 4),
          reason: 'Save Die on the Arrived line',
        );
        expect(
          tester.getTopLeft(die).dx,
          greaterThan(tester.getTopRight(arrived).dx),
        );
        // Whichever way each went, it is never drawn over its last field.
        for (final (save, last) in [
          ('quick-entry-add-die', 'quick-entry-die-date-in-field'),
          ('quick-entry-add-machine', 'quick-entry-machine-feed-field'),
        ]) {
          final a = tester.getRect(find.byKey(ValueKey<String>(save)));
          final b = tester.getRect(find.byKey(ValueKey<String>(last)).first);
          expect(a.overlaps(b), isFalse, reason: '$save clear of $last');
        }

        // A narrow window: no room beside — under the fields, never on them.
        tester.view.physicalSize = const Size(1000, 3200);
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        for (final (save, last) in [
          ('quick-entry-add-die', 'quick-entry-die-date-in-field'),
          ('quick-entry-add-machine', 'quick-entry-machine-feed-field'),
        ]) {
          final a = tester.getRect(find.byKey(ValueKey<String>(save)));
          final b = tester.getRect(find.byKey(ValueKey<String>(last)).first);
          expect(
            a.overlaps(b),
            isFalse,
            reason: '$save clear of $last, narrow',
          );
        }
      },
    );

    testWidgets('a part with no dies: raw material view only, no Select die, no '
        'warning', (tester) async {
      final patti = _item(id: 500, name: 'Patti', groupId: 11);
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: _FakeItemRepository([patti]),
        size: const Size(1700, 3200),
      );
      expect(find.byKey(const ValueKey('raw_die_menu')), findsNothing);
      expect(find.text('Select a die first'), findsNothing);
      expect(
        tester.widget<MasterDataPanel>(find.byType(MasterDataPanel)).readOnly,
        isTrue,
      );
      expect(_rawTitle(tester), 'Raw material');
      final order =
          (tester.state(find.byType(ItemMasterSheetScreen)) as dynamic)
                  .keyboardStepIds
              as List<Object>;
      expect(order, isNot(contains('raw_material_die')));
    });

    testWidgets(
      'a folded Routing says what the route is, as the other masters do',
      (tester) async {
        final patti = _item(id: 500, name: 'Patti', groupId: 11);
        final routes = ProcessRouteService(baseUrl: '', useMockResponses: true);
        await routes.save(500, const [
          RouteStep(stageId: 1, seq: 1, stageCode: 'die', stageName: 'Die'),
          RouteStep(
            stageId: 2,
            seq: 2,
            stageCode: 'shearing',
            stageName: 'Shearing',
          ),
        ]);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
          routes: routes,
          foldedOnOpen: const {'routing'},
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();

        final line = tester
            .widget<Text>(
              find
                  .descendant(
                    of: find.byKey(const ValueKey('section_summary_routing')),
                    matching: find.byType(Text),
                  )
                  .first,
            )
            .textSpan!
            .toPlainText();
        expect(line, contains('Route'));
        expect(line, contains('Version v1'));
        expect(line, contains('2 stages Die → Shearing'));
        expect(line, isNot(contains('No route yet')));
      },
    );

    testWidgets(
      'stages laid out but not saved still show on a folded Routing',
      (tester) async {
        final patti = _item(id: 500, name: 'Patti', groupId: 11);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
          routes: ProcessRouteService(baseUrl: '', useMockResponses: true),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        final author = find
            .ancestor(
              of: find.text('Author route'),
              matching: find.byType(AppButton),
            )
            .first;
        await tester.ensureVisible(author);
        await tester.tap(author);
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        await tester.ensureVisible(
          find.byKey(const ValueKey('route_add_step')),
        );
        await tester.tap(find.byKey(const ValueKey('route_add_step')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        // The new step's stage list opened by itself; Escape keeps its stage.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        await tester.tap(find.byKey(const ValueKey('section_toggle_routing')));
        await tester.pump();
        final line = tester
            .widget<Text>(
              find
                  .descendant(
                    of: find.byKey(const ValueKey('section_summary_routing')),
                    matching: find.byType(Text),
                  )
                  .first,
            )
            .textSpan!
            .toPlainText();
        expect(line, contains('Route not saved yet'));
        expect(line, contains('Stages '));
      },
    );

    testWidgets(
      'a die picked, typed pieces, Save: the pieces are in its raw sheet',
      (tester) async {
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [ItemDieLink(id: '31', toolCode: 'D1')],
        );
        final repo = _FakeItemRepository([patti]);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: repo,
          size: const Size(1700, 3200),
        );
        expect(
          tester.widget<MasterDataPanel>(find.byType(MasterDataPanel)).itemName,
          // With its Part No (owner, 2026-11-25: "Patti No. 1").
          'Patti No. 48',
          reason: 'the part, not a guess from the cursor row',
        );

        // Read only, the footer offers the way in where the Save would be.
        await _pickRawDie(tester, 'D1');
        await _pickSheetForm(tester);
        expect(
          tester.widget<MasterDataPanel>(find.byType(MasterDataPanel)).readOnly,
          isFalse,
        );

        await tester.ensureVisible(find.text('Material data'));
        await tester.pump();
        await tester.tap(find.text('Material data'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('material-output-pieces')),
          '2900',
        );
        await tester.pump();

        await tester.runAsync(() async {
          await tester.tap(find.byKey(const ValueKey('master-data-save')));
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        final row = repo.savedDiePlans.single.$3.stageReconciliations.single;
        expect(row.outputPieces, 2900);
        // The part as the review names it: with its Part No.
        expect(row.outputLabel, 'Patti No. 48');
        expect(
          tester.widget<MasterDataPanel>(find.byType(MasterDataPanel)).readOnly,
          isFalse,
          reason: 'no edit mode to leave: the die picked keeps it open',
        );
        expect(find.byKey(const ValueKey('raw_unsaved')), findsNothing);
      },
    );

    testWidgets(
      'the raw sheet names the part\'s own Alloy, not one of its own',
      (tester) async {
        ItemVariationNodeDefinition node(
          int id,
          String name, {
          ItemVariationNodeKind kind = ItemVariationNodeKind.property,
          int? parent,
          List<ItemVariationNodeDefinition> children = const [],
        }) => ItemVariationNodeDefinition(
          id: id,
          itemId: 500,
          parentNodeId: parent,
          kind: kind,
          name: name,
          displayName: name,
          position: 0,
          isArchived: false,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          children: children,
          inputType: kind == ItemVariationNodeKind.property
              ? 'Material'
              : 'Text',
        );
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          variationTree: [
            node(
              10,
              'Alloy',
              children: [
                node(
                  11,
                  'Brass',
                  kind: ItemVariationNodeKind.value,
                  parent: 10,
                ),
              ],
            ),
          ],
        );
        final repo = _FakeItemRepository([patti]);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: repo,
          size: const Size(1700, 3200),
        );
        final panel = tester.widget<MasterDataPanel>(
          find.byType(MasterDataPanel),
        );
        expect(panel.alloy, 'Brass');
        expect(
          panel.materials,
          isEmpty,
          reason: 'no picker of its own: alloy is changed in its column',
        );
      },
    );

    // Owner, 2026-11-25: "Part No 1 is already used within action › dolly ›
    // patti. The last one is 1 — here in this second instance alloy was
    // changed, then also it was hard to save it."
    testWidgets(
      'another alloy on an opened Patti, "Make a new part": it takes the next Part No and saves',
      (tester) async {
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          variationTree: [
            ItemVariationNodeDefinition(
              id: 10,
              itemId: 500,
              parentNodeId: null,
              kind: ItemVariationNodeKind.property,
              name: 'Alloy',
              displayName: 'Alloy',
              inputType: 'Material',
              position: 0,
              isArchived: false,
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026),
              children: [
                ItemVariationNodeDefinition(
                  id: 11,
                  itemId: 500,
                  parentNodeId: 10,
                  kind: ItemVariationNodeKind.value,
                  name: 'Brass',
                  displayName: 'Brass',
                  position: 0,
                  isArchived: false,
                  createdAt: DateTime(2026),
                  updatedAt: DateTime(2026),
                  children: const [],
                ),
              ],
            ),
          ],
        );
        final repo = _FakeItemRepository([patti]);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: repo,
          size: const Size(1700, 3200),
        );
        final sheet = tester
            .widget<PartRowsForm>(find.byType(PartRowsForm))
            .sheet;
        final alloy = sheet.sheetDef.columnBoundTo(
          SheetBindsTo.variation('Alloy'),
        )!;
        // Opened for editing, as a person does, then another alloy.
        await tester.ensureVisible(find.byKey(const ValueKey('row_edit_0')));
        await tester.tap(find.byKey(const ValueKey('row_edit_0')));
        await tester.pump();
        sheet.updateValue(
          alloy.id,
          CellValue(
            columnId: alloy.id,
            optionLabel: 'Steel',
            textValue: 'Steel',
          ),
        );
        await tester.pump();

        await tester.runAsync(() async {
          await tester.tap(find.byKey(const ValueKey('row_save_0')));
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        expect(find.byKey(const Key('identity_make_new_part')), findsOneWidget);
        await tester.runAsync(() async {
          await tester.tap(find.byKey(const Key('identity_make_new_part')));
          await Future<void>.delayed(const Duration(milliseconds: 80));
        });
        await tester.pump();
        expect(
          repo.created,
          hasLength(1),
          reason: 'the second Patti is saved, first time',
        );
        expect(
          repo.created.single.partNo,
          anyOf(isNull, 49),
          reason:
              'the next number, or none for the server to stamp — never the opened one\'s 48',
        );
      },
    );

    testWidgets(
      'a property can be cleared on its line, and the save takes it off',
      (tester) async {
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          variationTree: [
            ItemVariationNodeDefinition(
              id: 10,
              itemId: 500,
              parentNodeId: null,
              kind: ItemVariationNodeKind.property,
              name: 'Alloy',
              displayName: 'Alloy',
              inputType: 'Material',
              position: 0,
              isArchived: false,
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026),
              children: [
                ItemVariationNodeDefinition(
                  id: 11,
                  itemId: 500,
                  parentNodeId: 10,
                  kind: ItemVariationNodeKind.value,
                  name: 'Brass',
                  displayName: 'Brass',
                  position: 0,
                  isArchived: false,
                  createdAt: DateTime(2026),
                  updatedAt: DateTime(2026),
                  children: const [],
                ),
              ],
            ),
          ],
        );
        final repo = _FakeItemRepository([patti]);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: repo,
          size: const Size(1700, 3200),
        );
        // No × in the box (owner, 2026-11-27): Alloy is emptied from its own
        // list, "Clear Alloy" at the top.
        expect(find.byKey(const ValueKey('property_clear_6_0')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('row_edit_0')));
        await tester.pump();
        expect(find.byKey(const ValueKey('property_clear_6_0')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('cell_item_0_6')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.byKey(const ValueKey('sheet_option_clear_6')));
        await tester.pump();

        await tester.runAsync(() async {
          await tester.tap(find.byKey(const ValueKey('row_save_0')));
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        // Alloy is part of what makes Patti this part: taking it off is asked.
        expect(find.byKey(const Key('identity_change_dialog')), findsOneWidget);
        expect(find.text('Alloy: Brass  →  —'), findsOneWidget);
        await tester.runAsync(() async {
          await tester.tap(find.byKey(const Key('identity_change_this_part')));
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        expect(
          repo.updated.last.variationTree,
          isEmpty,
          reason: 'the cleared Alloy comes off the part',
        );
      },
    );

    testWidgets(
      'the raw panel\'s thickness is the part\'s Thickness cell, both '
      'ways, and saves with the plan',
      (tester) async {
        ItemVariationNodeDefinition node(
          int id,
          String name, {
          ItemVariationNodeKind kind = ItemVariationNodeKind.property,
          int? parent,
          List<ItemVariationNodeDefinition> children = const [],
        }) => ItemVariationNodeDefinition(
          id: id,
          itemId: 500,
          parentNodeId: parent,
          kind: kind,
          name: name,
          displayName: name,
          position: 0,
          isArchived: false,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          children: children,
          inputType: kind == ItemVariationNodeKind.property ? 'Gauge' : 'Text',
        );
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [ItemDieLink(id: '31', toolCode: 'D1')],
          variationTree: [
            node(
              10,
              'Thickness',
              children: [
                node(
                  11,
                  '18 Gauge',
                  kind: ItemVariationNodeKind.value,
                  parent: 10,
                ),
              ],
            ),
          ],
        );
        final repo = _FakeItemRepository([patti]);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: repo,
          size: const Size(1700, 3200),
        );
        MasterDataPanel panel() =>
            tester.widget<MasterDataPanel>(find.byType(MasterDataPanel));
        expect(panel().thickness, '18 Gauge');
        expect(panel().grade, '', reason: 'no Grade column on this sheet yet');

        await _pickRawDie(tester, 'D1');
        await _pickSheetForm(tester);
        // Typed in the panel: the part's cell takes it, in its own words.
        panel().onThicknessChanged!('1.2 mm');
        await tester.pump();
        expect(panel().thickness, '1.2 mm');
        // A gauge is the gauge option itself.
        panel().onThicknessChanged!('20 Gauge');
        await tester.pump();
        expect(panel().thickness, '20 Gauge');

        await tester.runAsync(() async {
          await tester.tap(find.byKey(const ValueKey('master-data-save')));
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        // Another thickness is usually another part: asked before it is saved
        // over this one.
        expect(find.text('Thickness: 18 Gauge  →  20 Gauge'), findsOneWidget);
        await tester.runAsync(() async {
          await tester.tap(find.byKey(const Key('identity_change_this_part')));
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        // The row went first, carrying the new thickness; then the plan.
        final rowSave = repo.updated.firstWhere(
          (input) => input.variationTree.isNotEmpty,
        );
        final thickness = rowSave.variationTree
            .firstWhere((n) => n.name == 'Thickness')
            .children
            .single
            .name;
        expect(thickness, '20 Gauge');
        expect(repo.savedDiePlans.single.$3, isNotNull);
      },
    );

    testWidgets(
      'another thickness on an opened Patti, "Make a new part": a whole new '
      'Patti — not the old one\'s Developed For, not its raw plan — and the '
      'old one untouched',
      (tester) async {
        ItemVariationNodeDefinition node(
          int id,
          String name, {
          ItemVariationNodeKind kind = ItemVariationNodeKind.property,
          int? parent,
          List<ItemVariationNodeDefinition> children = const [],
        }) => ItemVariationNodeDefinition(
          id: id,
          itemId: 500,
          parentNodeId: parent,
          kind: kind,
          name: name,
          displayName: name,
          position: 0,
          isArchived: false,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          children: children,
          inputType: kind == ItemVariationNodeKind.property ? 'Gauge' : 'Text',
        );
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [ItemDieLink(id: '31', toolCode: 'D1')],
          // The opened part was developed for a client.
          developedFor: DevelopedFor(
            kind: DevelopedForKind.client,
            clientId: 5,
            companyName: 'Gold Medal',
            at: DateTime.utc(2026, 11, 3, 9, 15),
          ),
          variationTree: [
            node(
              10,
              'Thickness',
              children: [
                node(
                  11,
                  '18 Gauge',
                  kind: ItemVariationNodeKind.value,
                  parent: 10,
                ),
              ],
            ),
          ],
        );
        final repo = _FakeItemRepository([patti]);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: repo,
          size: const Size(1700, 3200),
        );
        MasterDataPanel panel() =>
            tester.widget<MasterDataPanel>(find.byType(MasterDataPanel));

        await _pickRawDie(tester, 'D1');
        await _pickSheetForm(tester);
        panel().onThicknessChanged!('20 Gauge');
        await tester.pump();
        await tester.runAsync(() async {
          await tester.tap(find.byKey(const ValueKey('master-data-save')));
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        expect(find.byKey(const Key('identity_make_new_part')), findsOneWidget);
        await tester.runAsync(() async {
          await tester.tap(find.byKey(const Key('identity_make_new_part')));
          await Future<void>.delayed(const Duration(milliseconds: 80));
        });
        await tester.pump();

        expect(repo.created, hasLength(1), reason: 'a second Patti');
        final made = repo.created.single;
        expect(made.name, 'Patti');
        expect(
          made.variationTree
              .firstWhere((n) => n.name == 'Thickness')
              .children
              .single
              .name,
          '20 Gauge',
        );
        expect(
          repo.updated.where((u) => u.id == 500),
          isEmpty,
          reason:
              'the 18 Gauge Patti on file is not touched — not its '
              'thickness, and not the raw plan typed for the new one',
        );
        final kind = made.developedFor?.kind;
        expect(
          made.developedFor?.clientId,
          isNull,
          reason: 'Gold Medal was the old Patti\'s client',
        );
        expect(
          kind == null || kind == DevelopedForKind.none,
          isTrue,
          reason: 'a whole new Patti starts with no Developed For (was $kind)',
        );
        expect(
          repo.updated,
          isEmpty,
          reason:
              'no raw plan saved anywhere: the one shown was the old Patti\'s, '
              'and the old Patti itself is not touched',
        );
        expect(repo.savedDiePlans, isEmpty);
        expect(find.textContaining('Its raw sheet starts empty'), findsWidgets);
      },
    );
    testWidgets(
      'another thickness on an opened Patti, Cancel: nothing is saved, the raw '
      'plan included',
      (tester) async {
        ItemVariationNodeDefinition node(
          int id,
          String name, {
          ItemVariationNodeKind kind = ItemVariationNodeKind.property,
          int? parent,
          List<ItemVariationNodeDefinition> children = const [],
        }) => ItemVariationNodeDefinition(
          id: id,
          itemId: 500,
          parentNodeId: parent,
          kind: kind,
          name: name,
          displayName: name,
          position: 0,
          isArchived: false,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          children: children,
          inputType: kind == ItemVariationNodeKind.property ? 'Gauge' : 'Text',
        );
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [ItemDieLink(id: '31', toolCode: 'D1')],
          variationTree: [
            node(
              10,
              'Thickness',
              children: [
                node(
                  11,
                  '18 Gauge',
                  kind: ItemVariationNodeKind.value,
                  parent: 10,
                ),
              ],
            ),
          ],
        );
        final repo = _FakeItemRepository([patti]);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: repo,
          size: const Size(1700, 3200),
        );
        MasterDataPanel panel() =>
            tester.widget<MasterDataPanel>(find.byType(MasterDataPanel));

        await _pickRawDie(tester, 'D1');
        await _pickSheetForm(tester);
        panel().onThicknessChanged!('20 Gauge');
        await tester.pump();
        await tester.runAsync(() async {
          await tester.tap(find.byKey(const ValueKey('master-data-save')));
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        expect(find.byKey(const Key('identity_change_cancel')), findsOneWidget);
        await tester.runAsync(() async {
          await tester.tap(find.byKey(const Key('identity_change_cancel')));
          await Future<void>.delayed(const Duration(milliseconds: 80));
        });
        await tester.pump();

        expect(repo.created, isEmpty);
        expect(repo.updated, isEmpty, reason: 'not the part');
        expect(repo.savedDiePlans, isEmpty, reason: 'nor the die\'s raw plan');
        expect(find.byType(MasterDataPanel), findsOneWidget);
      },
    );

    testWidgets('selecting a saved row moves the sections onto its part', (
      tester,
    ) async {
      final patti = _item(
        id: 500,
        name: 'Patti',
        groupId: 11,
        partCode: 'SADP48',
      );
      final strip = _item(
        id: 501,
        name: 'Strip',
        groupId: 11,
        partCode: 'SADS49',
      );
      final repo = _FakeItemRepository([patti, strip]);
      await _pumpScreen(
        tester,
        initialItems: [patti, strip],
        repository: repo,
        size: const Size(1700, 3200),
      );
      // Rolled up while the part line has the cursor: there, not drawn.
      MasterDataPanel panel() => tester.widget<MasterDataPanel>(
        find.byType(MasterDataPanel, skipOffstage: false),
      );
      PartDieSection dies() =>
          tester.widget<PartDieSection>(find.byType(PartDieSection));
      expect(panel().itemName, 'Patti No. 48');
      expect(find.textContaining('SAVED #500'), findsOneWidget);

      // A saved row is closed, but a tap still selects it.
      await tester.tap(find.text('Strip').first);
      await tester.pump();
      expect(panel().itemName, 'Strip No. 48');
      expect(dies().part?.id, 501);
      expect(find.textContaining('SAVED #501'), findsOneWidget);
    });

    testWidgets('a die held on a new row stays with that row', (tester) async {
      final patti = _item(id: 500, name: 'Patti', groupId: 11);
      final repo = _FakeItemRepository([patti]);
      // Held dies are offered only where they can be made.
      AppFlowHooks.createDieFromSheet = (context, draft) async =>
          throw UnimplementedError('not saved in this test');
      addTearDown(() => AppFlowHooks.createDieFromSheet = null);
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: repo,
        size: const Size(1700, 3200),
      );
      PartDieSection dies() =>
          tester.widget<PartDieSection>(find.byType(PartDieSection));

      await tester.tap(find.byKey(const ValueKey('part_add_row')));
      await tester.pump();
      expect(dies().part, isNull, reason: 'a new row is a new part');
      dies().onStage(const DieSheetDraft(toolCode: 'D1', dieType: 'cutting'));
      await tester.pump();
      expect(dies().staged, hasLength(1));

      await tester.tap(find.text('Patti').first);
      await tester.pump();
      expect(dies().part?.id, 500);
      expect(dies().staged, isEmpty, reason: 'held for the other row');

      // Back to the new part by its tab: its line is not drawn while
      // another part's tab is open.
      expect(find.byKey(const ValueKey('cell_item_1_3')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('part_tab_1')));
      await tester.pump();
      expect(dies().staged.single.toolCode, 'D1');
    });

    testWidgets(
      'the die\'s type fills the machine\'s Die Type, never over a typed one',
      (tester) async {
        AppFlowHooks.createDieFromSheet = (context, draft) async =>
            const DieCreateOutcome.created(CreatedRecord(id: '31', title: 'D'));
        AppFlowHooks.createMachineFromSheet = (context, draft) async =>
            const MachineCreateOutcome.created(
              CreatedRecord(id: '41', title: 'M'),
            );
        addTearDown(() {
          AppFlowHooks.createDieFromSheet = null;
          AppFlowHooks.createMachineFromSheet = null;
        });
        final patti = _item(id: 500, name: 'Patti', groupId: 11);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
        );
        await tester.pump(const Duration(milliseconds: 50));
        Finder dieChip(String label) => find.descendant(
          of: find.byType(PartDieSection),
          matching: find.text(label),
        );
        String machineDieType() =>
            _pickText(tester, 'quick-entry-machine-feed-field');

        await tester.tap(dieChip('Cutting').first);
        await tester.pump();
        await tester.pump();
        expect(
          machineDieType(),
          'Cutting',
          reason: 'picked on the die, filled on the machine',
        );

        await tester.tap(dieChip('Bending').first);
        await tester.pump();
        await tester.pump();
        expect(
          machineDieType(),
          'Bending',
          reason: 'and follows it while untouched',
        );

        // Typed on the machine: the die no longer writes over it.
        await _pickOrType(
          tester,
          'quick-entry-machine-feed-field',
          'Progressive',
        );
        expect(machineDieType(), 'Progressive');
        await tester.tap(dieChip('Riveting').first);
        await tester.pump();
        await tester.pump();
        expect(machineDieType(), 'Progressive');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'a typed figure is never cut short in the die and machine forms',
      (tester) async {
        AppFlowHooks.createDieFromSheet = (context, draft) async =>
            const DieCreateOutcome.created(CreatedRecord(id: '31', title: 'D'));
        AppFlowHooks.createMachineFromSheet = (context, draft) async =>
            const MachineCreateOutcome.created(
              CreatedRecord(id: '41', title: 'M'),
            );
        addTearDown(() {
          AppFlowHooks.createDieFromSheet = null;
          AppFlowHooks.createMachineFromSheet = null;
        });
        final patti = _item(id: 500, name: 'Patti', groupId: 11);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
        );
        await tester.pump(const Duration(milliseconds: 50));
        // User, 2026-11-24: "when type 45.8 then i see … 4…".
        for (final (field, value) in const [
          ('quick-entry-die-liner-field', '45.8'),
          ('quick-entry-die-liner-field', '1250.375'),
          ('quick-entry-machine-make-field', 'Mayank Engineering'),
          ('quick-entry-machine-hours-field', '125000'),
          ('quick-entry-machine-strokes-field', '110'),
          ('quick-entry-machine-capacity-field', '250.5'),
        ]) {
          await _pickOrType(tester, field, value);
          final cut = <String>[];
          for (final section in [PartDieSection, PartMachineSection]) {
            for (final element
                in find
                    .descendant(
                      of: find.byType(section),
                      matching: find.byType(RichText),
                    )
                    .evaluate()) {
              final paragraph = element.renderObject! as RenderParagraph;
              if (paragraph.didExceedMaxLines) {
                cut.add(paragraph.text.toPlainText());
              }
            }
          }
          expect(
            cut,
            isEmpty,
            reason: 'after "$value" in $field, nothing is cut short',
          );
        }
      },
    );

    testWidgets('a die\'s Cavity sits beside No. of Sets and is sent with it', (
      tester,
    ) async {
      DieSheetDraft? sent;
      AppFlowHooks.createDieFromSheet = (context, draft) async {
        sent = draft;
        return const DieCreateOutcome.created(
          CreatedRecord(id: '31', title: 'D'),
        );
      };
      addTearDown(() => AppFlowHooks.createDieFromSheet = null);
      final patti = _item(id: 500, name: 'Patti', groupId: 11);
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: _FakeItemRepository([patti]),
        size: const Size(1700, 3200),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final sets = tester.getRect(
        find.byKey(const ValueKey('quick-entry-die-sets-field')),
      );
      final cavity = tester.getRect(
        find.byKey(const ValueKey('quick-entry-die-cavity-field')),
      );
      expect(cavity.top, closeTo(sets.top, 1), reason: 'on the same line');
      expect(
        cavity.left,
        greaterThan(sets.right),
        reason: 'beside it, after it',
      );

      await tester.tap(
        find
            .descendant(
              of: find.byType(PartDieSection),
              matching: find.text('Cutting'),
            )
            .first,
      );
      await tester.pump();
      await _pickOrType(tester, 'quick-entry-die-sets-field', '2');
      await _pickOrType(tester, 'quick-entry-die-cavity-field', '4');
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('quick-entry-add-die')));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
      expect(sent, isNotNull, reason: 'the die was sent');
      expect(sent!.noOfSet, 2);
      expect(sent!.numberOfCavities, 4);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'Routing is its own section, nested under Machines, and stays there',
      (tester) async {
        await _pumpScreen(tester, size: const Size(1700, 3200));
        // The cards, not their fold buttons: Routing has no drag handle, so
        // its button sits further left in its bar.
        Rect card(String id) => tester.getRect(
          find
              .ancestor(
                of: find.byKey(ValueKey<String>('section_toggle_$id')),
                matching: find.byWidgetPredicate(
                  (w) => w is Container && w.key is GlobalKey,
                ),
              )
              .first,
        );
        final machines = card('machine_master');
        final routing = card('routing');
        expect(
          routing.top,
          greaterThan(machines.top),
          reason: 'below the machines',
        );
        expect(
          routing.left,
          greaterThan(machines.left),
          reason: 'indented under them',
        );
        expect(
          find.byKey(const ValueKey('section_drag_routing')),
          findsNothing,
          reason: 'not moved about: it is the machines\' own',
        );
        expect(
          find.byKey(const ValueKey('section_drag_machine_master')),
          findsOneWidget,
        );
        expect(find.text('Routing'), findsWidgets);
        expect(find.byKey(const ValueKey('routing_step')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('a held die made but not attached stays held, and says so', (
      tester,
    ) async {
      var made = 0;
      AppFlowHooks.createDieFromSheet = (context, draft) async {
        made += 1;
        return DieCreateOutcome.created(
          CreatedRecord(id: 'die-$made', title: draft.toolCode),
        );
      };
      addTearDown(() => AppFlowHooks.createDieFromSheet = null);
      final repo = _FakeItemRepository([])..refuseDieLinks = true;
      await _pumpScreen(tester, repository: repo, size: const Size(1700, 3200));
      final sheet = tester
          .widget<PartRowsForm>(find.byType(PartRowsForm))
          .sheet;
      final def = sheet.sheetDef;
      final group = def.groupColumn!;
      final trunk = sheet.options.firstWhere((o) => o.columnId == group.id);
      sheet.updateValue(
        group.id,
        CellValue(
          columnId: group.id,
          optionId: trunk.id,
          optionLabel: trunk.label,
        ),
      );
      final type = def.columns.firstWhere((c) => c.parentId == group.id);
      final kind = sheet.options.firstWhere(
        (o) => o.columnId == type.id && o.parentOptionId == trunk.id,
      );
      sheet.updateValue(
        type.id,
        CellValue(
          columnId: type.id,
          optionId: kind.id,
          optionLabel: kind.label,
        ),
      );
      final name = def.itemColumn!;
      sheet.updateValue(
        name.id,
        CellValue(columnId: name.id, optionLabel: 'Lid', isNew: true),
      );
      tester
          .widget<PartDieSection>(find.byType(PartDieSection))
          .onStage(const DieSheetDraft(toolCode: 'D1', dieType: 'cutting'));
      await tester.pump();

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('row_save_0')));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
      await tester.pump();

      expect(repo.created, hasLength(1), reason: 'the part saved');
      expect(made, 1, reason: 'the die was made');
      expect(find.textContaining('made but not attached'), findsOneWidget);
      PartDieSection dies() =>
          tester.widget<PartDieSection>(find.byType(PartDieSection));
      expect(
        dies().staged.single.toolCode,
        'D1',
        reason: 'still held, so the leave warning still names it',
      );

      // Save part again — the held die's own row carries it — links the die
      // already made, without making a second one.
      repo.refuseDieLinks = false;
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('die_held_save_0')));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
      await tester.pump();
      expect(made, 1, reason: 'not made a second time');
      expect(repo.updated.last.dieIds, ['die-1']);
      expect(dies().staged, isEmpty);
    });

    testWidgets(
      'a blank line goes at once; one holding a die asks, and takes it',
      (tester) async {
        AppFlowHooks.createDieFromSheet = (context, draft) async =>
            throw UnimplementedError('not saved in this test');
        addTearDown(() => AppFlowHooks.createDieFromSheet = null);
        await _pumpScreen(tester, size: const Size(1700, 3200));
        final sheet = tester
            .widget<PartRowsForm>(find.byType(PartRowsForm))
            .sheet;

        // A blank second line: removed without a question.
        await tester.tap(find.byKey(const ValueKey('part_add_row')));
        await tester.pump();
        expect(sheet.rowCount, 2);
        await tester.tap(find.byKey(const ValueKey('row_remove_1')));
        await tester.pump();
        expect(find.byType(AlertDialog), findsNothing);
        expect(sheet.rowCount, 1);

        // A second line holding a die: asked first.
        await tester.tap(find.byKey(const ValueKey('part_add_row')));
        await tester.pump();
        PartDieSection dies() =>
            tester.widget<PartDieSection>(find.byType(PartDieSection));
        dies().onStage(const DieSheetDraft(toolCode: 'D1', dieType: 'cutting'));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('row_remove_1')));
        await tester.pumpAndSettle();
        expect(find.text('Remove part 2?'), findsOneWidget);
        expect(find.textContaining('1 die waiting for it'), findsOneWidget);

        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(sheet.rowCount, 2, reason: 'Cancel keeps the line');
        expect(dies().staged, hasLength(1), reason: 'and its die');

        await tester.tap(find.byKey(const ValueKey('row_remove_1')));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
        await tester.pumpAndSettle();
        expect(sheet.rowCount, 1);

        // Nothing is left held for a line that is gone.
        await tester.tap(find.byTooltip('Back').first);
        await tester.pumpAndSettle();
        expect(find.text('Leave with unsaved work?'), findsNothing);
      },
    );

    testWidgets(
      'opening a saved die\'s tab is not unsaved work; changing it is',
      (tester) async {
        AppFlowHooks.createDieFromSheet = (context, draft) async =>
            throw UnimplementedError('not saved in this test');
        addTearDown(() => AppFlowHooks.createDieFromSheet = null);
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [ItemDieLink(id: '31', toolCode: 'PGESP1', noOfSet: 4)],
        );
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
        );
        await tester.ensureVisible(find.byKey(const ValueKey('die_tab_31')));
        await tester.tap(find.byKey(const ValueKey('die_tab_31')));
        // The section reports after the frame; the screen then rebuilds.
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump();
        expect(find.byKey(const ValueKey('die_tab_selected')), findsOneWidget);

        // Only looked at: leaving does not ask (it kept the sheet open).
        await tester.tap(find.byTooltip('Back').first);
        await tester.pump();
        await tester.pump();
        expect(find.text('Leave with unsaved work?'), findsNothing);
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'picking a saved part\'s name on a new line names that line; nothing moves',
      (tester) async {
        AppFlowHooks.createDieFromSheet = (context, draft) async =>
            throw UnimplementedError('not saved in this test');
        addTearDown(() => AppFlowHooks.createDieFromSheet = null);
        final patti = _item(id: 500, name: 'Patti', groupId: 11);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
        );
        final sheet = tester
            .widget<PartRowsForm>(find.byType(PartRowsForm))
            .sheet;
        await tester.tap(find.byKey(const ValueKey('part_add_row')));
        await tester.pump();
        tester
            .widget<PartDieSection>(find.byType(PartDieSection))
            .onStage(const DieSheetDraft(toolCode: 'D1', dieType: 'cutting'));
        await tester.pump();

        final name = sheet.sheetDef.itemColumn!;
        final existing = sheet.options.firstWhere(
          (o) => o.columnId == name.id && o.label == 'Patti',
        );
        sheet.setOption(name.id, existing, row: 1);
        await tester.pump();

        expect(sheet.row, 1, reason: 'the cursor stays on the new line');
        expect(sheet.rowCount, 2, reason: 'the line holding a die stays');
        expect(
          sheet.draftAt(1).entityId,
          isNull,
          reason: 'a new Patti, not the one on file',
        );
      },
    );

    testWidgets('quitting the app asks, as Back does, when work is unsaved', (
      tester,
    ) async {
      await _pumpScreen(tester, size: const Size(1700, 3200));

      // Nothing typed: the app may quit, and nobody is asked.
      expect(await tester.binding.handleRequestAppExit(), AppExitResponse.exit);
      expect(find.text('Leave with unsaved work?'), findsNothing);

      tester
          .widget<PartDieSection>(find.byType(PartDieSection))
          .onDirtyChanged!(true);
      await tester.pump();

      Future<AppExitResponse> ask(String choice) async {
        final answer = tester.binding.handleRequestAppExit();
        await tester.pumpAndSettle();
        expect(find.text('Leave with unsaved work?'), findsOneWidget);
        await tester.tap(find.text(choice));
        await tester.pumpAndSettle();
        return answer;
      }

      expect(await ask('Keep editing'), AppExitResponse.cancel);
      expect(await ask('Discard'), AppExitResponse.exit);
    });

    testWidgets('a held die\'s row carries the part\'s own Save part', (
      tester,
    ) async {
      AppFlowHooks.createDieFromSheet = (context, draft) async =>
          throw UnimplementedError('not saved in this test');
      addTearDown(() => AppFlowHooks.createDieFromSheet = null);
      await _pumpScreen(tester, size: const Size(1700, 3200));
      final strip = tester.widget<PartRowsForm>(find.byType(PartRowsForm));
      final sheet = strip.sheet;
      final def = strip.sheet.sheetDef;

      tester
          .widget<PartDieSection>(find.byType(PartDieSection))
          .onStage(const DieSheetDraft(toolCode: 'D1', dieType: 'cutting'));
      await tester.pump();
      AppButton heldSave() => tester.widget<AppButton>(
        find.byKey(const ValueKey('die_held_save_0')),
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('die_held_save_0')),
          matching: find.text('Save Part'),
        ),
        findsOneWidget,
      );
      expect(heldSave().onPressed, isNull, reason: 'the part has no name yet');
      expect(
        find.text('Saves with the part'),
        findsNothing,
        reason: 'the button takes the note\'s place',
      );

      // The same rule as the part row's Save: on once its cells are filled.
      final group = def.groupColumn!;
      final trunk = sheet.options.firstWhere((o) => o.columnId == group.id);
      sheet.updateValue(
        group.id,
        CellValue(
          columnId: group.id,
          optionId: trunk.id,
          optionLabel: trunk.label,
        ),
      );
      final type = def.columns.firstWhere((c) => c.parentId == group.id);
      final kind = sheet.options.firstWhere(
        (o) => o.columnId == type.id && o.parentOptionId == trunk.id,
      );
      sheet.updateValue(
        type.id,
        CellValue(
          columnId: type.id,
          optionId: kind.id,
          optionLabel: kind.label,
        ),
      );
      final name = def.itemColumn!;
      sheet.updateValue(
        name.id,
        CellValue(columnId: name.id, optionLabel: 'Patti', isNew: true),
      );
      await tester.pump();
      expect(heldSave().onPressed, isNotNull);
      expect(
        tester
            .widget<AppButton>(find.byKey(const ValueKey('row_save_0')))
            .onPressed,
        isNotNull,
      );
      expect(
        find.byTooltip('Save the part, and this die with it'),
        findsOneWidget,
      );
    });

    testWidgets(
      'each saved part row has a photo; a new row waits for its save',
      (tester) async {
        final photos = EntityPhotosProvider(
          repository: EntityPhotoRepository(
            baseUrl: '',
            useMockResponses: true,
          ),
        );
        addTearDown(photos.dispose);
        final patti = _item(id: 500, name: 'Patti', groupId: 11);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
          photos: photos,
        );
        expect(
          find.byKey(const ValueKey<String>('photo-item-500')),
          findsOneWidget,
        );

        // A click opens the part's gallery: its views, up to five.
        await tester.tap(find.byKey(const ValueKey<String>('photo-item-500')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const ValueKey<String>('part_photo_gallery')),
          findsOneWidget,
        );
        expect(find.text('Photos of Patti'), findsOneWidget);
        expect(find.text('0 of 5'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey<String>('gallery_close')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const ValueKey<String>('part_photo_gallery')),
          findsNothing,
        );

        await tester.tap(find.byKey(const ValueKey('part_add_row')));
        await tester.pump();
        expect(
          find.byTooltip('Save the part to add its photos'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'raw material open: the photo is big on the line; rolled up: the photos fill the right column',
      (tester) async {
        final photos = EntityPhotosProvider(
          repository: _GalleryRepository(const [
            PartPhoto(
              id: 1,
              thumbUrl: 'http://x/t1.jpg',
              viewUrl: 'http://x/v1.jpg',
              isPrimary: true,
              position: 1,
            ),
          ]),
        );
        addTearDown(photos.dispose);
        final patti = _item(id: 500, name: 'Patti', groupId: 11);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
          photos: photos,
        );
        await tester.pump(const Duration(milliseconds: 50));
        double lineSide() => tester
            .getSize(find.byKey(const ValueKey<String>('photo-item-500')).first)
            .width;

        expect(
          find.byKey(const ValueKey('part_showcase_photo_0')),
          findsOneWidget,
        );
        expect(lineSide(), greaterThan(120));
        expect(find.byType(MasterDataPanel), findsOneWidget);

        // Into the line: the photo stays on it, big, and raw material stays open.
        final sheet = tester
            .widget<PartRowsForm>(find.byType(PartRowsForm))
            .sheet;
        sheet.focusCell(
          PartRowsForm.lineColumns(sheet.sheetDef).first.id,
          row: 0,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          find.byKey(const ValueKey('part_showcase_photo_0')),
          findsOneWidget,
        );
        expect(lineSide(), greaterThan(120));
        expect(find.byType(MasterDataPanel), findsOneWidget);
        expect(
          find.byKey(const ValueKey('part_photos_section')),
          findsNothing,
          reason: 'never both in the right column',
        );

        // Raw material rolled up: the photos fill the right column, the line
        // keeps a small one.
        await tester.tap(find.byKey(const ValueKey('raw_roll')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(MasterDataPanel), findsNothing);
        expect(
          find.byType(MasterDataPanel, skipOffstage: false),
          findsOneWidget,
          reason: 'kept, not drawn',
        );
        expect(
          find.byKey(const ValueKey('part_photos_section')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('part_photos_thumb_1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('part_showcase_photo_0')),
          findsNothing,
        );
        expect(lineSide(), 48);

        // Down again: the photos go back to the line, big.
        await tester.tap(find.byKey(const ValueKey('raw_roll')));
        await tester.pump();
        expect(find.byType(MasterDataPanel), findsOneWidget);
        expect(find.byKey(const ValueKey('part_photos_section')), findsNothing);
        expect(
          find.byKey(const ValueKey('part_showcase_photo_0')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'the die and machine forms\' headings sit in their sections\' title bars',
      (tester) async {
        final patti = _item(id: 500, name: 'Patti', groupId: 11);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          // Wide: the test font draws every letter a full em, so a title
          // fills its share at 1700 and there is no empty bar to line up in.
          size: const Size(2600, 3200),
        );
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump();
        for (final (key, title, section, start) in [
          (
            'die_heading',
            'Die Process Master',
            'die_master',
            'New die for part code: ',
          ),
          (
            'machine_heading',
            'Machines',
            'machine_master',
            'New machine for part code: ',
          ),
        ]) {
          final heading = find.byKey(ValueKey<String>(key));
          expect(
            heading,
            findsOneWidget,
            reason: '$title shows its form\'s heading',
          );
          final chip = tester.widget<Text>(
            find.descendant(of: heading, matching: find.byType(Text)),
          );
          expect(
            chip.textSpan!.toPlainText(),
            startsWith(start),
            reason: 'a chip, as the part code is',
          );
          expect(
            find.textContaining(start, findRichText: true),
            findsOneWidget,
            reason: 'drawn once, not also in the form',
          );
          // The section's own title bar: its fold button is in it.
          final bar = tester.getCenter(
            find.byKey(ValueKey<String>('section_toggle_$section')),
          );
          expect(
            tester.getCenter(heading).dy,
            closeTo(bar.dy, 6),
            reason: 'in the $title title bar',
          );
          expect(tester.getCenter(heading).dx, greaterThan(bar.dx));
          // Every section's chips end at one place: under the end of Item
          // Master's date (its bar keeps the room the buttons take here).
          final stamp = find.byKey(const ValueKey('part_heading_stamp'));
          expect(
            tester.getTopRight(heading).dx,
            closeTo(tester.getTopRight(stamp).dx, 1),
            reason: '$title ends where the part\'s date ends',
          );
        }

        // Lining up never squeezes the chip: it is laid out whole, on one
        // line, its code to the end — it was cut to "New die for part
        // code: …", the code itself gone.
        for (final key in ['die_heading', 'machine_heading']) {
          final text = tester.renderObject<RenderBox>(
            find.descendant(
              of: find.byKey(ValueKey<String>(key)),
              matching: find.byType(RichText),
            ),
          );
          expect(
            text.size.width,
            closeTo(text.getMaxIntrinsicWidth(double.infinity), 1),
            reason: '$key shows its whole text',
          );
        }

        // A narrow window: lining up gives way, then the chip wraps — it
        // never overflows, and never cuts the code off.
        tester.view.physicalSize = const Size(1000, 3200);
        await tester.pump();
        await tester.pump();
        for (final key in ['die_heading', 'machine_heading']) {
          final text = tester.widget<RichText>(
            find.descendant(
              of: find.byKey(ValueKey<String>(key)),
              matching: find.byType(RichText),
            ),
          );
          expect(text.overflow, isNot(TextOverflow.ellipsis));
          expect(text.maxLines, isNull, reason: '$key may wrap, never cut');
        }
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('a new part\'s photos say they come with its save', (
      tester,
    ) async {
      final photos = EntityPhotosProvider(
        repository: EntityPhotoRepository(baseUrl: '', useMockResponses: true),
      );
      addTearDown(photos.dispose);
      await _pumpScreen(tester, size: const Size(1700, 3200), photos: photos);
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('part_showcase_photo_0')),
          matching: find.byTooltip('Save the part to add its photos'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('raw edits not saved are never rolled away by the part line', (
      tester,
    ) async {
      final patti = _item(
        id: 500,
        name: 'Patti',
        groupId: 11,
        dies: const [ItemDieLink(id: '31', toolCode: 'D1')],
      );
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: _FakeItemRepository([patti]),
        size: const Size(1700, 3200),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await _pickRawDie(tester, 'D1');
      await _pickSheetForm(tester);
      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('sheet-width')),
          matching: find.byType(EditableText),
        ),
        '48',
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('raw_unsaved')), findsOneWidget);

      final sheet = tester
          .widget<PartRowsForm>(find.byType(PartRowsForm))
          .sheet;
      sheet.focusCell(
        PartRowsForm.lineColumns(sheet.sheetDef).first.id,
        row: 0,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.byType(MasterDataPanel),
        findsOneWidget,
        reason: 'what was typed stays in view',
      );
    });

    testWidgets(
      'part code appears before time&date stamp, and camera photo sits above save',
      (tester) async {
        final photos = EntityPhotosProvider(
          repository: EntityPhotoRepository(
            baseUrl: '',
            useMockResponses: true,
          ),
        );
        addTearDown(photos.dispose);
        await _pumpScreen(
          tester,
          repository: _FakeItemRepository([]),
          size: const Size(1700, 3200),
          photos: photos,
        );
        // 1. Part code chip is placed before the time & date stamp
        final codeChip = tester.getRect(find.textContaining('Part code:'));
        final stampChip = tester.getRect(
          find.byKey(const ValueKey('part_heading_stamp')),
        );
        expect(
          codeChip.bottom <= stampChip.top || codeChip.right <= stampChip.left,
          isTrue,
          reason: 'Part code is ordered before time&date stamp',
        );

        // 2. Camera photo button sits above the Save part button
        final photo = tester.getRect(
          find.byKey(const ValueKey('photo-item-none')),
        );
        final save = tester.getRect(find.byKey(const ValueKey('row_save_0')));
        expect(
          photo.bottom,
          lessThan(save.top),
          reason: 'Camera photo is positioned above save part',
        );
        expect(
          photo.left,
          lessThanOrEqualTo(save.left + 5),
          reason: 'Camera photo aligns with save part',
        );
      },
    );

    testWidgets(
      'a die keeps its own photos: its tile, at the right, opens its gallery',
      (tester) async {
        AppFlowHooks.createDieFromSheet = (context, draft) async =>
            throw UnimplementedError();
        addTearDown(() => AppFlowHooks.createDieFromSheet = null);
        final photos = EntityPhotosProvider(
          repository: EntityPhotoRepository(
            baseUrl: '',
            useMockResponses: true,
          ),
        );
        addTearDown(photos.dispose);
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          developedFor: const DevelopedFor(
            kind: DevelopedForKind.client,
            clientId: 5,
            companyName: 'Gold Medal',
          ),
          dies: const [ItemDieLink(id: '31', toolCode: 'PGESP1')],
        );
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
          photos: photos,
        );
        // Its only die opens by itself; + is a new die, which has nowhere to
        // keep photos yet: its tile is there, and says so.
        await tester.ensureVisible(find.byKey(const ValueKey('die_add')));
        await tester.tap(find.byKey(const ValueKey('die_add')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        final unsaved = find.byKey(
          const ValueKey<String>('die_photos_unsaved'),
        );
        expect(unsaved, findsOneWidget);
        expect(
          find.byTooltip('Save the die, then add its photos'),
          findsOneWidget,
        );

        await tester.ensureVisible(
          find.byKey(const ValueKey<String>('die_tab_31')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey<String>('die_tab_31')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        final tile = find.byKey(const ValueKey<String>('photo-die-31'));
        expect(tile, findsOneWidget);
        // In the column at the right of the die's form.
        final code = find.byKey(
          const ValueKey<String>('quick-entry-die-code-field'),
        );
        expect(
          tester.getRect(tile).left,
          greaterThan(tester.getRect(code).right),
        );

        await tester.ensureVisible(tile);
        await tester.pump();
        await tester.tap(tile);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const ValueKey<String>('part_photo_gallery')),
          findsOneWidget,
        );
        expect(find.textContaining('Each view of the die'), findsOneWidget);
        expect(find.text('Photos of PGESP1'), findsOneWidget);

        // The company's photo, likewise, in the column at the right.
        await tester.tap(find.byTooltip('Close').first, warnIfMissed: false);
        await tester.pump(const Duration(milliseconds: 300));
      },
    );

    testWidgets(
      'the company photo sits in the column at the right of Developed For',
      (tester) async {
        final photos = EntityPhotosProvider(
          repository: EntityPhotoRepository(
            baseUrl: '',
            useMockResponses: true,
          ),
        );
        addTearDown(photos.dispose);
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          developedFor: const DevelopedFor(
            kind: DevelopedForKind.client,
            clientId: 5,
            companyName: 'Gold Medal',
          ),
        );
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
          photos: photos,
        );
        final photo = find.byKey(const ValueKey<String>('photo-client-5'));
        expect(photo, findsOneWidget);
        final company = tester.getRect(
          find.byKey(const ValueKey<String>('deal_company')),
        );
        final rect = tester.getRect(photo);
        expect(
          rect.left,
          greaterThan(company.right),
          reason: 'at the right, not before the company',
        );
        expect(
          rect.width,
          greaterThan(100),
          reason: 'a photo, not a thumbnail',
        );
        expect(
          find.descendant(of: photo, matching: find.text('Company photo')),
          findsOneWidget,
        );
      },
    );

    testWidgets('each die and machine on the part has its photo', (
      tester,
    ) async {
      // The lists show only where dies and machines can be made.
      AppFlowHooks.createDieFromSheet = (context, draft) async =>
          throw UnimplementedError();
      AppFlowHooks.createMachineFromSheet = (context, draft) async =>
          throw UnimplementedError();
      addTearDown(() {
        AppFlowHooks.createDieFromSheet = null;
        AppFlowHooks.createMachineFromSheet = null;
      });
      final photos = EntityPhotosProvider(
        repository: EntityPhotoRepository(baseUrl: '', useMockResponses: true),
      );
      addTearDown(photos.dispose);
      final patti = _item(
        id: 500,
        name: 'Patti',
        groupId: 11,
        dies: const [ItemDieLink(id: '31', toolCode: 'PGESP1')],
        machines: const [ItemMachineLink(id: '41', name: 'Press 1')],
      );
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: _FakeItemRepository([patti]),
        size: const Size(1700, 3200),
        photos: photos,
      );
      // A die's photo is in its tab's form: open each one's tab.
      for (final tab in ['die_tab_31', 'machine_tab_41']) {
        await tester.ensureVisible(find.byKey(ValueKey<String>(tab)));
        await tester.pump();
        await tester.tap(find.byKey(ValueKey<String>(tab)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      }
      expect(
        find.byKey(const ValueKey<String>('photo-die-31')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('photo-machine-41')),
        findsOneWidget,
      );
      // A bare camera at the start of the row went unnoticed; the empty slot
      // says what it is for.
      for (final (key, label) in [
        ('photo-die-31', 'Die photos'),
        ('photo-machine-41', 'Machine photos'),
      ]) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey<String>(key)),
            matching: find.text(label),
          ),
          findsOneWidget,
          reason: '$key should be labelled',
        );
      }
      // Opened by its tab, as a part is.
      expect(
        find.byKey(const ValueKey<String>('die_tab_selected')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('machine_tab_selected')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('the photo gutter fits a 1366px window', (tester) async {
      final photos = EntityPhotosProvider(
        repository: EntityPhotoRepository(baseUrl: '', useMockResponses: true),
      );
      addTearDown(photos.dispose);
      final patti = _item(id: 500, name: 'Patti', groupId: 11);
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: _FakeItemRepository([patti]),
        size: const Size(1366, 900),
        photos: photos,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a die changed anywhere re-reads the open part (real time)', (
      tester,
    ) async {
      // The server announces a die edit on every part that uses it
      // (migration 060). That part is fetched from the server — not re-read
      // from the local replica, which has not applied the change yet.
      final patti = _item(id: 500, name: 'Patti', groupId: 11);
      final repo = _FakeItemRepository([patti]);
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: repo,
        live: true,
      );

      final data = jsonEncode({
        'table_name': 'items',
        'record_id': 500,
        'event_type': 'UPDATE',
      });
      await tester.runAsync(() async {
        SocketService.instance.processEventForTest(
          'event: table-change\ndata: $data',
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();
      expect(
        repo.freshReads,
        contains(500),
        reason: 'the part is fetched fresh',
      );
      // And it is not blanked by the id-only event on the way.
      expect(find.text('Patti'), findsWidgets);
    });

    testWidgets('the raw sheet panel folds to a tab', (tester) async {
      await _pumpScreen(tester, size: const Size(1700, 3200));
      await tester.tap(find.byKey(const ValueKey('raw_panel_close')));
      await tester.pump();
      expect(find.byKey(const ValueKey('raw_panel')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('raw_panel_open')));
      await tester.pump();
      expect(find.byKey(const ValueKey('raw_panel')), findsOneWidget);
    });

    testWidgets(
      'the people table is drawn before a company, disabled with why',
      (tester) async {
        // Hidden until a company is chosen would read as "this sheet has no
        // people" — drawn disabled, it says what it is waiting for.
        await _pumpScreen(tester);
        await tester.tap(find.text('Developed For').first);
        await tester.pump();

        expect(find.text('People'), findsOneWidget);
        expect(find.text('Add person'), findsOneWidget);
        final tooltip = tester.widget<Tooltip>(
          find.ancestor(
            of: find.text('Add person'),
            matching: find.byWidgetPredicate(
              (w) => w is Tooltip && w.message == 'Pick a company first',
            ),
          ),
        );
        expect(tooltip.message, 'Pick a company first');
      },
    );

    testWidgets('the part stays pinned across a switch', (tester) async {
      // Switching to Dies must keep saying which part they belong to.
      await _pumpScreen(tester);
      expect(find.text('NEW RECORD'), findsOneWidget);

      await tester.tap(find.text('Die Process Master').first);
      await tester.pump();

      expect(find.text('NEW RECORD'), findsOneWidget);
      expect(find.text('Unnamed'), findsWidgets);
    });

    testWidgets('a part code is "assigned on save", not a made-up one', (
      tester,
    ) async {
      await _pumpScreen(tester);
      // The prototype printed `activeItem?.variantCode ?? 'SADPB2248'`.
      expect(find.text('assigned on save'), findsOneWidget);
      expect(find.textContaining('SADPB2248'), findsNothing);
    });

    testWidgets(
      'Author route opens before a save, and says the part comes next',
      (tester) async {
        await _pumpScreen(tester);
        await tester.tap(find.text('Machines').first);
        await tester.pump();

        expect(
          find.textContaining('Save the part to attach a route'),
          findsOneWidget,
        );
        final button = tester.widget<AppButton>(
          find
              .ancestor(
                of: find.text('Author route'),
                matching: find.byType(AppButton),
              )
              .first,
        );
        expect(
          button.onPressed,
          isNotNull,
          reason:
              'stages can be laid out first; the part attaches when it is saved',
        );
      },
    );

    testWidgets('Developed For: tick and recorded in heading; '
        'company, quotation, people, then papers under it', (tester) async {
      // Wide: the test font draws every letter a full em.
      await _pumpScreen(tester, size: const Size(2600, 2000));
      final tick = tester.getCenter(
        find.byKey(const ValueKey('developed_for_external')),
      );
      final company = tester.getRect(
        find.byKey(const ValueKey('deal_company')),
      );
      final quotation = tester.getRect(
        find.byKey(const ValueKey('deal_quotation')),
      );
      final recorded = tester.getRect(
        find.byKey(const ValueKey('deal_heading_stamp')),
      );
      final papers = tester.getRect(
        find.byKey(const ValueKey('deal_documents')),
      );
      expect(
        tick.dy,
        lessThan(company.top),
        reason: 'the tick in the section heading',
      );
      expect(
        recorded.center.dy,
        lessThan(company.top),
        reason: 'recorded stamp in the section heading, not under fields',
      );
      final people = tester.getRect(find.text('Add person'));
      expect(people.top, greaterThan(quotation.bottom));
      expect(
        papers.top,
        greaterThan(people.bottom),
        reason: 'the papers under the people',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('the external tick is in the Developed For card; unticking '
        'hides the deal, not the card', (tester) async {
      // Wide: the test font draws every letter 14 px, so "External party"
      // takes twice the room it does on screen; at 1600 the bar cannot hold
      // the heading and the tick on one line in it (narrow windows wrap the
      // tick under — the narrow-window tests check nothing overflows).
      await _pumpScreen(tester, size: const Size(2000, 1000));
      final tick = find.byKey(const ValueKey('developed_for_external'));
      expect(tick, findsOneWidget);
      // In the card's title bar, completing "Developed For External party".
      final card = find.byKey(const ValueKey('section_toggle_client_vendor'));
      expect(tester.getCenter(tick).dy, closeTo(tester.getCenter(card).dy, 6));
      expect(
        tester.getTopLeft(tick).dx,
        greaterThan(tester.getTopLeft(card).dx),
      );
      expect(find.text('People'), findsOneWidget);

      await tester.tap(tick);
      await tester.pump();

      expect(
        find.text('Developed For'),
        findsWidgets,
        reason: 'the card stays, so it can be ticked again',
      );
      expect(tick, findsOneWidget);
      expect(
        find.text('People'),
        findsNothing,
        reason: 'an in-house part has no development deal to record',
      );
      // Unticked it reads as one statement on one line, the tick on it,
      // and nothing under it (owner, 2026-11-25).
      final title = find.text('Developed For Self');
      expect(title, findsOneWidget);
      expect(
        tester.getCenter(tick).dy,
        closeTo(tester.getCenter(title).dy, 4),
        reason: 'the tick on the heading\'s line',
      );
      expect(find.textContaining('In-house production'), findsNothing);

      await tester.tap(tick);
      await tester.pump();
      expect(find.text('People'), findsOneWidget, reason: 'and back');

      // Folded, a tick opens it on its companies at once (owner, 2026-11-27).
      await tester.tap(tick);
      await tester.pump();
      await tester.tap(card);
      await tester.pump();
      expect(find.text('People'), findsNothing, reason: 'folded');
      await tester.tap(tick);
      await tester.pump();
      expect(find.text('People'), findsOneWidget, reason: 'ticked: open');
      expect(find.text('Developed For Self'), findsNothing);
      expect(
        tester.getCenter(tick).dy,
        closeTo(tester.getCenter(card).dy, 6),
        reason: 'ticked, still one line',
      );
    });

    testWidgets('a sitting is open while the screen is, and closed after', (
      tester,
    ) async {
      expect(SittingScope.current, isNull);
      await _pumpScreen(tester);
      final sitting = SittingScope.current;
      expect(sitting, isNotNull);

      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump();
      expect(SittingScope.current, isNull);
    });

    testWidgets('opening an existing part loads it into the sheet', (
      tester,
    ) async {
      final patti = _item(id: 500, name: 'Patti', groupId: 11);
      await _pumpScreen(tester, initialItems: [patti], stored: [patti]);

      expect(find.text('Patti'), findsWidgets);
      expect(find.textContaining('SAVED #500'), findsOneWidget);
    });

    testWidgets(
      'the row\'s one Save sits at its end and waits for the required cells',
      (tester) async {
        await _pumpScreen(tester, size: const Size(1600, 3200));
        AppButton save() =>
            tester.widget<AppButton>(find.byKey(const ValueKey('row_save_0')));
        final strip = tester.widget<PartRowsForm>(find.byType(PartRowsForm));
        final sheet = strip.sheet;
        final def = strip.sheet.sheetDef;

        // One Save per row: the gutter carries status, not a second button.
        expect(find.byKey(const ValueKey('row_save_0')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('row_save_0')),
            matching: find.text('Save Part'),
          ),
          findsOneWidget,
        );
        expect(save().onPressed, isNull);

        // A name but no group: still disabled, and it says what is missing.
        final name = def.itemColumn!;
        sheet.updateValue(
          name.id,
          CellValue(columnId: name.id, optionLabel: 'Patti', isNew: true),
        );
        await tester.pump();
        expect(save().onPressed, isNull);
        final missing = sheet.errorsForRow(0).values.first.message;
        expect(find.byTooltip(missing), findsOneWidget);

        // The company line's Save waits for the same part.
        final form = tester.widget<DealPeopleForm>(find.byType(DealPeopleForm));
        final partyColumn = form.controller.clientVendorController.sheetDef
            .columnBoundTo(SheetBindsTo.developedForParty)!;
        form.controller.clientVendorController.updateValue(
          partyColumn.id,
          CellValue(
            columnId: partyColumn.id,
            refId: 5,
            optionLabel: 'Gold Medal',
          ),
        );
        await tester.pump();
        AppButton dealSave() =>
            tester.widget<AppButton>(find.byKey(const ValueKey('deal_save')));
        expect(
          dealSave().onPressed,
          isNull,
          reason: 'the part row still misses a required cell',
        );

        // Fill the group and its type: both Saves come on.
        final group = def.groupColumn!;
        final trunk = sheet.options.firstWhere((o) => o.columnId == group.id);
        sheet.updateValue(
          group.id,
          CellValue(
            columnId: group.id,
            optionId: trunk.id,
            optionLabel: trunk.label,
          ),
        );
        // Type sits between them: Part Name asks for it first.
        final type = def.columns.firstWhere((c) => c.parentId == group.id);
        final kind = sheet.options.firstWhere(
          (o) => o.columnId == type.id && o.parentOptionId == trunk.id,
        );
        sheet.updateValue(
          type.id,
          CellValue(
            columnId: type.id,
            optionId: kind.id,
            optionLabel: kind.label,
          ),
        );
        await tester.pump();
        expect(sheet.errorsForRow(0), isEmpty);
        expect(save().onPressed, isNotNull);
        expect(dealSave().onPressed, isNotNull);
      },
    );

    testWidgets(
      'a saved row\'s end button is Edit, and Edit turns it back into Save',
      (tester) async {
        final patti = _item(id: 500, name: 'Patti', groupId: 11);
        final repo = _FakeItemRepository([patti]);
        await _pumpScreen(tester, initialItems: [patti], repository: repo);

        expect(
          find.byKey(const ValueKey('row_saved_0')),
          findsOneWidget,
          reason: 'the gutter says it is saved',
        );
        final edit = find.byKey(const ValueKey('row_edit_0'));
        expect(edit, findsOneWidget);
        expect(find.byKey(const ValueKey('row_save_0')), findsNothing);

        await tester.tap(edit);
        await tester.pump();
        final save = tester.widget<AppButton>(
          find.byKey(const ValueKey('row_save_0')),
        );
        expect(save.onPressed, isNotNull);
        expect(find.byTooltip('Save the changes to this part'), findsOneWidget);
      },
    );

    testWidgets('a part deleted elsewhere offers no Edit, and says why', (
      tester,
    ) async {
      // Made for a client, so the company line (and its controller) is drawn.
      final patti = _item(
        id: 500,
        name: 'Patti',
        groupId: 11,
        developedFor: const DevelopedFor(
          kind: DevelopedForKind.client,
          clientId: 5,
          companyName: 'Gold Medal',
        ),
      );
      final repo = _FakeItemRepository([patti]);
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: repo,
        size: const Size(1600, 3200),
      );
      final controller = tester
          .widget<DealPeopleForm>(
            find.byType(DealPeopleForm, skipOffstage: false),
          )
          .controller;

      controller.refreshLockedRows([
        _item(id: 501, name: 'Dabbi', groupId: 11),
      ]);
      await tester.pump();

      expect(find.byKey(const ValueKey('row_gone_0')), findsOneWidget);
      final edit = tester.widget<AppButton>(
        find.byKey(const ValueKey('row_edit_0')),
      );
      expect(edit.onPressed, isNull);
      expect(find.byTooltip(controller.rowError(0)!), findsWidgets);
    });
  });

  group('the keyboard: Tab through what is typed, then a save prompt', () {
    final desktop = TargetPlatformVariant.only(TargetPlatform.macOS);

    /// The key of the field (or form) holding focus: `cell_item_0_3`,
    /// `deal_company`, `deal_quotation`, …
    bool focusIn(Key key) {
      final context = FocusManager.instance.primaryFocus?.context;
      if (context == null) return false;
      var found = false;
      context.visitAncestorElements((element) {
        if (element.widget.key == key) found = true;
        return !found;
      });
      return found;
    }

    bool focusInRouting() => focusIn(const ValueKey('routing_step'));

    String? focusedField() {
      final context = FocusManager.instance.primaryFocus?.context;
      if (context == null) return null;
      String? found;
      bool visit(Element element) {
        final key = element.widget.key;
        if (key is ValueKey<String> &&
            (key.value.startsWith('cell_item_') ||
                key.value.startsWith('thickness_unit_') ||
                key.value.startsWith('deal_') ||
                key.value.startsWith('quick-entry-'))) {
          found = key.value;
          return false;
        }
        return true;
      }

      if (context is Element) visit(context);
      context.visitAncestorElements(visit);
      return found;
    }

    /// A dropdown's list is open (its search box is on screen).
    bool listOpen() =>
        find
            .byKey(const ValueKey<String>('option_picker_search'))
            .evaluate()
            .isNotEmpty ||
        find
            .byKey(const ValueKey<String>('searchable_select_search'))
            .evaluate()
            .isNotEmpty;

    Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    Future<SheetController> openNew(
      WidgetTester tester, {
      _FakeItemRepository? repo,
    }) async {
      await _pumpScreen(
        tester,
        repository: repo ?? _FakeItemRepository([]),
        size: const Size(1700, 3200),
      );
      await tester.pump(const Duration(milliseconds: 50));
      return tester.widget<PartRowsForm>(find.byType(PartRowsForm)).sheet;
    }

    void fillLine(SheetController sheet, {int row = 0, String name = 'Lid'}) {
      final def = sheet.sheetDef;
      final group = def.groupColumn!;
      final trunk = sheet.options.firstWhere((o) => o.columnId == group.id);
      sheet.updateValue(
        group.id,
        CellValue(
          columnId: group.id,
          optionId: trunk.id,
          optionLabel: trunk.label,
        ),
        row: row,
      );
      final type = def.columns.firstWhere((c) => c.parentId == group.id);
      final kind = sheet.options.firstWhere(
        (o) => o.columnId == type.id && o.parentOptionId == trunk.id,
      );
      sheet.updateValue(
        type.id,
        CellValue(
          columnId: type.id,
          optionId: kind.id,
          optionLabel: kind.label,
        ),
        row: row,
      );
      final nameColumn = def.itemColumn!;
      sheet.updateValue(
        nameColumn.id,
        CellValue(columnId: nameColumn.id, optionLabel: name, isNew: true),
        row: row,
      );
    }

    List<String> lineKeys(SheetController sheet, {int row = 0}) => [
      for (final column in PartRowsForm.lineColumns(sheet.sheetDef))
        'cell_item_${row}_${column.id}',
    ];

    // Owner, 2026-11-25: Part No is a die generation, not a key ("part number
    // has nothing to do with uniqueness"). A second Patti (another alloy) on
    // the number the first one has is saved with that number — no error, no
    // dialog, nothing changed behind the user's back.
    Future<SheetController> secondPatti(
      WidgetTester tester,
      _FakeItemRepository repo,
    ) async {
      final sheet = await openNew(tester, repo: repo);
      final def = sheet.sheetDef;
      final group = def.groupColumn!;
      final trunk = sheet.options.firstWhere(
        (o) =>
            o.columnId == group.id && o.label.toLowerCase().contains('switch'),
      );
      sheet.updateValue(
        group.id,
        CellValue(
          columnId: group.id,
          optionId: trunk.id,
          optionLabel: trunk.label,
        ),
      );
      final type = def.columns.firstWhere((c) => c.parentId == group.id);
      final dolly = sheet.options.firstWhere(
        (o) =>
            o.columnId == type.id &&
            o.parentOptionId == trunk.id &&
            o.label == 'Dolly',
      );
      sheet.updateValue(
        type.id,
        CellValue(
          columnId: type.id,
          optionId: dolly.id,
          optionLabel: dolly.label,
        ),
      );
      final name = def.itemColumn!;
      final patti = sheet.options.firstWhere(
        (o) => o.columnId == name.id && o.label == 'Patti',
      );
      sheet.updateValue(
        name.id,
        CellValue(columnId: name.id, optionId: patti.id, optionLabel: 'Patti'),
      );
      final alloy = def.columnBoundTo(SheetBindsTo.variation('Alloy'))!;
      sheet.updateValue(
        alloy.id,
        CellValue(columnId: alloy.id, optionLabel: 'Steel', textValue: 'Steel'),
      );
      // The number the first Patti has, in the box as if typed.
      final partNo = def.columnBoundTo(SheetBindsTo.partNo)!;
      sheet.updateTextValue(partNo.id, '48');
      await tester.pump();
      expect(sheet.draft.get(partNo.id)?.mode, ValueMode.edit);
      return sheet;
    }

    testWidgets(
      'a second Patti on a Part No already used saves with it (Save Part)',
      (tester) async {
        final repo = _FakeItemRepository([
          _item(id: 500, name: 'Patti', groupId: 11),
        ]);
        await secondPatti(tester, repo);

        await tester.runAsync(() async {
          await tester.tap(find.byKey(const ValueKey('row_save_0')));
          await Future<void>.delayed(const Duration(milliseconds: 80));
        });
        await tester.pump();

        expect(
          find.byType(ExistingPartConflictDialog),
          findsNothing,
          reason: 'a shared Part No is no conflict',
        );
        expect(repo.created, hasLength(1), reason: 'saved, first time');
        expect(
          repo.created.single.partNo,
          48,
          reason: 'the number typed, kept',
        );
        expect(find.textContaining('already used'), findsNothing);
      },
    );

    // Owner, 2026-12-14, Action › Dolly › Patti 10: "part no. is also not
    // saving and part code is also not being generated". The next number the
    // dialog offers was put in the box as a suggestion, and a saved part's
    // suggestions are never sent: No. 10 on screen, No. 9 on file.
    testWidgets('Use Next Part No on a saved part is saved; the server gives '
        'its code', (
      tester,
    ) async {
      final first = _item(id: 500, name: 'Patti', groupId: 11);
      final second = _item(id: 501, name: 'Patti', groupId: 11, partCode: '');
      final repo = _FakeItemRepository([first, second]);
      await _pumpScreen(
        tester,
        initialItems: [first, second],
        repository: repo,
        size: const Size(1700, 3200),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final sheet = tester
          .widget<PartRowsForm>(find.byType(PartRowsForm))
          .sheet;
      final at = [
        for (var i = 0; i < sheet.rowCount; i += 1) sheet.draftAt(i).entityId,
      ].indexOf(501);
      expect(at, isNonNegative);
      sheet.selectRow(at);
      sheet.setRowLocked(at, false);
      await tester.pump();

      Future<void> tap(Key key) async {
        await tester.runAsync(() async {
          await tester.tap(find.byKey(key));
          await Future<void>.delayed(const Duration(milliseconds: 80));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }

      await tap(ValueKey('row_save_$at'));
      expect(find.byType(ExistingPartConflictDialog), findsOneWidget);
      await tap(const ValueKey('conflict_use_next_no_btn'));

      final sent = repo.updated.last;
      expect(sent.id, 501);
      expect(sent.partNo, 49);
      // Not built from the number any more (doc 20): a part with no code is
      // given its own by the server.
      expect(sent.partCode, isNull);
    });

    testWidgets('the same through the keyboard\'s save (commitRow)', (
      tester,
    ) async {
      final repo = _FakeItemRepository([
        _item(id: 500, name: 'Patti', groupId: 11),
      ]);
      await secondPatti(tester, repo);
      // The sheet's controller, as the company card holds it.
      final controller = tester
          .widget<DealPeopleForm>(
            find.byType(DealPeopleForm, skipOffstage: false),
          )
          .controller;
      late bool saved;
      await tester.runAsync(() async {
        saved = await controller.commitRow(0);
      });
      await tester.pump();
      expect(saved, isTrue);
      expect(repo.created.single.partNo, 48);
    });

    // Enter twice means next, as Tab does (user, 2026-11-24).
    testWidgets(
      'a dropdown: Enter opens, Enter picks, Enter again goes on — not the list again',
      (tester) async {
        final sheet = await openNew(tester);
        final keys = lineKeys(sheet);
        expect(focusedField(), keys[0], reason: 'the sheet opens on Group');
        Future<void> settle() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        }

        // Typing opens the list on what matches; Enter there picks it.
        await tester.sendKeyEvent(LogicalKeyboardKey.keyS, character: 's');
        await settle();
        expect(listOpen(), isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await settle();
        expect(listOpen(), isFalse, reason: 'Enter in the list picks');
        expect(sheet.draftAt(0).get(1)?.optionLabel, 'Switch Action');
        expect(focusedField(), keys[0]);

        // Enter again, straight after: on to Type — not this list again.
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await settle();
        expect(
          focusedField() == keys[1] || listOpen(),
          isTrue,
          reason: 'on, as Tab',
        );
        expect(focusedField(), isNot(keys[0]), reason: 'not the list again');
      },
      variant: desktop,
    );

    testWidgets(
      'a text box: one Enter stays put, a second goes on; another key between starts over',
      (tester) async {
        final sheet = await openNew(tester);
        fillLine(sheet);
        await tester.pump();
        final keys = lineKeys(sheet);
        // Thickness's figure: a plain text box, its unit picker after it.
        final code = sheet.sheetDef.columnBoundTo(
          SheetBindsTo.variation('Thickness'),
        )!;
        final at = keys.indexOf('cell_item_0_${code.id}');
        final field = find.descendant(
          of: find.byKey(ValueKey<String>(keys[at])),
          matching: find.byType(TextField),
        );
        await tester.tap(field);
        await tester.pump();
        expect(focusedField(), keys[at]);

        await press(tester, LogicalKeyboardKey.enter);
        expect(
          focusedField(),
          keys[at],
          reason: 'the first Enter keeps the place',
        );
        await press(tester, LogicalKeyboardKey.keyA);
        await press(tester, LogicalKeyboardKey.enter);
        expect(
          focusedField(),
          keys[at],
          reason: 'a key between: this Enter is a first again',
        );
        await press(tester, LogicalKeyboardKey.enter);
        await tester.pump(const Duration(milliseconds: 300));
        // On, as Tab: onto Alloy, a dropdown, which opens its list as Tab
        // landing there does.
        expect(
          focusedField(),
          isNot(keys[at]),
          reason: 'the second goes on, as Tab',
        );
      },
      variant: desktop,
    );

    testWidgets(
      'the sheet opens on Group, and Tab visits the line\'s fields only',
      (tester) async {
        final sheet = await openNew(tester);
        // Thickness is one stop — its unit is passed — and the Part Code,
        // built from the rest, is passed too (owner, 2026-12-01: Thickness,
        // Grade, Hardness, then Save).
        final code = sheet.sheetDef.columnBoundTo(SheetBindsTo.partCode)!;
        final keys = [
          for (final key in lineKeys(sheet))
            if (key != 'cell_item_0_${code.id}') key,
        ];
        expect(
          focusedField(),
          keys.first,
          reason: 'the keyboard starts on Group',
        );
        expect(listOpen(), isFalse, reason: 'opening the sheet opens no list');
        // A dropdown Tab lands on opens, and Tab in its list goes on: the fields
        // are recorded as focus passes through them.
        final visited = <String>[keys.first];
        void record() {
          final field = focusedField();
          if (field != null && visited.last != field) visited.add(field);
        }

        FocusManager.instance.addListener(record);
        addTearDown(() => FocusManager.instance.removeListener(record));
        for (var i = 1; i < keys.length; i += 1) {
          await press(tester, LogicalKeyboardKey.tab);
          await tester.pump(const Duration(milliseconds: 300));
        }
        expect(
          visited,
          keys,
          reason: 'no photo, Auto pill, property icon, Save or × in between',
        );
      },
      variant: desktop,
    );

    testWidgets(
      'each field is as wide as what it holds, in the line\'s order; the heading says when',
      (tester) async {
        await _pumpScreen(
          tester,
          repository: _FakeItemRepository([]),
          size: const Size(2400, 1600),
        );
        await tester.pump(const Duration(milliseconds: 50));
        final sheet = tester
            .widget<PartRowsForm>(find.byType(PartRowsForm))
            .sheet;
        final def = sheet.sheetDef;
        Rect cell(String binds) => tester.getRect(
          find.byKey(ValueKey('cell_item_0_${def.columnBoundTo(binds)!.id}')),
        );
        // In the grid's order, left to right: Group, Type, Part Name, then
        // Part Code — on one line when the line has room.
        final group = cell(SheetBindsTo.group);
        final type = cell(SheetBindsTo.set);
        final name = cell(SheetBindsTo.name);
        expect(type.left, greaterThan(group.right));
        expect(name.left, greaterThan(type.right));
        expect(type.bottom, closeTo(group.bottom, 0.01));

        // A long name widens its box; a short one does not need the room.
        final before = cell(SheetBindsTo.name).width;
        final nameColumn = def.itemColumn!;
        sheet.updateValue(
          nameColumn.id,
          CellValue(
            columnId: nameColumn.id,
            optionLabel: 'Long brass hinge',
            isNew: true,
          ),
        );
        await tester.pump();
        final after = cell(SheetBindsTo.name).width;
        expect(
          after,
          greaterThan(before),
          reason: 'the box grows with its text',
        );
        // ...and shows it whole, not cut with … (the arrow's room was short).
        final shown = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.byKey(ValueKey('cell_item_0_${nameColumn.id}')),
            matching: find.text('Long brass hinge'),
          ),
        );
        expect(
          shown.didExceedMaxLines,
          isFalse,
          reason: 'the whole name shows',
        );
        expect(
          after,
          lessThanOrEqualTo(360),
          reason: 'and stops at the widest a field goes',
        );
        expect(
          cell(SheetBindsTo.partNo).width,
          lessThan(after),
          reason: 'a number needs less room than a long name',
        );

        // Not saved yet: the heading shows the time now, for the save to stamp.
        final stamp = find.byKey(const ValueKey('part_heading_stamp'));
        expect(
          find.descendant(
            of: stamp,
            matching: find.text(partStampDate(DateTime.now())),
          ),
          findsOneWidget,
        );

        sheet.markRowSaved(
          0,
          42,
          createdDate: '15/05/2026',
          createdTime: '10.05 AM',
        );
        await tester.pump();
        expect(
          find.descendant(of: stamp, matching: find.text('15/05/2026')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: stamp, matching: find.text('10.05 AM')),
          findsOneWidget,
        );
      },
      variant: desktop,
    );

    testWidgets(
      'a dropdown Tab lands on opens; Tab in it keeps the value and goes on',
      (tester) async {
        final sheet = await openNew(tester);
        fillLine(sheet);
        await tester.pump();
        final columns = PartRowsForm.lineColumns(sheet.sheetDef);
        final type = sheet.sheetDef.columns.firstWhere(
          (c) => c.parentId == sheet.sheetDef.groupColumn!.id,
        );
        final typeBefore = sheet.draftAt(0).get(type.id)?.optionId;
        expect(typeBefore, isNotNull);

        // Group (focused as the sheet opens) → Tab → Type, open.
        await press(tester, LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 300));
        expect(listOpen(), isTrue, reason: 'Tab onto Type opens its list');

        // A bare Enter keeps what the line has, rather than taking the first row.
        await press(tester, LogicalKeyboardKey.enter);
        await tester.pump(const Duration(milliseconds: 300));
        expect(listOpen(), isFalse);
        expect(sheet.draftAt(0).get(type.id)?.optionId, typeBefore);
        expect(
          focusedField(),
          'cell_item_0_${type.id}',
          reason: 'the pick keeps focus on the box',
        );
        // Focus coming back after a pick does not reopen it.
        await tester.pump(const Duration(milliseconds: 300));
        expect(listOpen(), isFalse);

        // Tab from the closed box: the next box opens; Tab in its list closes
        // it as it was and goes on to the one after.
        await press(tester, LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 300));
        expect(listOpen(), isTrue, reason: 'Part Name opens on arrival');
        await press(tester, LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          sheet.draftAt(0).get(sheet.sheetDef.itemColumn!.id)?.optionLabel,
          'Lid',
        );
        expect(focusedField(), 'cell_item_0_${columns[3].id}');

        // Shift+Tab walks back past a dropdown without opening it.
        if (listOpen()) {
          await press(tester, LogicalKeyboardKey.escape);
          await tester.pump(const Duration(milliseconds: 300));
        }
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await press(tester, LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump(const Duration(milliseconds: 300));
        expect(focusedField(), 'cell_item_0_${sheet.sheetDef.itemColumn!.id}');
        expect(listOpen(), isFalse, reason: 'going back opens nothing');
      },
      variant: desktop,
    );

    testWidgets(
      'Tab past the last field asks; Save writes the line and goes on to client',
      (tester) async {
        final repo = _FakeItemRepository([]);
        final sheet = await openNew(tester, repo: repo);
        fillLine(sheet);
        await tester.pump();
        sheet.focusCell(
          PartRowsForm.lineColumns(sheet.sheetDef).last.id,
          row: 0,
        );
        await tester.pump();
        await press(tester, LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Save part 1?'), findsOneWidget);

        await tester.runAsync(() async {
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(repo.created, hasLength(1), reason: 'Save wrote the part');
        expect(
          focusedField(),
          'deal_company',
          reason: 'and the keyboard went to client',
        );
      },
      variant: desktop,
    );

    testWidgets(
      'Tab sequence is item master -> client -> die -> (its raw material) -> '
      'machines -> routing',
      (tester) async {
        AppFlowHooks.createDieFromSheet = (context, draft) async =>
            const DieCreateOutcome.created(
              CreatedRecord(id: '31', title: 'Die 31'),
            );
        AppFlowHooks.createMachineFromSheet = (context, draft) async =>
            const MachineCreateOutcome.created(
              CreatedRecord(id: '41', title: 'Machine 41'),
            );
        addTearDown(() {
          AppFlowHooks.createDieFromSheet = null;
          AppFlowHooks.createMachineFromSheet = null;
        });

        final repo = _FakeItemRepository([]);
        final sheet = await openNew(tester, repo: repo);
        fillLine(sheet);
        await tester.pump();
        sheet.focusCell(
          PartRowsForm.lineColumns(sheet.sheetDef).last.id,
          row: 0,
        );
        await tester.pump();
        await press(tester, LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Save part 1?'), findsOneWidget);

        await tester.runAsync(() async {
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // 1. After saving item master, Tab goes to Client (NOT raw material)
        expect(focusedField(), 'deal_company');

        // 2. Client -> Die Process Master
        await press(tester, LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 300));
        if (listOpen()) {
          await press(tester, LogicalKeyboardKey.tab);
          await tester.pump(const Duration(milliseconds: 300));
        }
        expect(focusedField(), 'deal_quotation');
        for (
          var i = 0;
          i < 10 && focusedField() != 'quick-entry-die-type';
          i += 1
        ) {
          await press(tester, LogicalKeyboardKey.tab);
          await tester.pump(const Duration(milliseconds: 200));
        }
        expect(focusedField(), 'quick-entry-die-type');

        // 3. Die Process Master -> Machines
        for (
          var i = 0;
          i < 15 && focusedField() != 'quick-entry-die-date-in-field';
          i += 1
        ) {
          await press(tester, LogicalKeyboardKey.tab);
          await tester.pump(const Duration(milliseconds: 200));
        }
        expect(focusedField(), 'quick-entry-die-date-in-field');

        // Tab from last die field arrives at Machine Type (dropdown opens on arrival)
        await press(tester, LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          listOpen(),
          isTrue,
          reason: 'Machine Type dropdown opens on arrival',
        );
        await press(tester, LogicalKeyboardKey.escape);
        await tester.pump(const Duration(milliseconds: 200));
        expect(focusedField(), 'quick-entry-machine-type-field');

        // 4. Machines -> Routing
        for (var i = 0; i < 20 && !focusInRouting(); i += 1) {
          await press(tester, LogicalKeyboardKey.tab);
          await tester.pump(const Duration(milliseconds: 200));
        }
        expect(
          focusInRouting(),
          isTrue,
          reason: 'Tab reaches routing after machines',
        );

        // 5. No die is saved on this part (the one typed was never saved), so
        // the raw material has nothing to type: Tab passed it between the
        // die and the machine, and there is no Select die or warning.
        expect(find.text('Search dies'), findsNothing);
        expect(find.text('Select a die first'), findsNothing);
      },
      variant: desktop,
    );

    testWidgets(
      'past the die, the raw material: on Sheet, Tab to Strip, Coil, Roll; '
      'Enter picks one and the cursor goes to Width',
      (tester) async {
        // Owner, 2026-12-04: "enter will go to sheet --> tab to strip, coil,
        // roll and enter to select that form then cursor goes to width".
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [ItemDieLink(id: '31', toolCode: 'D1')],
        );
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
        );
        await tester.pump(const Duration(milliseconds: 50));

        // The raw material straight after the die.
        final order =
            (tester.state(find.byType(ItemMasterSheetScreen)) as dynamic)
                    .keyboardStepIds
                as List<Object>;
        final die = order.indexOf('die');
        expect(die, greaterThanOrEqualTo(0));
        expect(order[die + 1], 'raw_material');
        expect(order, isNot(contains('raw_material_die')));

        // Arriving as Enter past the die does: on Sheet.
        tester
            .state<SheetStepState>(find.byKey(const ValueKey('raw_step')))
            .focusEdge(open: true);
        await tester.pump();
        await tester.pump();
        expect(focusIn(const ValueKey('raw-form-sheet')), isTrue);
        // The other masters fold; the die section keeps only this die.
        expect(_sectionFolded(tester, 'machine_master'), isTrue);
        expect(_sectionFolded(tester, 'routing'), isTrue);
        expect(
          tester.widget<IconButton>(find.byKey(const ValueKey('die_add'))).onPressed,
          isNull,
          reason: 'no new die while this one\'s raw material is typed',
        );

        await press(tester, LogicalKeyboardKey.tab);
        await tester.pump();
        expect(focusIn(const ValueKey('raw-form-strip')), isTrue);
        await press(tester, LogicalKeyboardKey.tab);
        await tester.pump();
        expect(focusIn(const ValueKey('raw-form-coil')), isTrue);
        await press(tester, LogicalKeyboardKey.tab);
        await tester.pump();
        expect(focusIn(const ValueKey('raw-form-roll')), isTrue);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await press(tester, LogicalKeyboardKey.tab);
        await press(tester, LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(focusIn(const ValueKey('raw-form-strip')), isTrue);

        await press(tester, LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pump();
        expect(
          tester
              .widget<MasterDataPanel>(find.byType(MasterDataPanel))
              .readOnly,
          isFalse,
        );
        expect(
          focusIn(const ValueKey('strip-width')),
          isTrue,
          reason: 'Strip picked: the cursor goes to its Width',
        );
        expect(tester.takeException(), isNull);
      },
      variant: desktop,
    );

    testWidgets(
      'leaving the die for its raw material says so first; the die stays '
      'open, and the cursor lands on Sheet once the notice closes',
      (tester) async {
        // Owner, 2026-12-18: "when user enters die data and is being shifted
        // focus and cursor to raw material tab, show a dialog box that
        // moving to raw material".
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [ItemDieLink(id: '31', toolCode: 'D1')],
        );
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
        );
        await tester.pump(const Duration(milliseconds: 50));

        final flow = tester
            .widget<SheetStep>(find.byKey(const ValueKey('raw_step')))
            .flow!;
        flow.moveOn(PartDieSection.step);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Moving to raw material'), findsOneWidget);
        expect(find.text('Die D1'), findsOneWidget);
        expect(focusIn(const ValueKey('raw-form-sheet')), isFalse);

        await tester.pump(defaultSheetMoveNoticeStay);
        for (var i = 0; i < 6; i += 1) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.text('Moving to raw material'), findsNothing);
        expect(focusIn(const ValueKey('raw-form-sheet')), isTrue);
        expect(
          _sectionFolded(tester, 'die_master'),
          isFalse,
          reason: 'its tabs say whose raw material this is',
        );
        expect(tester.takeException(), isNull);
      },
      variant: desktop,
    );

    testWidgets(
      'the keyboard going on from the part folds the part and opens the '
      'next section; a new part opens the part section again',
      (tester) async {
        // Owner, 2026-12-18: "when item is registered and focus is shifting
        // to next module, then collapse earlier module and expand the one
        // being edited module".
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          dies: const [ItemDieLink(id: '31', toolCode: 'D1')],
        );
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
          foldedOnOpen: const {'die_master', 'machine_master', 'routing'},
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(_sectionFolded(tester, 'group_item'), isFalse);
        expect(_sectionFolded(tester, 'die_master'), isTrue);

        final order =
            (tester.state(find.byType(ItemMasterSheetScreen)) as dynamic)
                    .keyboardStepIds
                as List<Object>;
        final flow = tester
            .widget<SheetStep>(find.byKey(const ValueKey('raw_step')))
            .flow!;
        // Made for itself: no company step, so the die is next.
        flow.moveOn(order.first);
        await tester.pump();
        await tester.pump(SheetFold.duration ~/ 2);
        expect(_sectionFolded(tester, 'group_item'), isTrue);
        expect(_sectionFolded(tester, 'die_master'), isFalse);
        await tester.pump(SheetFold.duration);
        await tester.pump();
        expect(
          find.byKey(const ValueKey('section_summary_group_item')),
          findsOneWidget,
          reason: 'folded: the part on one line',
        );

        await tester.tap(find.byKey(const ValueKey('part_add_row')));
        await tester.pump();
        await tester.pump(SheetFold.duration);
        await tester.pump();
        expect(
          _sectionFolded(tester, 'group_item'),
          isFalse,
          reason: 'the new part\'s line is what is typed next',
        );
        expect(tester.takeException(), isNull);
      },
      variant: desktop,
    );

    testWidgets(
      'from Thickness: Grade, Hardness, then Save — past the unit and '
      'the Part Code',
      (tester) async {
        // Owner, 2026-12-01: "from thickness let the Enter go to grade then
        // hardness then save in onboarding sheet item master".
        final sheet = await openNew(tester);
        sheet.addPropertyColumn('Grade');
        sheet.addPropertyColumn('Hardness');
        await tester.pump();
        fillLine(sheet);
        int idOf(String label) =>
            sheet.sheetDef.columns.firstWhere((c) => c.label == label).id;
        final thickness = idOf('Thickness');
        sheet.focusCell(thickness, row: 0);
        await tester.pump();
        expect(focusedField(), 'cell_item_0_$thickness');

        // Arriving on a list opens it; Esc closes it back onto its field.
        Future<void> settle() async {
          await tester.pump(const Duration(milliseconds: 300));
          if (listOpen()) {
            await press(tester, LogicalKeyboardKey.escape);
            await tester.pump(const Duration(milliseconds: 300));
          }
        }

        await press(tester, LogicalKeyboardKey.tab);
        await settle();
        expect(
          focusedField(),
          'cell_item_0_${idOf('Grade')}',
          reason: 'not the thickness unit',
        );
        await press(tester, LogicalKeyboardKey.tab);
        await settle();
        expect(focusedField(), 'cell_item_0_${idOf('Hardness')}');
        await press(tester, LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.text('Save part 1?'),
          findsOneWidget,
          reason: 'past the Part Code, straight to Save',
        );
      },
      variant: desktop,
    );

    testWidgets('Tab goes on from the Part Code when a click put the cursor '
        'there', (tester) async {
      final sheet = await openNew(tester);
      fillLine(sheet);
      final code = PartRowsForm.lineColumns(sheet.sheetDef).last;
      expect(code.bindsTo, SheetBindsTo.partCode);
      sheet.focusCell(code.id, row: 0);
      await tester.pump();
      await press(tester, LogicalKeyboardKey.tab);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Save part 1?'), findsOneWidget);
    }, variant: desktop);

    testWidgets('Discard empties a new line; Esc stays on it', (tester) async {
      final sheet = await openNew(tester);
      fillLine(sheet);
      final last = PartRowsForm.lineColumns(sheet.sheetDef).last.id;
      sheet.focusCell(last, row: 0);
      await tester.pump();

      await press(tester, LogicalKeyboardKey.tab);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Save part 1?'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Save part 1?'), findsNothing);
      expect(focusedField(), 'cell_item_0_$last', reason: 'Esc keeps typing');

      await press(tester, LogicalKeyboardKey.tab);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('step_discard')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(sheet.isRowBlank(0), isTrue, reason: 'Discard put the line back');
      expect(focusedField(), 'deal_company');
    }, variant: desktop);

    testWidgets('an unchanged saved line is passed without asking', (
      tester,
    ) async {
      final patti = _item(id: 500, name: 'Patti', groupId: 11);
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: _FakeItemRepository([patti]),
        size: const Size(1700, 3200),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final sheet = tester
          .widget<PartRowsForm>(find.byType(PartRowsForm))
          .sheet;
      sheet.focusCell(PartRowsForm.lineColumns(sheet.sheetDef).last.id, row: 0);
      await tester.pump();
      await press(tester, LogicalKeyboardKey.tab);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('step_save_dialog')), findsNothing);
      for (
        var i = 0;
        i < 20 && find.textContaining('End of the sheet').evaluate().isEmpty;
        i += 1
      ) {
        await press(tester, LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining('End of the sheet'), findsOneWidget);
    }, variant: desktop);

    testWidgets('Enter on a saved line opens it for editing', (tester) async {
      final patti = _item(id: 500, name: 'Patti', groupId: 11);
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: _FakeItemRepository([patti]),
        size: const Size(1700, 3200),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final sheet = tester
          .widget<PartRowsForm>(find.byType(PartRowsForm))
          .sheet;
      expect(sheet.isRowLocked(0), isTrue);
      sheet.focusCell(
        PartRowsForm.lineColumns(sheet.sheetDef).first.id,
        row: 0,
      );
      await tester.pump();
      await press(tester, LogicalKeyboardKey.enter);
      expect(sheet.isRowLocked(0), isFalse);
    }, variant: desktop);

    testWidgets('Ctrl+Enter saves the line and opens the next one', (
      tester,
    ) async {
      final repo = _FakeItemRepository([]);
      final sheet = await openNew(tester, repo: repo);
      fillLine(sheet);
      sheet.focusCell(PartRowsForm.lineColumns(sheet.sheetDef)[2].id, row: 0);
      await tester.pump();
      await tester.runAsync(() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(repo.created, hasLength(1));
      expect(sheet.rowCount, 2);
      expect(
        focusedField(),
        lineKeys(sheet, row: 1).first,
        reason: 'on the new line\'s Group',
      );
    }, variant: desktop);

    testWidgets(
      'a pick by keyboard leaves focus on the box, and Tab reaches the prompt',
      (tester) async {
        final sheet = await openNew(tester);
        expect(focusedField(), lineKeys(sheet).first);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyS, character: 's');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(sheet.draftAt(0).get(1)?.optionLabel, 'Switch Action');
        expect(
          focusedField(),
          lineKeys(sheet).first,
          reason: 'back on Group after the pick',
        );
        final seen = <String?>[];
        for (
          var i = 0;
          i < 12 &&
              find.byKey(const ValueKey('step_save_dialog')).evaluate().isEmpty;
          i += 1
        ) {
          await press(tester, LogicalKeyboardKey.tab);
          await tester.pump(const Duration(milliseconds: 100));
          seen.add(focusedField());
        }
        expect(
          find.byKey(const ValueKey('step_save_dialog')),
          findsOneWidget,
          reason: 'went $seen',
        );
      },
      variant: desktop,
    );

    testWidgets(
      'a new part name added by keyboard, then Tab on to the prompt',
      (tester) async {
        final sheet = await openNew(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyS, character: 's');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump(const Duration(milliseconds: 300));
        await press(tester, LogicalKeyboardKey.tab);
        await press(tester, LogicalKeyboardKey.tab);
        expect(focusedField(), lineKeys(sheet)[2]);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyL, character: 'l');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.enterText(find.byType(TextField).last, 'Lid Ninety');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump(const Duration(milliseconds: 300));
        expect(sheet.draftAt(0).get(3)?.optionLabel, 'Lid Ninety');
        final seen = <String?>[];
        for (
          var i = 0;
          i < 12 &&
              find.byKey(const ValueKey('step_save_dialog')).evaluate().isEmpty;
          i += 1
        ) {
          await press(tester, LogicalKeyboardKey.tab);
          await tester.pump(const Duration(milliseconds: 100));
          seen.add(focusedField());
        }
        expect(
          find.byKey(const ValueKey('step_save_dialog')),
          findsOneWidget,
          reason: 'went $seen',
        );
      },
      variant: desktop,
    );

    testWidgets(
      'a number typed in Thickness is a gauge; the unit beside it changes that',
      (tester) async {
        final sheet = await openNew(tester);
        final thickness = sheet.sheetDef.columns.firstWhere(
          (c) => c.kind == ColumnKind.gauge,
        );
        final box = find.descendant(
          of: find.byKey(ValueKey('cell_item_0_${thickness.id}')),
          matching: find.byType(TextField),
        );
        await tester.enterText(box, '23');
        await tester.pump();
        expect(sheet.draftAt(0).get(thickness.id)?.optionLabel, '23 Gauge');

        // mm from the unit beside it: the number stays, the unit says what it is.
        await tester.tap(find.byKey(const ValueKey('thickness_unit_0')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'mm');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(sheet.draftAt(0).get(thickness.id)?.optionLabel, '23 mm');

        await tester.enterText(box, '1.2');
        await tester.pump();
        expect(sheet.draftAt(0).get(thickness.id)?.optionLabel, '1.2 mm');
      },
      variant: desktop,
    );

    testWidgets('Shift+Tab goes back without asking', (tester) async {
      final sheet = await openNew(tester);
      fillLine(sheet);
      final keys = lineKeys(sheet);
      sheet.focusCell(PartRowsForm.lineColumns(sheet.sheetDef)[1].id, row: 0);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await press(tester, LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(focusedField(), keys.first);
      expect(find.byKey(const ValueKey('step_save_dialog')), findsNothing);
    }, variant: desktop);

    testWidgets('the company line: Company, Quotation, then its prompt', (
      tester,
    ) async {
      await openNew(tester);
      final form = tester.widget<DealPeopleForm>(find.byType(DealPeopleForm));
      final party = form.controller.clientVendorController.sheetDef
          .columnBoundTo(SheetBindsTo.developedForParty)!;
      form.controller.clientVendorController.updateValue(
        party.id,
        CellValue(columnId: party.id, refId: 5, optionLabel: 'Gold Medal'),
      );
      await tester.pump();
      // Into the company step from the part line's end.
      form.flow!.focusStep(DealPeopleForm.companyStep);
      await tester.pump();
      await tester.pump();
      expect(focusedField(), 'deal_company');
      await press(tester, LogicalKeyboardKey.tab);
      expect(focusedField(), 'deal_quotation');
      await press(tester, LogicalKeyboardKey.tab);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Save Gold Medal?'), findsOneWidget);
      // The part line is blank, so its Save is held back, and says why.
      expect(find.textContaining('cannot be saved yet'), findsOneWidget);
    }, variant: desktop);
  });

  group('the parts are lines, drawn like the people', () {
    testWidgets('no table headings, and no Date or Time to type', (
      tester,
    ) async {
      await _pumpScreen(tester, size: const Size(1600, 3200));
      for (final heading in [
        'Group and item',
        'Created',
        'Action',
        'Save / Edit',
      ]) {
        expect(find.text(heading), findsNothing, reason: heading);
      }
      final form = tester.widget<PartRowsForm>(find.byType(PartRowsForm));
      final stamps = form.sheet.sheetDef.columns.where((c) => c.isStamp);
      expect(stamps, isNotEmpty);
      for (final stamp in stamps) {
        expect(
          find.byKey(ValueKey('cell_item_0_${stamp.id}')),
          findsNothing,
          reason: '${stamp.label} is filled in by the save',
        );
      }
      // Save, then the ×, on the Add property line under the part — no row
      // of their own (user, 2026-11-23) — and no count of the parts.
      final line = tester.getRect(find.byKey(const ValueKey('part_line_0')));
      final save = tester.getRect(find.byKey(const ValueKey('row_save_0')));
      final remove = tester.getRect(find.byKey(const ValueKey('row_remove_0')));
      final addProperty = tester.getRect(
        find.byKey(const ValueKey('mini_table_add_properties_item')),
      );
      expect(
        save.top,
        greaterThanOrEqualTo(line.bottom),
        reason: 'under the line',
      );
      expect(
        (save.center.dy - addProperty.center.dy).abs(),
        lessThan(6),
        reason: 'on the Add property line',
      );
      expect(save.left, greaterThan(addProperty.right));
      expect(remove.left, greaterThanOrEqualTo(save.right));
      expect(find.textContaining('Parts on this sheet'), findsNothing);
    });

    testWidgets('a field opens the sheet\'s own picker and takes the pick', (
      tester,
    ) async {
      await _pumpScreen(tester, size: const Size(1600, 3200));
      await tester.tap(find.byKey(const ValueKey('cell_item_0_1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('Type to filter'), findsOneWidget);
      await tester.tap(find.text('Switch Action').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('cell_item_0_1')),
          matching: find.text('Switch Action'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a saved line is read only and cannot be removed', (
      tester,
    ) async {
      final patti = _item(id: 500, name: 'Patti', groupId: 11);
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: _FakeItemRepository([patti]),
        size: const Size(1600, 3200),
      );
      final form = tester.widget<PartRowsForm>(find.byType(PartRowsForm));
      final partNo = form.sheet.sheetDef.columns.firstWhere(
        (c) => c.bindsTo == SheetBindsTo.partNo,
      );
      final field = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(ValueKey('cell_item_0_${partNo.id}')),
          matching: find.byType(TextField),
        ),
      );
      expect(field.readOnly, isTrue);
      final remove = tester.widget<IconButton>(
        find.byKey(const ValueKey('row_remove_0')),
      );
      expect(remove.onPressed, isNull);
      // Said by the line's × and by the tab's.
      expect(
        find.byTooltip(
          'Saved parts stay in the catalogue — Refresh starts a clear sheet',
        ),
        findsNWidgets(2),
      );
    });

    testWidgets(
      'a die typed on a new line does not follow the cursor to a saved part',
      (tester) async {
        final patti = _item(id: 500, name: 'Patti', groupId: 11);
        AppFlowHooks.createDieFromSheet = (context, draft) async =>
            throw UnimplementedError('not saved in this test');
        addTearDown(() => AppFlowHooks.createDieFromSheet = null);
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1700, 3200),
        );
        PartDieSection dies() =>
            tester.widget<PartDieSection>(find.byType(PartDieSection));
        // No. of Sets: measured per die, so it is what makes the form "typed".
        TextEditingController sets() => tester
            .widget<PickOrTypeField>(
              find.ancestor(
                of: find.byKey(
                  const ValueKey<String>('quick-entry-die-sets-field'),
                  skipOffstage: false,
                ),
                matching: find.byType(PickOrTypeField, skipOffstage: false),
              ),
            )
            .controller;

        await tester.tap(find.byKey(const ValueKey('part_add_row')));
        await tester.pump();
        expect(dies().part, isNull);
        sets().text = '4';
        await tester.pump();

        // Onto the saved part's line: that is not the new line being saved.
        await tester.tap(find.text('Patti').first);
        await tester.pump();
        expect(dies().part?.id, 500);
        expect(
          sets().text,
          isEmpty,
          reason: 'what was typed for the new line stays off Patti',
        );
      },
    );

    testWidgets('a refused line is said in the app\'s toast, not drawn red', (
      tester,
    ) async {
      await _pumpScreen(tester, size: const Size(1600, 3200));
      final sheet = tester
          .widget<PartRowsForm>(find.byType(PartRowsForm))
          .sheet;
      final name = sheet.sheetDef.itemColumn!;
      sheet.updateValue(
        name.id,
        CellValue(columnId: name.id, optionLabel: 'Patti', isNew: true),
      );
      sheet.addRow();
      await tester.pump();
      // Leaving the line writes it, and it is refused: no Group.
      await tester.runAsync(() async {
        sheet.selectRow(1);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('Part 1:'), findsOneWidget);
      // Nothing on the line is outlined red.
      final decorators = tester.widgetList<InputDecorator>(
        find.descendant(
          of: find.byKey(const ValueKey('part_line_0')),
          matching: find.byType(InputDecorator),
        ),
      );
      expect(decorators.every((d) => d.decoration.errorText == null), isTrue);
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('the parts are tabs, each in its own colour', () {
    Gradient? frameColour(WidgetTester tester) =>
        (tester
                    .widget<CustomPaint>(
                      find.byKey(const ValueKey('part_frame')),
                    )
                    .painter
                as PartFramePainter)
            .gradient;
    Gradient? swatch(WidgetTester tester, int row) =>
        (tester
                    .widget<Container>(
                      find.byKey(ValueKey('part_tab_swatch_$row')),
                    )
                    .decoration
                as BoxDecoration)
            .gradient;
    SheetController sheetOf(WidgetTester tester) =>
        tester.widget<PartRowsForm>(find.byType(PartRowsForm)).sheet;
    final colours = SoftErpTheme.partTabGradients;

    // The real crash (an overlay re-attached mid-layout) does not show in a
    // widget test, so the shape that caused it is ruled out instead: nothing
    // under a GlobalKey inside a tab may hold a Tooltip, because that key
    // moves its subtree when another tab opens.
    testWidgets('no tooltip rides on a key that moves between tabs', (
      tester,
    ) async {
      await _pumpScreen(tester, size: const Size(1700, 1200));
      await tester.tap(find.byKey(const ValueKey('part_add_row')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      for (final row in [0, 1]) {
        final moving = find.descendant(
          of: find.byKey(ValueKey('part_tab_$row')),
          matching: find.byWidgetPredicate((w) => w.key is GlobalKey),
        );
        expect(
          find.descendant(of: moving, matching: find.byType(Tooltip)),
          findsNothing,
        );
      }
      await tester.tap(find.byKey(const ValueKey('part_tab_0')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(sheetOf(tester).row, 0);
    });

    testWidgets(
      '+ opens another part in the next colour, and only it is drawn',
      (tester) async {
        await _pumpScreen(tester, size: const Size(1700, 1200));
        expect(find.byKey(const ValueKey('part_tab_0')), findsOneWidget);
        expect(frameColour(tester), colours[0]);

        await tester.tap(find.byKey(const ValueKey('part_add_row')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(sheetOf(tester).rowCount, 2);
        expect(find.byKey(const ValueKey('part_tab_1')), findsOneWidget);
        expect(frameColour(tester), colours[1], reason: 'the new part is open');
        expect(
          swatch(tester, 0),
          colours[0],
          reason: 'the first keeps its own',
        );
        expect(find.byKey(const ValueKey('part_line_1')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('part_line_0')),
          findsNothing,
          reason: 'one part on screen at a time',
        );

        // A click on the other tab: the frame goes back to that part's colour.
        await tester.tap(find.byKey(const ValueKey('part_tab_0')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(sheetOf(tester).row, 0);
        expect(frameColour(tester), colours[0]);
        expect(find.byKey(const ValueKey('part_line_0')), findsOneWidget);
      },
    );

    testWidgets('what was typed on a part waits behind its tab', (
      tester,
    ) async {
      await _pumpScreen(tester, size: const Size(1700, 1200));
      final sheet = sheetOf(tester);
      final name = sheet.sheetDef.itemColumn!;
      sheet.updateTextValue(name.id, 'Patti', row: 0);
      await tester.tap(find.byKey(const ValueKey('part_add_row')));
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('part_tab_1')),
          matching: find.text('New part'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('part_tab_0')),
          matching: find.text('Patti'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('part_tab_0')));
      await tester.pump();
      final cell = sheet.draftAt(0).get(name.id);
      expect(cell?.textValue ?? cell?.optionLabel, 'Patti');
    });

    testWidgets('closing a tab recolours no other, and the last one stays', (
      tester,
    ) async {
      await _pumpScreen(tester, size: const Size(1700, 1200));
      final sheet = sheetOf(tester);
      for (var i = 0; i < 2; i += 1) {
        await tester.tap(find.byKey(const ValueKey('part_add_row')));
        await tester.pump();
      }
      expect(sheet.rowCount, 3);
      await tester.pump(const Duration(milliseconds: 300));
      expect(frameColour(tester), colours[2]);

      // The middle tab goes (blank, so no question): the third part moves up
      // a place and is still the third colour.
      await tester.tap(find.byKey(const ValueKey('part_tab_close_1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(sheet.rowCount, 2);
      sheet.selectRow(1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(frameColour(tester), colours[2]);
      expect(swatch(tester, 0), colours[0]);

      // A part opened now takes the fourth colour, not the freed second.
      await tester.tap(find.byKey(const ValueKey('part_add_row')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(frameColour(tester), colours[3]);

      await tester.tap(find.byKey(const ValueKey('part_tab_close_2')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('part_tab_close_1')));
      await tester.pump();
      expect(sheet.rowCount, 1);
      await tester.tap(find.byKey(const ValueKey('part_tab_close_0')));
      await tester.pump();
      expect(sheet.rowCount, 1, reason: 'a sheet always keeps one part');
      expect(find.byTooltip('A sheet always keeps one part'), findsWidgets);
    });

    testWidgets('a saved part opened on the sheet is the first colour', (
      tester,
    ) async {
      final patti = _item(id: 500, name: 'Patti', groupId: 11);
      await _pumpScreen(
        tester,
        initialItems: [patti],
        repository: _FakeItemRepository([patti]),
        size: const Size(1700, 1200),
      );
      await tester.pump(const Duration(milliseconds: 300));
      // The blank row the sheet starts with gave way to the part: one tab,
      // and it did not use a colour up.
      expect(frameColour(tester), colours[0]);
      await tester.tap(find.byKey(const ValueKey('part_add_row')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(frameColour(tester), colours[1]);
    });

    testWidgets('the open tab and the frame are one outline', (tester) async {
      const frame = Rect.fromLTRB(10, 60, 900, 600);
      final plain = PartFramePainter.outline(frame: frame);
      expect(
        plain.getBounds().top,
        closeTo(60, 0.01),
        reason: 'no tab, no bump',
      );

      const tab = Rect.fromLTRB(300, 14, 520, 60);
      final joined = PartFramePainter.outline(frame: frame, tab: tab);
      expect(joined.getBounds().top, lessThan(20), reason: 'up round the tab');
      expect(
        joined.contains(const Offset(410, 40)),
        isTrue,
        reason: 'in the tab',
      );
      expect(
        joined.contains(const Offset(200, 40)),
        isFalse,
        reason: 'beside it',
      );
      expect(
        joined.contains(const Offset(410, 300)),
        isTrue,
        reason: 'the sheet',
      );

      // Scrolled out of the strip: the frame is left plain, not half a tab.
      final gone = PartFramePainter.outline(
        frame: frame,
        tab: tab,
        viewport: const Rect.fromLTRB(500, 14, 800, 60),
      );
      expect(gone.getBounds().top, closeTo(60, 0.01));
    });

    testWidgets('the fifth part takes the first colour again', (tester) async {
      final all = PartTabColors();
      final keys = [for (var i = 0; i < 5; i += 1) Object()];
      all.sync(keys);
      expect([for (final k in keys) all.indexOf(k)], [0, 1, 2, 3, 0]);
    });

    testWidgets(
      'Ctrl+Tab goes to the next part and round again',
      (tester) async {
        await _pumpScreen(tester, size: const Size(1700, 1200));
        final sheet = sheetOf(tester);
        await tester.tap(find.byKey(const ValueKey('part_add_row')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(sheet.row, 1);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(sheet.row, 0);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(sheet.row, 1);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      '3-dot menu opens on the left when multiple parts exist and allows navigating',
      (tester) async {
        await _pumpScreen(tester, size: const Size(1700, 1200));
        final sheet = sheetOf(tester);
        // With 1 part, 3-dot overflow menu is not shown
        expect(find.byKey(const ValueKey('parts_overflow_menu')), findsNothing);

        // Add a part -> 2 parts -> 3-dot menu appears on the left
        await tester.tap(find.byKey(const ValueKey('part_add_row')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(sheet.row, 1);
        expect(
          find.byKey(const ValueKey('parts_overflow_menu')),
          findsOneWidget,
        );

        // Open the 3-dot menu
        await tester.tap(find.byKey(const ValueKey('parts_overflow_menu')));
        await tester.pumpAndSettle();
        expect(find.textContaining('OPEN PARTS (2)'), findsOneWidget);

        // Tap on Part 1 in the menu
        await tester.tap(find.byKey(const ValueKey('parts_menu_item_0')));
        await tester.pumpAndSettle();
        expect(sheet.row, 0);
      },
    );
  });

  group('it fits the windows it is opened in', () {
    // Overflow is how this screen has failed before — a 6.5px identity row, a
    // 72px sidebar, a 1px title bar. Each was found by a test that happened to
    // be looking elsewhere.
    for (final width in [1280.0, 1366.0, 1600.0, 1920.0]) {
      testWidgets('no section overflows at ${width.toInt()}px', (tester) async {
        await _pumpScreen(tester, size: Size(width, 1000));

        for (final section in [
          'Item Master',
          'Developed For',
          'Die Process Master',
          'Machines',
        ]) {
          await tester.tap(find.text(section).first);
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: '$section at ${width.toInt()}px',
          );
        }
      });
    }
  });

  // One part, several companies, each with its own quotation (2026-11-24).
  group('one part, several companies', () {
    const gold = DevelopedFor(
      kind: DevelopedForKind.client,
      clientId: 5,
      companyName: 'Gold Medal',
      quotationAmount: 45000,
    );
    const silver = DevelopedFor(
      kind: DevelopedForKind.client,
      clientId: 6,
      companyName: 'Silver Line',
      quotationAmount: 52000,
    );

    /// A new part with its group, type and name filled in.
    Future<SheetController> newPart(
      WidgetTester tester,
      _FakeItemRepository repo,
    ) async {
      await _pumpScreen(tester, repository: repo, size: const Size(1800, 3200));
      final sheet = tester
          .widget<PartRowsForm>(find.byType(PartRowsForm))
          .sheet;
      final def = sheet.sheetDef;
      final group = def.groupColumn!;
      final trunk = sheet.options.firstWhere((o) => o.columnId == group.id);
      sheet.updateValue(
        group.id,
        CellValue(
          columnId: group.id,
          optionId: trunk.id,
          optionLabel: trunk.label,
        ),
      );
      final type = def.columns.firstWhere((c) => c.parentId == group.id);
      final kind = sheet.options.firstWhere(
        (o) => o.columnId == type.id && o.parentOptionId == trunk.id,
      );
      sheet.updateValue(
        type.id,
        CellValue(
          columnId: type.id,
          optionId: kind.id,
          optionLabel: kind.label,
        ),
      );
      final name = def.itemColumn!;
      sheet.updateValue(
        name.id,
        CellValue(
          columnId: name.id,
          optionLabel: 'Two Quote Patti',
          isNew: true,
        ),
      );
      await tester.pump();
      return sheet;
    }

    ItemMasterController controllerOf(WidgetTester tester) => tester
        .widget<DealPeopleForm>(
          find.byType(DealPeopleForm, skipOffstage: false),
        )
        .controller;

    void company(
      ItemMasterController controller,
      int id,
      String name,
      String quote,
    ) {
      final deals = controller.clientVendorController;
      final party = deals.sheetDef.columnBoundTo(
        SheetBindsTo.developedForParty,
      )!;
      final quotation = deals.sheetDef.columnBoundTo(
        SheetBindsTo.developedForQuotation,
      )!;
      deals.updateValue(
        party.id,
        CellValue(columnId: party.id, refId: id, optionLabel: name),
      );
      deals.updateValue(
        quotation.id,
        CellValue(columnId: quotation.id, textValue: quote),
      );
    }

    Future<void> openDevelopedFor(WidgetTester tester) async {
      final toggle = find.byKey(const ValueKey('section_toggle_client_vendor'));
      if (find.byType(DealPeopleForm).evaluate().isEmpty) {
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pump();
        // Opened, not still sliding open: a tap lands in what is drawn.
        await tester.pump(SheetFold.duration);
      }
    }

    testWidgets('a second company and its quotation are saved with the part', (
      tester,
    ) async {
      final repo = _FakeItemRepository([]);
      await newPart(tester, repo);
      await openDevelopedFor(tester);
      final controller = controllerOf(tester);
      company(controller, 5, 'Gold Medal', '45000');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('company_add')));
      await tester.pump();
      expect(controller.dealTabCount, 2);
      expect(find.byKey(const ValueKey('company_tab_1')), findsOneWidget);
      company(controller, 6, 'Silver Line', '52000');
      await tester.pump();
      expect(
        find.text('Silver Line'),
        findsWidgets,
        reason: 'the tab takes the company\'s name',
      );

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('row_save_0')));
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await tester.pump();
      expect(repo.created, hasLength(1), reason: controller.statusBarMessage);
      final made = repo.created.single;
      expect(made.deals!.map((d) => (d.clientId, d.quotationAmount)), [
        (5, 45000.0),
        (6, 52000.0),
      ]);
      expect(
        made.developedFor?.clientId,
        5,
        reason: 'the first company is the part\'s mirror',
      );
    });

    testWidgets('one company on two tabs is refused, saying which', (
      tester,
    ) async {
      final repo = _FakeItemRepository([]);
      await newPart(tester, repo);
      await openDevelopedFor(tester);
      final controller = controllerOf(tester);
      company(controller, 5, 'Gold Medal', '45000');
      controller.addDeal();
      company(controller, 5, 'Gold Medal', '1');
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('row_save_0')));
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await tester.pump();
      expect(repo.created, isEmpty);
      expect(
        controller.statusBarMessage,
        contains('Gold Medal is on two company tabs'),
      );
    });

    testWidgets(
      'a part opened with two companies shows two tabs; each tab its own quotation',
      (tester) async {
        final patti = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          developedFor: gold,
          deals: const [gold, silver],
        );
        await _pumpScreen(
          tester,
          initialItems: [patti],
          repository: _FakeItemRepository([patti]),
          size: const Size(1800, 3200),
          foldedOnOpen: ItemMasterSheetScreen.defaultFoldedOnOpen,
        );
        // Folded, the one line names both, each with what it quoted.
        final summary = find.byKey(
          const ValueKey('section_summary_client_vendor'),
        );
        expect(
          find.descendant(
            of: summary,
            matching: find.textContaining('Silver Line'),
          ),
          findsWidgets,
        );
        await openDevelopedFor(tester);
        expect(find.byKey(const ValueKey('company_tab_0')), findsOneWidget);
        expect(find.byKey(const ValueKey('company_tab_1')), findsOneWidget);
        final controller = controllerOf(tester);
        expect(controller.dealPartyName, 'Gold Medal');
        await tester.tap(find.byKey(const ValueKey('company_tab_1')));
        await tester.pump();
        expect(controller.dealPartyName, 'Silver Line');
        expect(
          find.textContaining('52,000'),
          findsWidgets,
          reason: 'its own quotation, on its tab',
        );
      },
    );
  });

  group('versions: ‹ Part No › (Docs/architecture/16-part-versions.md)', () {
    ItemVariationNodeDefinition alloy(int itemId, String value) =>
        ItemVariationNodeDefinition(
          id: itemId * 10,
          itemId: itemId,
          parentNodeId: null,
          kind: ItemVariationNodeKind.property,
          name: 'Alloy',
          displayName: 'Alloy',
          position: 0,
          isArchived: false,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          inputType: 'Material',
          children: [
            ItemVariationNodeDefinition(
              id: itemId * 10 + 1,
              itemId: itemId,
              parentNodeId: itemId * 10,
              kind: ItemVariationNodeKind.value,
              name: value,
              displayName: value,
              position: 0,
              isArchived: false,
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026),
              inputType: 'Text',
              children: const [],
            ),
          ],
        );
    ItemDefinition patti(int id, int partNo, String metal, {String? code}) =>
        ItemDefinition(
          id: id,
          name: 'Patti',
          alias: '',
          displayName: 'Patti',
          partNo: partNo,
          partCode: code ?? 'SADP$partNo',
          quantity: 0,
          groupId: 11,
          unitId: 7,
          isArchived: false,
          usageCount: 0,
          createdAt: DateTime(2026, 5, partNo),
          updatedAt: DateTime(2026, 5, partNo),
          variationTree: [alloy(id, metal)],
        );
    SheetController sheetOf(WidgetTester tester) =>
        tester.widget<PartRowsForm>(find.byType(PartRowsForm)).sheet;
    String pill(WidgetTester tester, int i) {
      final text = find.descendant(
        of: find.byKey(ValueKey('version_pill_$i')),
        matching: find.byType(Text),
      );
      return tester.widget<Text>(text).data!;
    }

    Future<void> tap(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pump();
    }

    testWidgets(
      'a version flipped to is the sheet\'s part: its own row, what differs '
      'marked, closed again on the way back',
      (tester) async {
        final one = patti(601, 1, 'Brass');
        final two = patti(602, 2, 'Copper');
        final repo = _FakeItemRepository([one, two]);
        await _pumpScreen(tester, initialItems: [two], repository: repo);

        expect(find.byKey(const ValueKey('part_version_bar')), findsOneWidget);
        expect(pill(tester, 0), 'No. 1');
        expect(pill(tester, 1), 'No. 2');
        expect(find.byKey(const ValueKey('version_back')), findsNothing);

        // ‹ makes No. 1 the sheet's part — what everything below follows
        // (its die, machines, routing, raw material) — closed, as saved.
        await tap(tester, 'version_prev');
        final sheet = sheetOf(tester);
        expect(sheet.draft.entityId, 601);
        expect(sheet.rowCount, 2);
        expect(sheet.isRowLocked(sheet.row), isTrue, reason: 'its Edit opens it');
        expect(find.byKey(const ValueKey('version_changed_6')), findsOneWidget,
            reason: 'Alloy: Brass on No. 1, Copper on No. 2');
        expect(find.byKey(const ValueKey('version_changed_4')), findsOneWidget,
            reason: 'the Part No');
        expect(find.byKey(const ValueKey('version_changed_3')), findsNothing,
            reason: 'the same name');

        // Back: No. 2 again, and the row opened to show No. 1 is closed.
        await tap(tester, 'version_back');
        expect(sheetOf(tester).draft.entityId, 602);
        expect(sheetOf(tester).rowCount, 1);
        expect(find.byKey(const ValueKey('version_changed_6')), findsNothing);
        expect(find.byKey(const ValueKey('version_back')), findsNothing);
      },
    );

    testWidgets('a new version, and flipping from it neither saves nor loses it', (
      tester,
    ) async {
      final one = patti(611, 1, 'Brass');
      final two = patti(612, 2, 'Copper');
      final repo = _FakeItemRepository([one, two]);
      await _pumpScreen(tester, initialItems: [two], repository: repo);

      await tap(tester, 'version_new');
      final sheet = sheetOf(tester);
      expect(sheet.rowCount, 2);
      expect(sheet.draft.entityId, isNull, reason: 'a new part');
      expect(sheet.draft.get(3)?.textValue ?? sheet.draft.get(3)?.optionLabel, 'Patti');
      expect(sheet.draft.get(6)?.optionLabel, 'Copper', reason: 'properties copied');
      expect(sheet.draft.get(4)?.intValue, 3, reason: 'the next Part No');
      expect(pill(tester, 2), 'No. 3 · adding');

      // To No. 1 and back: the new line is not saved by leaving it.
      await tap(tester, 'version_pill_0');
      await tester.pumpAndSettle();
      expect(sheetOf(tester).draft.entityId, 611);
      expect(repo.created, isEmpty, reason: 'moving to a version is not done');
      await tap(tester, 'version_back');
      await tester.pumpAndSettle();
      expect(sheetOf(tester).draft.entityId, isNull);
      expect(sheetOf(tester).draft.get(6)?.optionLabel, 'Copper');
      expect(sheetOf(tester).rowCount, 2, reason: 'No. 1 closed again');
      expect(repo.created, isEmpty);
    });

    testWidgets('a version being changed keeps its tab when flipped away from', (
      tester,
    ) async {
      final one = patti(621, 1, 'Brass');
      final two = patti(622, 2, 'Copper');
      final repo = _FakeItemRepository([one, two]);
      await _pumpScreen(tester, initialItems: [two], repository: repo);

      await tap(tester, 'version_prev');
      final sheet = sheetOf(tester);
      expect(sheet.draft.entityId, 621);
      // Its line's Edit, then a change.
      sheet.setRowLocked(sheet.row, false);
      sheet.updateValue(6, const CellValue(columnId: 6, optionLabel: 'Steel'));
      await tester.pump();
      expect(pill(tester, 0), 'No. 1 · changing');

      await tap(tester, 'version_back');
      expect(sheetOf(tester).draft.entityId, 622);
      expect(sheetOf(tester).rowCount, 2, reason: 'the change waits on its row');
      await tap(tester, 'version_pill_0');
      expect(sheetOf(tester).draft.get(6)?.optionLabel, 'Steel');
    });

    testWidgets('two versions of one Part No are told apart by their code', (
      tester,
    ) async {
      final brass = patti(631, 1, 'Brass', code: 'ADPB1');
      final steel = patti(632, 1, 'MildSteel', code: 'ADPM1');
      final two = patti(633, 2, 'Copper', code: 'ADPC2');
      final repo = _FakeItemRepository([brass, steel, two]);
      await _pumpScreen(tester, initialItems: [steel], repository: repo);

      expect(pill(tester, 0), 'No. 1 · ADPB1');
      expect(pill(tester, 1), 'No. 1 · ADPM1');
      expect(pill(tester, 2), 'No. 2');
    });

    testWidgets('a new line naming a saved part offers its properties', (
      tester,
    ) async {
      final one = patti(641, 1, 'Brass');
      final repo = _FakeItemRepository([one]);
      await _pumpScreen(tester, repository: repo);
      final sheet = sheetOf(tester);
      sheet.setOption(1, const ColumnOption(id: 10, columnId: 1, label: 'Switch Action'));
      sheet.setOption(
        2,
        const ColumnOption(id: 11, columnId: 2, parentOptionId: 10, label: 'Dolly'),
      );
      sheet.setOption(
        3,
        const ColumnOption(id: 641, columnId: 3, parentOptionId: 11, label: 'Patti'),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey('part_version_bar')), findsOneWidget);
      expect(find.byKey(const ValueKey('version_new')), findsNothing,
          reason: 'it is the new one already');
      await tap(tester, 'version_take_properties');
      expect(sheet.draft.get(6)?.optionLabel, 'Brass');
      expect(find.byKey(const ValueKey('version_take_properties')), findsNothing);
    });
  });


  // A die made for one part, picked on another (2026-12-11). The die is one
  // tool and both parts are on it; what each is cut from on it is its own.
  group('a die already made, used on another part', () {
    const d1 = ItemDieLink(id: '31', toolCode: 'D1', dieType: 'cutting');
    final planA = PenPaperBaseline.blank().copyWith(
      formChosen: true,
      sheetWidthInches: 48,
    );

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 6; i += 1) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> pickExisting(WidgetTester tester, String code) async {
      final picker = find.byKey(const ValueKey('die_existing_picker'));
      await tester.ensureVisible(picker);
      await tester.pump();
      await tester.tap(picker);
      await settle(tester);
      await tester.runAsync(() async {
        await tester.tap(find.text(code).last);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await settle(tester);
    }

    MasterDataPanel raw(WidgetTester tester) =>
        tester.widget<MasterDataPanel>(find.byType(MasterDataPanel));

    testWidgets(
      'a saved part: the die is linked beside the first part\'s, its raw '
      'material starts blank and saves for this part alone',
      (tester) async {
        final a = _item(id: 500, name: 'Patti', groupId: 11, dies: const [d1]);
        final b = _item(id: 501, name: 'Lid', groupId: 11, partCode: 'SADL49');
        final repo = _SharedDieRepository([a, b], {'31': d1})
          ..diePlans[500] = {31: planA};
        await _pumpScreen(
          tester,
          initialItems: [b],
          repository: repo,
          size: const Size(1700, 3200),
        );
        PartDieSection dies() =>
            tester.widget<PartDieSection>(find.byType(PartDieSection));
        expect(dies().part?.id, 501);
        expect(
          dies().existingDies?.map((die) => die.toolCode),
          ['D1'],
          reason: 'the die made for Patti is offered',
        );

        await pickExisting(tester, 'D1');
        expect(repo.updated.single.id, 501, reason: 'only this part is written');
        expect(repo.updated.single.dieIds, ['31']);
        expect(
          repo.stored.firstWhere((i) => i.id == 500).dies.single.id,
          '31',
          reason: 'Patti is still on the die',
        );

        // The die's tab opened by itself, and the raw material is this
        // part's for it: blank, not Patti's 48 inch sheet.
        expect(_rawTitle(tester), 'Raw material · D1');
        expect(raw(tester).readOnly, isFalse);
        expect(raw(tester).baseline.sheetWidthInches, 0);
        expect(raw(tester).baseline.formChosen, isFalse);

        final planB = raw(tester).baseline.copyWith(
          formChosen: true,
          sheetWidthInches: 36,
        );
        await tester.runAsync(() async {
          raw(tester).onSave(planB);
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        expect(repo.savedDiePlans.single.$1, 501);
        expect(repo.savedDiePlans.single.$2, 31);
        expect(repo.savedDiePlans.single.$3.sheetWidthInches, 36);
        expect(
          repo.diePlans[500]![31]!.sheetWidthInches,
          48,
          reason: 'Patti\'s raw material for the same die is untouched',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'a part still being typed: the die and its raw material are held on '
      'the row, and written for the new part when it is saved',
      (tester) async {
        final a = _item(id: 500, name: 'Patti', groupId: 11, dies: const [d1]);
        final repo = _SharedDieRepository([a], {'31': d1})
          ..diePlans[500] = {31: planA};
        await _pumpScreen(
          tester,
          repository: repo,
          size: const Size(1700, 3200),
        );
        final sheet = tester
            .widget<PartRowsForm>(find.byType(PartRowsForm))
            .sheet;
        final def = sheet.sheetDef;
        final group = def.groupColumn!;
        final trunk = sheet.options.firstWhere((o) => o.columnId == group.id);
        sheet.updateValue(
          group.id,
          CellValue(
            columnId: group.id,
            optionId: trunk.id,
            optionLabel: trunk.label,
          ),
        );
        final type = def.columns.firstWhere((c) => c.parentId == group.id);
        final kind = sheet.options.firstWhere(
          (o) => o.columnId == type.id && o.parentOptionId == trunk.id,
        );
        sheet.updateValue(
          type.id,
          CellValue(
            columnId: type.id,
            optionId: kind.id,
            optionLabel: kind.label,
          ),
        );
        final name = def.itemColumn!;
        sheet.updateValue(
          name.id,
          CellValue(columnId: name.id, optionLabel: 'Lid', isNew: true),
        );
        await tester.pump();
        PartDieSection dies() =>
            tester.widget<PartDieSection>(find.byType(PartDieSection));
        expect(dies().part, isNull, reason: 'not saved yet');

        await pickExisting(tester, 'D1');
        expect(dies().stagedExisting.single.id, '31');
        expect(repo.updated, isEmpty, reason: 'nothing is linked yet');
        expect(repo.created, isEmpty);

        // Its tab is open and its raw material can be typed before the part
        // exists — blank, not Patti's.
        expect(_rawTitle(tester), 'Raw material · D1');
        expect(raw(tester).readOnly, isFalse);
        expect(raw(tester).baseline.sheetWidthInches, 0);
        final planB = raw(tester).baseline.copyWith(
          formChosen: true,
          sheetWidthInches: 36,
        );
        raw(tester).onSave(planB);
        await tester.pump();
        expect(repo.savedDiePlans, isEmpty, reason: 'held: there is no part');
        expect(raw(tester).baseline.sheetWidthInches, 36, reason: 'kept');

        await tester.runAsync(() async {
          await tester.tap(find.byKey(const ValueKey('row_save_0')));
          await Future<void>.delayed(const Duration(milliseconds: 150));
        });
        await tester.pump();
        await tester.pump();

        expect(repo.created, hasLength(1), reason: 'the part saved');
        final made = repo.stored.last.id;
        expect(repo.updated.single.id, made);
        expect(repo.updated.single.dieIds, ['31'], reason: 'linked, not made');
        expect(repo.savedDiePlans.single.$1, made);
        expect(repo.savedDiePlans.single.$2, 31);
        expect(repo.savedDiePlans.single.$3.sheetWidthInches, 36);
        expect(dies().stagedExisting, isEmpty, reason: 'no longer held');
        expect(
          repo.stored.firstWhere((i) => i.id == 500).dies.single.id,
          '31',
        );
        expect(repo.diePlans[500]![31]!.sheetWidthInches, 48);
        expect(tester.takeException(), isNull);
      },
    );
  });
}

/// A part's gallery, as the server would answer it.
class _GalleryRepository extends EntityPhotoRepository {
  _GalleryRepository(this.photos) : super(baseUrl: '', useMockResponses: true);

  final List<PartPhoto> photos;

  @override
  Future<List<PartPhoto>> partPhotos(
    String itemId, {
    String owner = PhotoOwner.item,
  }) async => photos;
}

/// Applies a part's die list as the server does — a whole replace of THAT
/// part's links, from the dies master — so a part re-read lists its dies.
class _SharedDieRepository extends _FakeItemRepository {
  _SharedDieRepository(super.stored, this.master);

  final Map<String, ItemDieLink> master;

  @override
  Future<ItemDefinition> updateItem(UpdateItemInput input) async {
    updated.add(input);
    final at = stored.indexWhere((i) => i.id == input.id);
    final current = stored[at];
    return stored[at] = _item(
      id: current.id,
      name: current.name,
      groupId: current.groupId,
      partCode: current.partCode,
      dies: [
        for (final id in input.dieIds)
          if (master[id] != null) master[id]!,
      ],
    );
  }
}
