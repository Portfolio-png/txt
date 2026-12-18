import 'package:core_erp/features/groups/data/repositories/group_repository.dart';
import 'package:core_erp/features/groups/domain/group_definition.dart';
import 'package:core_erp/features/groups/domain/group_inputs.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'package:core_erp/features/items/data/item_sheet_binding.dart';
import 'package:core_erp/features/items/data/repositories/item_repository.dart';
import 'package:core_erp/features/items/domain/developed_for.dart';
import 'package:core_erp/features/items/domain/item_definition.dart';
import 'package:core_erp/features/items/domain/item_inputs.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:core_erp/sheet/sheet.dart';
import 'package:core_erp/sheet/sheet_engine.dart';
import 'package:flutter_test/flutter_test.dart';

// Opening an existing part on the sheet, and saving it back.
//
// Phase 2 could only create. A sheet that can load has three ways to go wrong
// that a sheet that cannot does not have, and each of these guards one:
//
//  * the loaded part reads as colliding with itself, because its own code is
//    in `existingCodes`;
//  * saving it files a SECOND part, because a row had nothing to say it was an
//    edit;
//  * saving it wipes the photo, the attachments and the pipeline, because
//    `UpdateItemInput` is a full replace.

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
  // Whole-item saves and the editor read the part fresh from the server
  // (B42). Here the server is this fake's own list.
  @override
  Future<ItemDefinition?> getItemFresh(int id) async {
    for (final item in await getItems()) {
      if (item.id == id) return item;
    }
    return null;
  }

  _FakeItemRepository(this.stored);

  final List<ItemDefinition> stored;
  final List<CreateItemInput> created = [];
  final List<UpdateItemInput> updated = [];

  /// Refuse every create with this message.
  String? refuseWith;

  /// Refuse a create whose part name is in here — one bad row among good ones.
  final Set<String> refuseRowsNamed = {};
  int _nextId = 700;

  @override
  Future<void> init() async {}

  @override
  Future<List<ItemDefinition>> getItems() async => List.of(stored);

  @override
  Future<ItemDefinition> createItem(CreateItemInput input) async {
    if (refuseWith != null) throw Exception(refuseWith);
    if (refuseRowsNamed.contains(input.name)) {
      throw Exception('"${input.name}" already exists in this group.');
    }
    created.add(input);
    final id = _nextId++;
    final item = _item(
      id: id,
      name: input.name,
      groupId: input.groupId,
      partCode: input.partCode ?? 'AUTO$id',
    );
    stored.add(item);
    return item;
  }

  @override
  Future<ItemDefinition> updateItem(UpdateItemInput input) async {
    updated.add(input);
    return _item(
      id: input.id,
      name: input.name,
      groupId: input.groupId,
      partCode: input.partCode ?? 'KEPT',
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ItemDefinition _item({
  required int id,
  required String name,
  required int groupId,
  String partCode = 'SADP48',
  int? partNo = 48,
  String photoUrl = '',
  String cadFileKey = '',
  String? defaultPipelineId,
  List<ItemAttachmentDefinition> attachments = const [],
  List<ItemVariationNodeDefinition> variationTree = const [],
  DevelopedFor? developedFor,
}) {
  return ItemDefinition(
    id: id,
    name: name,
    alias: '',
    displayName: name,
    partNo: partNo,
    partCode: partCode,
    quantity: 0,
    groupId: groupId,
    unitId: 7,
    developedFor: developedFor ?? DevelopedFor.empty,
    isArchived: false,
    usageCount: 0,
    createdAt: DateTime(2026, 5, 15, 10, 5),
    updatedAt: DateTime(2026, 5, 15, 10, 5),
    variationTree: variationTree,
    photoUrl: photoUrl,
    cadFileKey: cadFileKey,
    defaultPipelineId: defaultPipelineId,
    attachments: attachments,
  );
}

GroupDefinition _group({
  required int id,
  required String name,
  int? parentGroupId,
  int? unitId = 7,
}) {
  return GroupDefinition(
    id: id,
    name: name,
    groupType: 'item',
    groupStructure: 'Standard',
    parentGroupId: parentGroupId,
    unitId: unitId,
    isArchived: false,
    usageCount: 0,
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
  );
}

SheetDef _itemSheet() => SheetDef(
  id: 1,
  key: 'item',
  title: 'Item Master 1',
  columns: itemSheetColumns,
);

void main() {
  group('the production sheet declares its bindings', () {
    test('every column that feeds something says what', () {
      // The gap this guards: these ten columns carried NO `bindsTo` at all
      // while the binding and its tests were written against a parallel copy
      // that did. Wired together as they were, a save would have mapped
      // nothing.
      final bound = {
        for (final column in itemSheetColumns)
          if (column.bindsTo != null) column.bindsTo!,
      };
      expect(bound, contains(SheetBindsTo.group));
      expect(bound, contains(SheetBindsTo.set));
      expect(bound, contains(SheetBindsTo.name));
      expect(bound, contains(SheetBindsTo.partNo));
      expect(bound, contains(SheetBindsTo.partCode));
      expect(bound, contains(SheetBindsTo.createdDate));
      expect(bound, contains(SheetBindsTo.createdTime));
      expect(
        bound.where(SheetBindsTo.isVariation).length,
        2,
        reason:
            'Alloy and Thickness are the recipe columns the sheet ships '
            'with; the + adds more',
      );
      expect(
        itemSheetColumns.every((c) => c.bindsTo != null),
        isTrue,
        reason: 'a column with no binding is a cell that goes nowhere',
      );
    });

    test('the recipe columns mirror the item model’s own input types', () {
      final sheet = _itemSheet();
      expect(
        sheet.columnBoundTo('${SheetBindsTo.variationPrefix}Alloy')!.kind,
        ColumnKind.material,
      );
      expect(
        sheet.columnBoundTo('${SheetBindsTo.variationPrefix}Thickness')!.kind,
        ColumnKind.gauge,
        reason: 'a gauge is not a quantity: Units.parse rejects the suffix',
      );
    });

    test('the party sheet writes only the writable fields', () {
      final writable = {
        SheetBindsTo.developedForParty,
        SheetBindsTo.developedForQuotation,
      };
      final readOnly = {
        SheetBindsTo.developedForContact,
        SheetBindsTo.developedForDesignation,
        SheetBindsTo.developedForPhone,
        SheetBindsTo.developedForEmail,
      };
      final bound = {
        for (final c in partySheetColumns)
          if (c.bindsTo != null) c.bindsTo!,
      };
      expect(bound.intersection(writable), writable);
      expect(
        bound.intersection(readOnly),
        readOnly,
        reason: 'shown as projections of the party, never written',
      );
    });

    test('the sheet collects the quotation but not the development cost', () {
      final sheet = SheetDef(
        id: 2,
        key: 'item_party',
        title: 'Party',
        columns: partySheetColumns,
      );
      expect(
        sheet.columnBoundTo(SheetBindsTo.developedForQuotation),
        isNotNull,
      );
      expect(
        sheet.columnBoundTo(SheetBindsTo.developedForCost),
        isNull,
        reason:
            'the cost column was removed from this sheet; the field and '
            'its binding stay, so a null cost must keep reading as "not '
            'known" rather than as zero',
      );
    });
  });

  group('columnBoundTo', () {
    test('finds a column by what it feeds, not by its id', () {
      final sheet = _itemSheet();
      expect(sheet.columnBoundTo(SheetBindsTo.name)!.label, 'Part Name');
      expect(sheet.columnBoundTo(SheetBindsTo.partCode)!.label, 'Part Code');
      expect(sheet.columnBoundTo('variation:Nothing'), isNull);
    });

    test('variationColumns are the recipe, in sheet order', () {
      expect(_itemSheet().variationColumns.map((c) => c.label), [
        'Alloy',
        'Thickness',
      ]);
    });
  });

  group('loading a record', () {
    test('a loaded part does not collide with itself', () async {
      // `existingCodes` and `existingPaths` come from the live table, so the
      // part being edited is in both. Loaded through `replaceRows` the sheet
      // flags a code the user never touched.
      final controller = SheetController(
        sheetDef: _itemSheet(),
        // 47 used, so the auto code derives SADP48 — the same code the live
        // table already holds for this very part.
        counters: {'Switch Action › Dolly › Patti': 47},
        existingCodes: {'SADP48'},
        existingPaths: {'switch action › dolly › patti'},
        options: const [
          ColumnOption(id: 10, columnId: 1, label: 'Switch Action'),
          ColumnOption(id: 11, columnId: 2, parentOptionId: 10, label: 'Dolly'),
          ColumnOption(id: 12, columnId: 3, parentOptionId: 11, label: 'Patti'),
        ],
      );
      addTearDown(controller.dispose);

      final row = SheetDraft(
        sheetKey: 'item',
        entityId: 500,
        values: {
          1: const CellValue(
            columnId: 1,
            optionId: 10,
            optionLabel: 'Switch Action',
          ),
          2: const CellValue(columnId: 2, optionId: 11, optionLabel: 'Dolly'),
          3: const CellValue(columnId: 3, optionId: 12, optionLabel: 'Patti'),
          5: const CellValue(
            columnId: 5,
            textValue: 'SADP48',
            mode: ValueMode.edit,
          ),
        },
      );

      controller.replaceRows([row.clone()]);
      // A duplicate name is no longer an error (2026-11-25), only told; the
      // trap guarded here is the typed code below, which still collides.
      expect(controller.errors[3], isNull);
      expect(
        controller.errors[5]?.code,
        'code_used',
        reason: 'a TYPED code is a claim, so it collides',
      );

      controller.loadRecords([row.clone()]);
      expect(
        controller.errors[3]?.code,
        isNot('duplicate_item'),
        reason: 'a part does not already exist under its own group path',
      );
      expect(
        controller.errors[5],
        isNull,
        reason: 'nor is its own code taken by somebody else',
      );
    });

    test('loadRecords keeps the row’s record id', () {
      final controller = SheetController(sheetDef: _itemSheet());
      addTearDown(controller.dispose);
      controller.loadRecords([SheetDraft(sheetKey: 'item', entityId: 77)]);
      expect(controller.draft.entityId, 77);
    });

    test('a cloned draft carries its record id', () {
      final draft = SheetDraft(sheetKey: 'item', entityId: 42);
      expect(draft.clone().entityId, 42);
    });

    test('toDrafts stamps the record id onto the row', () async {
      final groups = GroupsProvider(
        repository: _FakeGroupRepository([
          _group(id: 10, name: 'Switch Action'),
          _group(id: 11, name: 'Dolly', parentGroupId: 10),
        ]),
      );
      await groups.refresh();
      final items = ItemsProvider(repository: _FakeItemRepository([]));

      final binding = ItemSheetBinding(
        items: items,
        groups: groups,
        itemSheet: _itemSheet(),
      );

      final rows = binding.toDrafts([
        _item(id: 321, name: 'Patti', groupId: 11),
      ]);
      expect(rows.single.entityId, 321);
    });
  });

  group('what a save may demand', () {
    test('the server-set stamps are never required', () {
      // Date and Time are filled by the server on save, so a sheet can never
      // satisfy them beforehand. Requiring them made every new part
      // permanently unsaveable — and the prototype hid it by seeding the
      // literal string "Set on save" into those cells.
      final controller = SheetController(
        sheetDef: _itemSheet(),
        options: const [
          ColumnOption(id: 10, columnId: 1, label: 'Primary Group'),
        ],
        initialDraft: SheetDraft(
          sheetKey: 'item',
          values: {
            1: const CellValue(
              columnId: 1,
              optionId: 10,
              optionLabel: 'Primary Group',
            ),
            3: const CellValue(
              columnId: 3,
              optionLabel: 'E2E Sheet Part',
              isNew: true,
            ),
          },
        ),
      );
      addTearDown(controller.dispose);

      final sheet = controller.sheetDef;
      final date = sheet.columnBoundTo(SheetBindsTo.createdDate)!;
      final time = sheet.columnBoundTo(SheetBindsTo.createdTime)!;

      expect(
        controller.draft.get(date.id),
        isNull,
        reason: 'nothing stamped yet',
      );
      expect(controller.validateAll(), isTrue);
      expect(controller.errors[date.id], isNull);
      expect(controller.errors[time.id], isNull);
    });

    test('a level with nothing to pick does not block the one below it', () {
      // Flat item groups — no Types at all — so "Pick Type first" on Part Name
      // would be a demand nobody could meet, and the part unsaveable.
      final controller = SheetController(
        sheetDef: _itemSheet(),
        options: const [
          ColumnOption(id: 10, columnId: 1, label: 'Primary Group'),
        ],
        initialDraft: SheetDraft(
          sheetKey: 'item',
          values: {
            1: const CellValue(
              columnId: 1,
              optionId: 10,
              optionLabel: 'Primary Group',
            ),
            3: const CellValue(
              columnId: 3,
              optionLabel: 'E2E Sheet Part',
              isNew: true,
            ),
          },
        ),
      );
      addTearDown(controller.dispose);

      final nameId = controller.sheetDef.columnBoundTo(SheetBindsTo.name)!.id;
      expect(controller.errors[nameId], isNull);
    });

    test('a level WITH something to pick still blocks the one below it', () {
      final controller = SheetController(
        sheetDef: _itemSheet(),
        options: const [
          ColumnOption(id: 10, columnId: 1, label: 'Switch Action'),
          ColumnOption(id: 11, columnId: 2, parentOptionId: 10, label: 'Dolly'),
        ],
        initialDraft: SheetDraft(
          sheetKey: 'item',
          values: {
            1: const CellValue(
              columnId: 1,
              optionId: 10,
              optionLabel: 'Switch Action',
            ),
            3: const CellValue(columnId: 3, optionLabel: 'Patti', isNew: true),
          },
        ),
      );
      addTearDown(controller.dispose);

      final nameId = controller.sheetDef.columnBoundTo(SheetBindsTo.name)!.id;
      expect(controller.errors[nameId]?.code, 'parent_first');
    });

    test('a part still needs its group and its name', () {
      final controller = SheetController(
        sheetDef: _itemSheet(),
        initialDraft: SheetDraft(sheetKey: 'item'),
      );
      addTearDown(controller.dispose);

      expect(controller.validateAll(), isFalse);
      final sheet = controller.sheetDef;
      expect(
        controller.errors[sheet.columnBoundTo(SheetBindsTo.group)!.id]?.code,
        'required',
      );
      expect(
        controller.errors[sheet.columnBoundTo(SheetBindsTo.name)!.id]?.code,
        'required',
      );
    });
  });

  group('the identity the sheet sends', () {
    test('a derived code is never sent — the server stamps it', () async {
      // The sheet derives a running number and a code into those cells as soon
      // as a group is picked. Sending that suppressed the server's stamp and
      // handed it a guess.
      final groups = GroupsProvider(
        repository: _FakeGroupRepository([
          _group(id: 10, name: 'Primary Group'),
        ]),
      );
      await groups.refresh();
      final repo = _FakeItemRepository([]);
      final items = ItemsProvider(repository: repo);
      await items.refresh();
      final binding = ItemSheetBinding(
        items: items,
        groups: groups,
        itemSheet: _itemSheet(),
      );

      final controller = SheetController(
        sheetDef: _itemSheet(),
        options: const [
          ColumnOption(id: 10, columnId: 1, label: 'Primary Group'),
        ],
        initialDraft: SheetDraft(
          sheetKey: 'item',
          values: {
            1: const CellValue(
              columnId: 1,
              optionId: 10,
              optionLabel: 'Primary Group',
            ),
            3: const CellValue(columnId: 3, optionLabel: 'Patti', isNew: true),
          },
        ),
      );
      addTearDown(controller.dispose);

      expect(
        controller.draft.get(5)?.textValue,
        isNotEmpty,
        reason: 'a code IS derived, as a preview',
      );

      await binding.saveRow(controller.draft);
      expect(
        repo.created.single.partCode,
        isNull,
        reason: 'neither key sent, so the server stamps both',
      );
      expect(repo.created.single.partNo, isNull);
    });

    test('a TYPED code is sent, and the server stamp is turned off', () async {
      final groups = GroupsProvider(
        repository: _FakeGroupRepository([
          _group(id: 10, name: 'Primary Group'),
        ]),
      );
      await groups.refresh();
      final repo = _FakeItemRepository([]);
      final items = ItemsProvider(repository: repo);
      await items.refresh();
      final binding = ItemSheetBinding(
        items: items,
        groups: groups,
        itemSheet: _itemSheet(),
      );

      final row = SheetDraft(
        sheetKey: 'item',
        values: {
          1: const CellValue(
            columnId: 1,
            optionId: 10,
            optionLabel: 'Primary Group',
          ),
          3: const CellValue(columnId: 3, optionLabel: 'Patti', isNew: true),
          4: const CellValue(columnId: 4, intValue: 48, mode: ValueMode.edit),
          5: const CellValue(
            columnId: 5,
            textValue: 'SADP48',
            mode: ValueMode.edit,
          ),
        },
      );

      await binding.saveRow(row);
      expect(repo.created.single.partCode, 'SADP48');
      expect(repo.created.single.partNo, 48);
    });

    test('two names under one group do not collide on a derived code', () {
      // "Patti" and "Plate" under Primary Group both derive PGP1, because the
      // preview scopes the number by a path that includes the part name while
      // the server counts over the group. Both rows were flagged for a value
      // nobody typed.
      final controller = SheetController(
        sheetDef: _itemSheet(),
        options: const [
          ColumnOption(id: 10, columnId: 1, label: 'Primary Group'),
        ],
        initialDrafts: [
          SheetDraft(
            sheetKey: 'item',
            values: {
              1: const CellValue(
                columnId: 1,
                optionId: 10,
                optionLabel: 'Primary Group',
              ),
              3: const CellValue(
                columnId: 3,
                optionLabel: 'Patti',
                isNew: true,
              ),
            },
          ),
          SheetDraft(
            sheetKey: 'item',
            values: {
              1: const CellValue(
                columnId: 1,
                optionId: 10,
                optionLabel: 'Primary Group',
              ),
              3: const CellValue(
                columnId: 3,
                optionLabel: 'Plate',
                isNew: true,
              ),
            },
          ),
        ],
      );
      addTearDown(controller.dispose);

      expect(
        controller.draftAt(0).get(5)?.textValue,
        controller.draftAt(1).get(5)?.textValue,
        reason: 'the previews really are identical',
      );
      expect(
        controller.validateAll(),
        isTrue,
        reason: 'but a preview is not a claim, so neither row is refused',
      );
    });
  });

  group('committing one row at a time', () {
    late _FakeItemRepository repo;
    late ItemMasterController controller;

    Future<ItemMasterController> sheetWith({
      List<ItemDefinition> stored = const [],
      List<GroupDefinition>? groups,
    }) async {
      final groupsProvider = GroupsProvider(
        repository: _FakeGroupRepository(
          groups == null
              ? [_group(id: 10, name: 'Primary Group')]
              : [...groups],
        ),
      );
      await groupsProvider.refresh();
      repo = _FakeItemRepository([...stored]);
      final items = ItemsProvider(repository: repo);
      await items.refresh();

      final binding = ItemSheetBinding(
        items: items,
        groups: groupsProvider,
        itemSheet: _itemSheet(),
      );
      controller = ItemMasterController(binding: binding);
      addTearDown(controller.dispose);
      await controller.loadReferenceData();
      return controller;
    }

    void fill(
      ItemMasterController c,
      int row, {
      required String name,
      String group = 'Primary Group',
    }) {
      final sheet = c.groupItemController.sheetDef;
      c.groupItemController.updateValue(
        sheet.columnBoundTo(SheetBindsTo.group)!.id,
        CellValue(
          columnId: sheet.columnBoundTo(SheetBindsTo.group)!.id,
          optionId: 10,
          optionLabel: group,
        ),
        row: row,
      );
      c.groupItemController.updateValue(
        sheet.columnBoundTo(SheetBindsTo.name)!.id,
        CellValue(
          columnId: sheet.columnBoundTo(SheetBindsTo.name)!.id,
          optionLabel: name,
          isNew: true,
        ),
        row: row,
      );
    }

    test(
      'a committed row carries its id, and a second commit updates',
      () async {
        final c = await sheetWith();
        fill(c, 0, name: 'Patti');

        expect(await c.commitRow(0), isTrue);
        expect(repo.created, hasLength(1));
        final id = c.groupItemController.draftAt(0).entityId;
        expect(id, isNotNull);

        // Editing a committed row and committing again must UPDATE, not file a
        // second part.
        fill(c, 0, name: 'Patti Mk2');
        expect(await c.commitRow(0), isTrue);
        expect(repo.created, hasLength(1), reason: 'still only one create');
        expect(repo.updated, hasLength(1));
        expect(repo.updated.single.id, id);
      },
    );

    // Owner, 2026-12-18 (Docs/architecture/20-part-and-die-codes.md): a
    // part's code is its letters and its own record number, kept for good.
    // The Part No is not in it, so typing one touches the number only.
    test('a Part No typed on a saved part leaves its code, and the number is '
        'saved', () async {
      final c = await sheetWith();
      fill(c, 0, name: 'Patti');
      final sheet = c.groupItemController;
      final noColumn = sheet.sheetDef.columnBoundTo(SheetBindsTo.partNo)!.id;
      final codeColumn = sheet.sheetDef
          .columnBoundTo(SheetBindsTo.partCode)!
          .id;
      // Saved as the fifth Patti, with its code PGP-5.
      sheet.updateTextValue(noColumn, '5', row: 0);
      sheet.updateTextValue(codeColumn, 'PGP-5', row: 0);
      expect(await c.commitRow(0), isTrue);
      expect(sheet.draftAt(0).get(codeColumn)!.mode, ValueMode.ok);

      // Typed a key at a time, as a person does: the code does not move.
      sheet.updateTextValue(noColumn, '', row: 0);
      expect(sheet.draftAt(0).get(codeColumn)!.textValue, 'PGP-5');
      sheet.updateTextValue(noColumn, '7', row: 0);
      sheet.updateTextValue(noColumn, '72', row: 0);
      expect(sheet.draftAt(0).get(codeColumn)!.textValue, 'PGP-5');
      expect(sheet.errorsForRow(0)[noColumn], isNull);

      expect(await c.commitRow(0), isTrue);
      final sent = repo.updated.single;
      expect(sent.partNo, 72);
      // The stored code goes back as it was: the server reads it as "not
      // told".
      expect(sent.partCode, 'PGP-5');
      expect(sent.partIdentitySpecified, isTrue);
    });

    // Owner, 2026-12-14: "why is there a part code glitch happening again".
    // Patti Sinkage was saved as No. 1 (…1), renumbered 7, then retyped 7B a
    // key at a time: …17B. Since 2026-12-18 the code never follows the
    // number, so there is nothing to glitch.
    test('a stored code stays as it is when the number is typed again',
        () async {
      final stored = _item(
        id: 325,
        name: 'Patti',
        groupId: 10,
        partNo: 7,
        partCode: 'PGP1',
      );
      final c = await sheetWith(stored: [stored]);
      final sheet = c.groupItemController;
      c.loadItems(<ItemDefinition>[stored]);
      final row = sheet.row;
      final noColumn = sheet.sheetDef.columnBoundTo(SheetBindsTo.partNo)!.id;
      final codeColumn = sheet.sheetDef
          .columnBoundTo(SheetBindsTo.partCode)!
          .id;
      for (final typed in ['', '7', '7B']) {
        sheet.updateTextValue(noColumn, typed, row: row);
      }
      expect(sheet.draftAt(row).get(codeColumn)!.textValue, 'PGP1');
    });

    test('a part saved with no code is given one by the server, not here',
        () async {
      final stored = _item(
        id: 349,
        name: 'Patti',
        groupId: 10,
        partNo: 9,
        partCode: '',
      );
      final c = await sheetWith(stored: [stored]);
      final sheet = c.groupItemController;
      c.loadItems(<ItemDefinition>[stored]);
      final row = sheet.row;
      final noColumn = sheet.sheetDef.columnBoundTo(SheetBindsTo.partNo)!.id;
      final codeColumn = sheet.sheetDef
          .columnBoundTo(SheetBindsTo.partCode)!
          .id;
      for (final typed in ['', '1', '10']) {
        sheet.updateTextValue(noColumn, typed, row: row);
      }
      expect(sheet.draftAt(row).get(codeColumn)!.textValue, '');
    });

    // Owner, 2026-12-11: "part no should hold letters like 7B".
    test('a Part No holds letters: 7B is saved as number 7 with the '
        'letters B', () async {
      final c = await sheetWith();
      fill(c, 0, name: 'Patti');
      final sheet = c.groupItemController;
      final noColumn = sheet.sheetDef.columnBoundTo(SheetBindsTo.partNo)!.id;
      final codeColumn = sheet.sheetDef
          .columnBoundTo(SheetBindsTo.partCode)!
          .id;

      // A new part: the code shows its letters and waits for its number.
      sheet.updateTextValue(noColumn, '7b', row: 0);
      expect(sheet.errorsForRow(0)[noColumn], isNull);
      expect(sheet.draftAt(0).get(noColumn)!.intValue, 7);
      expect(sheet.draftAt(0).get(codeColumn)!.textValue, 'PGP-…');
      expect(await c.commitRow(0), isTrue);
      expect(repo.created.single.partNo, 7);
      expect(repo.created.single.partNoSuffix, 'B');
      expect(
        repo.created.single.partCode,
        isNull,
        reason: 'the preview is the server\'s to fill',
      );

      // Saved as PGP-12; relettered to 7C a key at a time, the code stays.
      sheet.updateTextValue(codeColumn, 'PGP-12', row: 0);
      expect(await c.commitRow(0), isTrue);
      sheet.updateTextValue(noColumn, '7', row: 0);
      sheet.updateTextValue(noColumn, '7C', row: 0);
      expect(sheet.draftAt(0).get(codeColumn)!.textValue, 'PGP-12');
      expect(await c.commitRow(0), isTrue);
      final sent = repo.updated.last;
      expect(sent.partNo, 7);
      expect(sent.partNoSuffix, 'C');
      expect(sent.partCode, 'PGP-12');
      expect(sent.partIdentitySpecified, isTrue);

      // A plain number typed over it says the letters are gone.
      sheet.updateTextValue(noColumn, '8', row: 0);
      expect(await c.commitRow(0), isTrue);
      expect(repo.updated.last.partNo, 8);
      expect(repo.updated.last.partNoSuffix, '');
      expect(repo.updated.last.partCode, 'PGP-12');
    });

    test('a Part No that is not a number with letters is refused by name, '
        'not saved as no number', () async {
      final c = await sheetWith();
      fill(c, 0, name: 'Patti');
      expect(await c.commitRow(0), isTrue);
      final sheet = c.groupItemController;
      final noColumn = sheet.sheetDef.columnBoundTo(SheetBindsTo.partNo)!.id;
      for (final bad in ['B7', '7B2', '7ABCD', '0', '7-B']) {
        sheet.updateTextValue(noColumn, bad, row: 0);
        final error = sheet.errorsForRow(0)[noColumn];
        expect(error?.code, 'not_number', reason: bad);
        expect(error?.message, contains('7B'));
        expect(await c.commitRow(0), isFalse, reason: bad);
      }
      expect(repo.updated, isEmpty);
    });

    test(
      'a code of the shop’s own is left alone when the Part No changes',
      () async {
        final c = await sheetWith();
        fill(c, 0, name: 'Patti');
        expect(await c.commitRow(0), isTrue);
        final sheet = c.groupItemController;
        final noColumn = sheet.sheetDef.columnBoundTo(SheetBindsTo.partNo)!.id;
        final codeColumn = sheet.sheetDef
            .columnBoundTo(SheetBindsTo.partCode)!
            .id;
        sheet.updateTextValue(codeColumn, 'OLD-DRAWING-A', row: 0);
        sheet.updateTextValue(noColumn, '9', row: 0);
        expect(sheet.draftAt(0).get(codeColumn)!.textValue, 'OLD-DRAWING-A');
      },
    );

    // --- picking an existing name -------------------------------------------
    //
    // The sheet makes parts. A Part Name picked is a NAME, never the saved part
    // that carries it (owner, 2026-12-04: picking "Patti" loaded a saved Patti
    // when a differently numbered one was being entered). A saved part is
    // edited from the Item Master.

    int nameColumn(ItemMasterController c) =>
        c.groupItemController.sheetDef.columnBoundTo(SheetBindsTo.name)!.id;

    List<ColumnOption> nameOptions(ItemMasterController c) => c
        .groupItemController
        .options
        .where((o) => o.columnId == nameColumn(c))
        .toList();

    test(
      'picking an existing name names a new part; the saved one is not loaded',
      () async {
        final patti = _item(id: 500, name: 'Patti', groupId: 10);
        final c = await sheetWith(stored: [patti]);
        final sheet = c.groupItemController;
        fill(c, 0, name: 'typed first'); // the group the pick sits under

        sheet.setOption(nameColumn(c), nameOptions(c).single, row: 0);
        expect(sheet.draftAt(0).entityId, isNull, reason: 'a new part');
        expect(SheetEngine.cellLabel(sheet.draftAt(0), nameColumn(c)), 'Patti');
        expect(c.savedItemId, isNull);

        expect(await c.commitRow(0), isTrue, reason: c.statusBarMessage);
        expect(repo.created.single.name, 'Patti');
        expect(repo.updated, isEmpty, reason: 'the Patti on file is untouched');
      },
    );

    test(
      'a name already on another row is picked on this one; nothing moves',
      () async {
        final patti = _item(id: 500, name: 'Patti', groupId: 10);
        final c = await sheetWith(stored: [patti]);
        final sheet = c.groupItemController;
        c.loadItems(<ItemDefinition>[patti]);
        sheet.addRow();
        expect(sheet.row, 1);

        sheet.setOption(nameColumn(c), nameOptions(c).single, row: 1);
        expect(sheet.row, 1);
        expect(sheet.rowCount, 2);
        expect(sheet.draftAt(1).entityId, isNull);
      },
    );

    test(
      'two parts with one name are offered once, as Type lists a Type once',
      () async {
        final c = await sheetWith(
          stored: [
            _item(id: 500, name: 'Patti', groupId: 10, partCode: 'SADP48'),
            _item(id: 501, name: 'Patti', groupId: 10, partCode: 'SADP49'),
            _item(id: 502, name: 'patti ', groupId: 10, partCode: 'SADP50'),
          ],
        );
        final offered = nameOptions(c);
        expect(offered.map((o) => o.label), ['Patti']);
        expect(
          offered.single.detail,
          isEmpty,
          reason: 'no saved part under it',
        );
      },
    );

    test('a blank row is not a failure and is not written', () async {
      final c = await sheetWith();
      expect(await c.commitRow(0), isFalse);
      expect(c.rowError(0), isNull, reason: 'blank is not an error');
      expect(repo.created, isEmpty);
    });

    test('a refused row keeps what was typed and writes nothing', () async {
      final c = await sheetWith();
      fill(c, 0, name: 'Patti');
      repo.refuseWith = 'Name already used in this group.';

      expect(await c.commitRow(0), isFalse);
      expect(c.rowError(0), contains('already used'));
      expect(
        c.groupItemController.draftAt(0).get(3)?.optionLabel,
        'Patti',
        reason: 'clearing on failure throws away the typing',
      );
      expect(c.groupItemController.draftAt(0).entityId, isNull);
    });

    test('ONE bad row does not cost the good ones', () async {
      // The defect this model replaces: the batching save created rows 1-2 on
      // the server, hit row 3, and returned null discarding both — so the sheet
      // said nothing saved while two parts were already stored, and a retry
      // collided with them.
      final c = await sheetWith();
      fill(c, 0, name: 'Patti');
      c.groupItemController.addRow();
      fill(c, 1, name: 'Dabbi');
      c.groupItemController.addRow();
      fill(c, 2, name: 'Threading Patti');

      repo.refuseRowsNamed.add('Dabbi');
      final written = await c.commitAllRows();

      expect(written, 2);
      expect(repo.created.map((i) => i.name), ['Patti', 'Threading Patti']);
      expect(c.savedRows, {0, 2});
      expect(c.rowError(1), isNotNull);
      expect(c.rowError(0), isNull);
      expect(c.rowError(2), isNull);
      expect(c.statusBarMessage, contains('2 saved. Not saved yet:'));
      expect(c.statusBarMessage, contains('Part 2 (Dabbi) — '));
    });

    test('a refused save names EVERY field to fill, not a count', () async {
      // Owner, 2026-12-04: "the red toast only shows 0 saved, 1 attention —
      // still vague. Show what needs to be filled." A row used to report only
      // its first problem, and the summary only counted rows.
      final c = await sheetWith();
      final sheet = c.groupItemController.sheetDef;
      final nameId = sheet.columnBoundTo(SheetBindsTo.name)!.id;
      c.groupItemController.updateValue(
        nameId,
        CellValue(columnId: nameId, optionLabel: 'Bare', isNew: true),
        row: 0,
      );

      final written = await c.commitAllRows();
      expect(written, 0);

      final missing = ItemMasterController.problemsOn(c.groupItemController, 0);
      expect(missing, isNotEmpty);
      final message = c.statusBarMessage;
      expect(message, startsWith('Nothing saved. Fill these in first:'));
      expect(message, contains('Part 1 (Bare) — '));
      for (final problem in missing) {
        expect(message, contains(problem));
      }
      // Every problem names its field.
      expect(
        message,
        contains(
          '${sheet.columnBoundTo(SheetBindsTo.group)!.label} is required.',
        ),
      );
      expect(message, isNot(contains('need attention')));
    });

    test('committing again does not re-create the rows that landed', () async {
      final c = await sheetWith();
      fill(c, 0, name: 'Patti');
      c.groupItemController.addRow();
      fill(c, 1, name: 'Dabbi');

      repo.refuseRowsNamed.add('Dabbi');
      await c.commitAllRows();
      expect(repo.created, hasLength(1));

      // The user fixes the bad row and presses Save again.
      repo.refuseRowsNamed.clear();
      fill(c, 1, name: 'Dabbi Two');
      await c.commitAllRows();

      expect(
        repo.created.map((i) => i.name),
        ['Patti', 'Dabbi Two'],
        reason: 'the row that already landed is not filed a second time',
      );
      expect(
        repo.updated,
        isEmpty,
        reason:
            'row 0 was untouched since it saved, so it is not rewritten '
            'either — an update is a full replace and costs information',
      );
    });

    test('a committed row is never re-derived', () async {
      // Committing row 1 moves the counters. Row 1 is in the database, so its
      // code must not move with them; row 2 is not, so its must.
      final c = await sheetWith();
      fill(c, 0, name: 'Patti');
      c.groupItemController.addRow();
      fill(c, 1, name: 'Dabbi');

      final codeColumn = c.groupItemController.sheetDef.columnBoundTo(
        SheetBindsTo.partCode,
      )!;
      expect(await c.commitRow(0), isTrue);
      final savedCode = c.groupItemController
          .draftAt(0)
          .get(codeColumn.id)
          ?.textValue;

      c.groupItemController.applyReferenceData(
        const SheetReferenceData(counters: {'Primary Group': 500}),
      );

      expect(
        c.groupItemController.draftAt(0).get(codeColumn.id)?.textValue,
        savedCode,
        reason: 'a stored code is the server\'s answer, not a suggestion',
      );
    });
  });

  group('reference data arriving late', () {
    test('a reload reaches the pickers after the masters fill in', () async {
      // What the e2e caught: the screen opened before GroupsProvider had
      // finished its first fetch, loaded reference data once in a post-frame
      // callback, and the Group picker then offered NOTHING — on a workspace
      // with three groups in it. A single load has no way to recover.
      final groupRepo = _FakeGroupRepository([]);
      final groups = GroupsProvider(repository: groupRepo);
      await groups.refresh();

      final items = ItemsProvider(repository: _FakeItemRepository([]));
      final binding = ItemSheetBinding(
        items: items,
        groups: groups,
        itemSheet: _itemSheet(),
      );
      final controller = ItemMasterController(binding: binding);
      addTearDown(controller.dispose);

      final groupColumn = _itemSheet().columnBoundTo(SheetBindsTo.group)!;
      await controller.loadReferenceData();
      expect(
        controller.groupItemController.options.where(
          (o) => o.columnId == groupColumn.id,
        ),
        isEmpty,
        reason:
            'no groups had loaded yet (the gauge column still offers the '
            'SWG table, which comes from a constant)',
      );

      // The masters arrive.
      groupRepo.groups.add(_group(id: 10, name: 'Primary Group'));
      await groups.refresh();
      await controller.loadReferenceData();

      expect(
        controller.groupItemController.options.where(
          (o) => o.label == 'Primary Group',
        ),
        hasLength(1),
        reason: 'a second load should pick the groups up',
      );
    });

    test('a reload keeps options the user minted here', () async {
      final groups = GroupsProvider(
        repository: _FakeGroupRepository([
          _group(id: 10, name: 'Primary Group'),
        ]),
      );
      await groups.refresh();
      final items = ItemsProvider(repository: _FakeItemRepository([]));
      final binding = ItemSheetBinding(
        items: items,
        groups: groups,
        itemSheet: _itemSheet(),
      );
      final controller = ItemMasterController(binding: binding);
      addTearDown(controller.dispose);

      await controller.loadReferenceData();

      // A part name typed into the picker, not yet saved.
      final nameColumn = _itemSheet().columnBoundTo(SheetBindsTo.name)!;
      controller.groupItemController.addNewOption(
        nameColumn.id,
        'E2E Sheet Part',
      );
      expect(
        controller.groupItemController.draft.get(nameColumn.id)?.optionLabel,
        'E2E Sheet Part',
      );

      // Reference data arrives again — an item save notifies the provider, so
      // this happens on the save that is about to use the typed value.
      await controller.loadReferenceData();

      expect(
        controller.groupItemController.options.where(
          (o) => o.label == 'E2E Sheet Part',
        ),
        hasLength(1),
        reason: 'unsaved work is not the server’s list to replace',
      );
      expect(
        controller.groupItemController.errors[nameColumn.id]?.code,
        isNot('not_in_list'),
      );
    });
  });

  group('saving a loaded record', () {
    late _FakeItemRepository repo;
    late ItemsProvider items;
    late GroupsProvider groups;

    Future<ItemSheetBinding> bindingFor(List<ItemDefinition> stored) async {
      groups = GroupsProvider(
        repository: _FakeGroupRepository([
          _group(id: 10, name: 'Switch Action'),
          _group(id: 11, name: 'Dolly', parentGroupId: 10),
        ]),
      );
      await groups.refresh();
      repo = _FakeItemRepository(stored);
      items = ItemsProvider(repository: repo);
      await items.refresh();
      return ItemSheetBinding(
        items: items,
        groups: groups,
        itemSheet: _itemSheet(),
      );
    }

    SheetDraft row({int? entityId, String name = 'Patti'}) => SheetDraft(
      sheetKey: 'item',
      entityId: entityId,
      values: {
        1: const CellValue(columnId: 1, optionLabel: 'Switch Action'),
        2: const CellValue(columnId: 2, optionLabel: 'Dolly'),
        3: CellValue(columnId: 3, optionLabel: name),
        4: const CellValue(columnId: 4, intValue: 48),
        5: const CellValue(columnId: 5, textValue: 'SADP48'),
      },
    );

    test('a row with no record id creates', () async {
      final binding = await bindingFor([]);
      final saved = await binding.save([row()]);
      expect(saved, isNotNull);
      expect(repo.created, hasLength(1));
      expect(repo.updated, isEmpty);
    });

    test('a row with a record id updates, and files no second part', () async {
      final existing = _item(id: 500, name: 'Patti', groupId: 11);
      final binding = await bindingFor([existing]);

      final saved = await binding.save([row(entityId: 500, name: 'Patti Mk2')]);
      expect(saved, isNotNull);
      expect(
        repo.created,
        isEmpty,
        reason: 'editing a part must not file a second one',
      );
      expect(repo.updated, hasLength(1));
      expect(repo.updated.single.id, 500);
      expect(repo.updated.single.name, 'Patti Mk2');
    });

    test(
      'an update carries forward everything the sheet does not own',
      () async {
        // `UpdateItemInput` is a full replace: a field it does not carry takes
        // its default. An update built from the sheet alone wipes the part's
        // photo, CAD file, attachments and pipeline.
        final existing = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          photoUrl: 'https://cdn/patti.png',
          cadFileKey: 'cad/patti.step',
          defaultPipelineId: 'pipe-7',
          attachments: const [
            ItemAttachmentDefinition(
              label: 'Drawing',
              objectKey: 'att/patti.pdf',
              fileName: 'patti.pdf',
            ),
          ],
        );
        final binding = await bindingFor([existing]);

        await binding.save([row(entityId: 500)]);
        final update = repo.updated.single;

        expect(update.photoUrl, 'https://cdn/patti.png');
        expect(update.cadFileKey, 'cad/patti.step');
        expect(update.defaultPipelineId, 'pipe-7');
        expect(update.attachments, hasLength(1));
        expect(update.attachments.single.objectKey, 'att/patti.pdf');
      },
    );

    test('an update with both identity keys declares them', () async {
      // `partIdentitySpecified` exists on update and not on create. False with
      // both keys present would drop a typed code silently. Typed is the
      // operative word: a derived preview is not sent at all.
      final binding = await bindingFor([
        _item(id: 500, name: 'Patti', groupId: 11),
      ]);
      final typed = row(entityId: 500);
      typed.set(
        4,
        const CellValue(columnId: 4, intValue: 48, mode: ValueMode.edit),
      );
      typed.set(
        5,
        const CellValue(columnId: 5, textValue: 'SADP48', mode: ValueMode.edit),
      );
      await binding.save([typed]);
      expect(repo.updated.single.partIdentitySpecified, isTrue);
      expect(repo.updated.single.partCode, 'SADP48');
    });

    test('a code typed alone on a saved part is sent alone', () async {
      final binding = await bindingFor([
        _item(id: 500, name: 'Patti', groupId: 11),
      ]);
      final typed = row(entityId: 500)
        ..set(
          5,
          const CellValue(columnId: 5, textValue: 'PT-9', mode: ValueMode.edit),
        );
      await binding.save([typed]);
      final update = repo.updated.single;
      expect(
        update.partCode,
        'PT-9',
        reason: 'a code without a number was dropped',
      );
      expect(
        update.partNo,
        isNull,
        reason: 'the number is not sent, so it is kept',
      );
      expect(update.partIdentitySpecified, isFalse);
    });

    test(
      'clearing the number on a saved part clears it and keeps the code',
      () async {
        final binding = await bindingFor([
          _item(id: 500, name: 'Patti', groupId: 11, partCode: 'SADP48'),
        ]);
        final cleared = row(entityId: 500)
          ..set(4, const CellValue(columnId: 4, mode: ValueMode.edit));
        await binding.save([cleared]);
        final update = repo.updated.single;
        expect(update.partIdentitySpecified, isTrue);
        expect(update.partNo, isNull);
        expect(update.partCode, 'SADP48');
      },
    );

    test('an update with no typed identity leaves the stamp alone', () async {
      final binding = await bindingFor([
        _item(id: 500, name: 'Patti', groupId: 11),
      ]);
      final bare = SheetDraft(
        sheetKey: 'item',
        entityId: 500,
        values: {
          1: const CellValue(columnId: 1, optionLabel: 'Switch Action'),
          2: const CellValue(columnId: 2, optionLabel: 'Dolly'),
          3: const CellValue(columnId: 3, optionLabel: 'Patti'),
        },
      );
      await binding.save([bare]);
      expect(
        repo.updated.single.partIdentitySpecified,
        isFalse,
        reason: 'the server keeps the code it already stamped',
      );
    });

    test(
      'an empty recipe keeps the variation tree rather than clearing it',
      () async {
        final existing = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          variationTree: [
            ItemVariationNodeDefinition(
              id: 1,
              itemId: 500,
              parentNodeId: null,
              kind: ItemVariationNodeKind.property,
              name: 'Thickness',
              displayName: 'Thickness',
              inputType: 'Gauge',
              position: 0,
              children: const [],
              isArchived: false,
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026),
            ),
          ],
        );
        final binding = await bindingFor([existing]);
        await binding.save([row(entityId: 500)]);

        final tree = repo.updated.single.variationTree;
        expect(tree, hasLength(1));
        expect(tree.single.name, 'Thickness');
        expect(
          tree.single.inputType,
          'Gauge',
          reason:
              'ItemsProvider’s own converter drops inputType, so a Gauge '
              'property would come back as Text',
        );
      },
    );

    ItemVariationNodeDefinition property(
      int id,
      String name,
      List<String> values,
    ) => ItemVariationNodeDefinition(
      id: id,
      itemId: 500,
      parentNodeId: null,
      kind: ItemVariationNodeKind.property,
      name: name,
      displayName: name,
      inputType: name == 'Thickness' ? 'Gauge' : 'Material',
      position: 0,
      children: [
        for (final (i, value) in values.indexed)
          ItemVariationNodeDefinition(
            id: id * 10 + i,
            itemId: 500,
            parentNodeId: id,
            kind: ItemVariationNodeKind.value,
            name: value,
            displayName: value,
            position: i,
            children: const [],
            isArchived: false,
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
          ),
      ],
      isArchived: false,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );

    test('every property cleared on a saved part comes off it', () async {
      final existing = _item(
        id: 500,
        name: 'Patti',
        groupId: 11,
        variationTree: [
          property(1, 'Alloy', ['MS']),
          property(2, 'Thickness', ['23 Gauge']),
        ],
      );
      final binding = await bindingFor([existing]);
      // Both cells are in the row and empty: the user cleared them.
      final cleared = row(entityId: 500)
        ..set(6, const CellValue(columnId: 6))
        ..set(7, const CellValue(columnId: 7));
      await binding.save([cleared]);

      expect(
        repo.updated.single.variationTree,
        isEmpty,
        reason: 'clearing every property used to keep them all',
      );
    });

    test(
      'a property the row never loaded is kept; one cleared is not',
      () async {
        final existing = _item(
          id: 500,
          name: 'Patti',
          groupId: 11,
          variationTree: [
            property(1, 'Alloy', ['MS']),
            property(2, 'Thickness', ['23 Gauge']),
          ],
        );
        final binding = await bindingFor([existing]);
        final onlyAlloyCleared = row(entityId: 500)
          ..set(6, const CellValue(columnId: 6));
        await binding.save([onlyAlloyCleared]);

        final tree = repo.updated.single.variationTree;
        expect(tree.map((node) => node.name), ['Thickness']);
        expect(tree.single.children.single.name, '23 Gauge');
      },
    );

    test('picking one of a part\'s other values makes it the first', () async {
      final existing = _item(
        id: 500,
        name: 'Patti',
        groupId: 11,
        variationTree: [
          property(1, 'Alloy', ['MS', 'SS', 'Brass']),
        ],
      );
      final binding = await bindingFor([existing]);
      final picked = row(entityId: 500)
        ..set(6, const CellValue(columnId: 6, optionLabel: 'SS'));
      await binding.save([picked]);

      final alloy = repo.updated.single.variationTree.single;
      expect(
        alloy.children.map((child) => child.name),
        ['SS', 'MS', 'Brass'],
        reason: 'the pick was dropped and MS still read back',
      );
      expect(alloy.children.first.id, 11, reason: 'ids are kept');
    });

    test('a record that vanished is refused, not silently created', () async {
      final binding = await bindingFor([]);
      final saved = await binding.save([row(entityId: 500)]);
      expect(saved, isNull);
      expect(repo.created, isEmpty);
      expect(binding.lastError, contains('no longer in the catalogue'));
    });
  });
}
