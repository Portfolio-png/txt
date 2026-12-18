import 'dart:typed_data';

import 'package:core_erp/core/services/entity_photos.dart';
import 'package:core_erp/features/groups/data/repositories/group_repository.dart';
import 'package:core_erp/features/groups/domain/group_definition.dart';
import 'package:core_erp/features/groups/domain/group_overview.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'package:core_erp/features/groups/presentation/widgets/group_view_dialog.dart';
import 'package:core_erp/features/raw_materials/data/naming_format_memory.dart';
import 'package:core_erp/features/raw_materials/data/rivet_repository.dart';
import 'package:core_erp/features/raw_materials/domain/rivet.dart';
import 'package:core_erp/features/raw_materials/domain/spring.dart' show NameSeparator, NameToken;
import 'package:core_erp/features/raw_materials/presentation/item_kind_switcher.dart';
import 'package:core_erp/features/raw_materials/presentation/rivet_drawing.dart';
import 'package:core_erp/features/raw_materials/presentation/rivet_form_dialog.dart';
import 'package:core_erp/features/vendors/data/repositories/vendor_repository.dart';
import 'package:core_erp/features/vendors/domain/vendor_definition.dart';
import 'package:core_erp/features/vendors/presentation/providers/vendors_provider.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Raw Materials › Rivets: the Add rivet button, and the form built on the
/// owner's drawing — Bimetal, Head Outer Diameter 3.5, Head Inner Diameter 1.3, Shank Diameter
/// 2.0, Shank Length 2.0, Silver Layer 0.25, Flat →
///   Bimetal Rivet 3.5 X 1.3 / 2.0 X 2.0 Flat (0.25)

VendorDefinition _vendor(int id, String name, {bool raw = false}) => VendorDefinition(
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
  suppliesRawMaterial: raw,
);

class _FakeVendorRepository implements VendorRepository {
  @override
  Future<void> init() async {}

  @override
  Future<List<VendorDefinition>> getVendors() async => <VendorDefinition>[
    _vendor(1, 'Shree Rivets', raw: true),
    _vendor(2, 'Office Supplies'),
  ];

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRivetRepository implements RivetRepository {
  final List<RivetInput> created = <RivetInput>[];
  RivetApiException? refuse;
  List<RivetDefinition> rivets = <RivetDefinition>[];

  @override
  Future<List<RivetDefinition>> list() async => rivets;

  final List<(int, RivetInput)> updated = <(int, RivetInput)>[];

  @override
  Future<RivetDefinition?> get(int itemId) async {
    for (final rivet in rivets) {
      if (rivet.itemId == itemId) return rivet;
    }
    return null;
  }

  @override
  Future<RivetDefinition> create(RivetInput input) async {
    if (refuse != null) throw refuse!;
    created.add(input);
    return _saved(input, 41);
  }

  @override
  Future<RivetDefinition> update(int itemId, RivetInput input) async {
    updated.add((itemId, input));
    return _saved(input, itemId);
  }
}

RivetDefinition _saved(RivetInput input, int id) => RivetDefinition(
  itemId: id,
  name: rivetName(
    rivetType: input.rivetType,
    headType: input.headType,
    dimensions: input.dimensions,
    format: input.nameFormat,
  ),
  code: input.code,
  rivetType: input.rivetType,
  headType: input.headType,
  dimensions: <RivetDimension, RivetLength?>{
    for (final dim in RivetDimension.values)
      dim: (input.dimensions[dim] ?? '').isEmpty
          ? null
          : RivetLength(mm: input.dimensions[dim]!, nm: 0),
  },
  vendors: input.vendors,
  nameFormat: input.nameFormat,
);

class _FakeGroupRepository implements GroupRepository {
  _FakeGroupRepository(this.overview);

  final GroupOverview overview;

  @override
  Future<GroupOverview> getGroupOverview(int groupId) async => overview;

  @override
  Future<void> init() async {}

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

GroupDefinition _group(String name, {String? systemKey}) => GroupDefinition(
  id: 7,
  name: name,
  parentGroupId: 5,
  isArchived: false,
  usageCount: 0,
  systemKey: systemKey,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

class _PhotoRepo extends EntityPhotoRepository {
  _PhotoRepo() : super(baseUrl: 'http://x');

  final List<(String, String)> uploaded = [];

  @override
  Future<Map<String, EntityPhoto>> primaryPhotos(String owner, List<String> ids) async =>
      const {};

  @override
  Future<EntityPhoto> upload(String owner, String id, XFile file, {bool isPrimary = true}) async {
    uploaded.add((owner, id));
    return EntityPhoto(assetId: 1, url: 'http://x/$id', fetchedAt: DateTime.now());
  }
}

/// The chain field holding the cursor: its own key or the nearest above it.
String? _focusedKey() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return null;
  final own = context.widget.key;
  if (own is ValueKey<String>) return own.value;
  String? hit;
  context.visitAncestorElements((e) {
    final k = e.widget.key;
    if (k is ValueKey<String>) {
      hit = k.value;
      return false;
    }
    return true;
  });
  return hit;
}

Future<void> _enter(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pumpAndSettle();
}

Future<void> _pump(
  WidgetTester tester,
  _FakeRivetRepository rivets, {
  required Widget Function(BuildContext context) button,
  GroupOverview? overview,
  EntityPhotosProvider? photos,
}) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final vendors = VendorsProvider(repository: _FakeVendorRepository());
  await vendors.refresh();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<RivetRepository>.value(value: rivets),
        ChangeNotifierProvider<VendorsProvider>.value(value: vendors),
        if (photos != null) ChangeNotifierProvider<EntityPhotosProvider>.value(value: photos),
        if (overview != null)
          ChangeNotifierProvider<GroupsProvider>(
            create: (_) => GroupsProvider(repository: _FakeGroupRepository(overview)),
          ),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(body: Center(child: button(context))),
        ),
      ),
    ),
  );
}

Future<void> _type(WidgetTester tester, String key, String text) async {
  await tester.enterText(find.byKey(ValueKey<String>(key)), text);
  await tester.pump();
}

String _preview(WidgetTester tester) => tester
    .widget<SelectableText>(find.byKey(const ValueKey<String>('rivet-name-preview')))
    .data!;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    NamingFormatMemory.clearCache();
  });

  test('the name rule matches the drawing', () {
    expect(
      rivetName(
        rivetType: 'Bimetal',
        headType: RivetHeadType.flat,
        dimensions: const <RivetDimension, String>{
          RivetDimension.headOd: '3.5',
          RivetDimension.headDia: '1.3',
          RivetDimension.shankDia: '2.0',
          RivetDimension.shankLength: '2.0',
          RivetDimension.silverLayer: '0.25',
        },
      ),
      'Bimetal Rivet 3.5 X 1.3 / 2.0 X 2.0 Flat (0.25)',
    );
    expect(isValidMillimetres('2.0'), isTrue);
    expect(isValidMillimetres('0'), isFalse);
    expect(isValidMillimetres('2,0'), isFalse);
    expect(isValidPrice('0.035'), isTrue);
    expect(isValidPrice('12,50'), isFalse);
  });

  testWidgets('the form: drawing, name as you type, F/R, vendor with price', (
    tester,
  ) async {
    final rivets = _FakeRivetRepository();
    RivetDefinition? saved;
    await _pump(
      tester,
      rivets,
      button: (context) => ElevatedButton(
        onPressed: () async => saved = await RivetFormDialog.open(context),
        child: const Text('open'),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.byType(RivetDrawing), findsOneWidget);
    expect(find.text('Add rivet'), findsWidgets);
    // The three types are a choice, not something typed.
    for (final type in rivetTypes) {
      expect(find.byKey(ValueKey<String>('rivet-type-$type')), findsOneWidget);
    }
    await tester.tap(find.byKey(const ValueKey<String>('rivet-type-Bimetal')));
    await tester.pump();
    await _type(tester, 'rivet-headOd', '3.5');
    await _type(tester, 'rivet-headDia', '1.3');
    await _type(tester, 'rivet-shankDia', '2.0');
    await _type(tester, 'rivet-shankLength', '2.0');
    await _type(tester, 'rivet-silverLayer', '0.25');
    await _type(tester, 'rivet-code', 'BR-35');
    expect(_preview(tester), 'Bimetal Rivet 3.5 X 1.3 / 2.0 X 2.0 Flat (0.25)');

    // R is round: the drawing and the name follow.
    await tester.tap(find.text('R — Round'));
    await tester.pump();
    expect(_preview(tester), 'Bimetal Rivet 3.5 X 1.3 / 2.0 X 2.0 Round (0.25)');
    expect(tester.widget<RivetDrawing>(find.byType(RivetDrawing)).headType, RivetHeadType.round);
    await tester.tap(find.text('F — Flat'));
    await tester.pump();

    // A vendor, with the price they quote per 1000 — under the naming format.
    await tester.ensureVisible(find.byKey(const ValueKey<String>('rivet-add-vendor')));
    await tester.tap(find.byKey(const ValueKey<String>('rivet-add-vendor')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey<String>('rivet-vendor-0')));
    await tester.tap(find.byKey(const ValueKey<String>('rivet-vendor-0')));
    await tester.pumpAndSettle();
    expect(find.text('Raw material supplier'), findsOneWidget, reason: 'suppliers are marked');
    await tester.tap(find.text('Shree Rivets').last);
    await tester.pumpAndSettle();
    await _type(tester, 'rivet-price-0', '32.50');

    await tester.tap(find.byKey(const ValueKey<String>('rivet-save')));
    await tester.pumpAndSettle();

    expect(rivets.created, hasLength(1));
    final sent = rivets.created.single.toJson();
    expect(sent['rivetType'], 'Bimetal');
    expect(sent['headType'], 'F');
    expect(sent['headOd'], '3.5');
    expect(sent['silverLayer'], '0.25');
    expect(sent['code'], 'BR-35');
    expect(sent['vendors'], <Map<String, dynamic>>[
      <String, dynamic>{'vendorId': 1, 'price': '32.50', 'basis': 'thousand'},
    ]);
    expect(saved?.name, 'Bimetal Rivet 3.5 X 1.3 / 2.0 X 2.0 Flat (0.25)');
    expect(find.byType(RivetFormDialog), findsNothing, reason: 'closed on save');
  });

  testWidgets('Enter: starts in the first box, goes size to size, and a type picked '
      'with the mouse sends the cursor on (owner, 2026-12-18)', (tester) async {
    final rivets = _FakeRivetRepository();
    await _pump(
      tester,
      rivets,
      button: (context) => ElevatedButton(
        onPressed: () => RivetFormDialog.open(context),
        child: const Text('open'),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(_focusedKey(), 'rivet-code', reason: 'opened with the cursor in the first box');

    await tester.enterText(find.byKey(const ValueKey<String>('rivet-code')), 'R1');
    await _enter(tester);
    expect(_focusedKey(), 'rivet-code', reason: 'the first Enter keeps what was typed');
    await _enter(tester);
    expect(_focusedKey(), 'rivet-headOd-input');

    await tester.enterText(find.byKey(const ValueKey<String>('rivet-headOd-input')), '3.5');
    await _enter(tester);
    await _enter(tester);
    expect(_focusedKey(), 'rivet-headDia-input',
        reason: 'the unit beside a size is not a stop: Enter goes to the next size');

    await tester.tap(find.byKey(const ValueKey<String>('rivet-type-Copper')));
    await tester.pumpAndSettle();
    expect(_focusedKey(), 'rivet-headDia-input',
        reason: 'after a pick with the mouse, the first box still empty');
  });

  testWidgets('a new rivet\'s photo is held, then put on the rivet once it is saved', (
    tester,
  ) async {
    final rivets = _FakeRivetRepository();
    final photoRepo = _PhotoRepo();
    final photos = EntityPhotosProvider(repository: photoRepo, listen: false);
    addTearDown(photos.dispose);
    RivetFormDialog.debugPickPhoto = () async => XFile.fromData(
      Uint8List.fromList(_png),
      name: 'rivet.png',
      path: 'rivet.png',
      mimeType: 'image/png',
    );
    addTearDown(() => RivetFormDialog.debugPickPhoto = null);
    await _pump(
      tester,
      rivets,
      photos: photos,
      // Hosted, as in the item editor: the form stays open on the saved rivet.
      button: (context) => SizedBox(
        width: 1500,
        height: 1000,
        child: RivetFormDialog(onSaved: (_) {}, onCancel: () {}),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(RivetDrawing), findsOneWidget, reason: 'the photo is beside the name');
    await tester.tap(find.byKey(const ValueKey<String>('rivet-photo-pick')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('rivet-photo-drop')), findsOneWidget);
    expect(photoRepo.uploaded, isEmpty, reason: 'nothing to put it on yet');

    await tester.tap(find.byKey(const ValueKey<String>('rivet-type-Copper')));
    await tester.pumpAndSettle();
    await _type(tester, 'rivet-headOd', '3.5');
    await _type(tester, 'rivet-headDia', '1.3');
    await _type(tester, 'rivet-shankDia', '2.0');
    await _type(tester, 'rivet-shankLength', '2.0');
    await tester.tap(find.byKey(const ValueKey<String>('rivet-save')));
    await tester.pumpAndSettle();

    expect(rivets.created, hasLength(1));
    expect(photoRepo.uploaded, [('item', '41')], reason: 'the photo is now the new rivet\'s');
    expect(find.byKey(const ValueKey<String>('rivet-photo')), findsOneWidget,
        reason: 'saved: the rivet\'s own photo slot');
    expect(find.byKey(const ValueKey<String>('rivet-photo-pick')), findsNothing);
  });

  testWidgets('a missing dimension is named, and nothing is sent', (tester) async {
    final rivets = _FakeRivetRepository();
    await _pump(
      tester,
      rivets,
      button: (context) => ElevatedButton(
        onPressed: () => RivetFormDialog.open(context),
        child: const Text('open'),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    // No type picked: says so.
    await tester.tap(find.byKey(const ValueKey<String>('rivet-save')));
    await tester.pumpAndSettle();
    expect(find.text('Pick the rivet type'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('rivet-type-Bimetal')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('rivet-save')));
    await tester.pumpAndSettle();
    expect(find.text('Head Outer Diameter is needed'), findsOneWidget);
    expect(
      find.text('Silver Layer is needed'),
      findsOneWidget,
      reason: 'a bimetal rivet is the one with the silver layer',
    );
    expect(rivets.created, isEmpty);
  });

  testWidgets('the same rivet twice: says so, and opens the one that exists', (
    tester,
  ) async {
    final rivets = _FakeRivetRepository();
    final existing = RivetDefinition(
      itemId: 9,
      name: 'Copper Rivet 3.5 X 1.3 / 2.0 X 2.0 Flat',
      code: 'OLD-1',
      rivetType: 'Copper',
      headType: RivetHeadType.flat,
      dimensions: const <RivetDimension, RivetLength?>{
        RivetDimension.headOd: RivetLength(mm: '3.5', nm: 3500000),
        RivetDimension.headDia: RivetLength(mm: '1.3', nm: 1300000),
        RivetDimension.shankDia: RivetLength(mm: '2.0', nm: 2000000),
        RivetDimension.shankLength: RivetLength(mm: '2.0', nm: 2000000),
      },
      vendors: const <RivetVendorPrice>[],
    );
    rivets.refuse = RivetApiException(
      'This rivet already exists: Copper Rivet 3.5 X 1.3 / 2.0 X 2.0 Flat.',
      code: 'rivet_exists',
      existing: existing,
    );
    await _pump(
      tester,
      rivets,
      button: (context) => ElevatedButton(
        onPressed: () => RivetFormDialog.open(context),
        child: const Text('open'),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('rivet-type-Copper')));
    await tester.pump();
    await _type(tester, 'rivet-headOd', '3.5');
    await _type(tester, 'rivet-headDia', '1.3');
    await _type(tester, 'rivet-shankDia', '2');
    await _type(tester, 'rivet-shankLength', '2.0');
    await tester.tap(find.byKey(const ValueKey<String>('rivet-save')));
    await tester.pumpAndSettle();

    expect(find.textContaining('already exists'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('rivet-open-existing')));
    await tester.pumpAndSettle();
    expect(find.text('Edit rivet'), findsOneWidget);
    expect(find.text('OLD-1'), findsOneWidget, reason: 'its code is filled in');
  });

  testWidgets('Copper and Aluminium have no silver layer', (tester) async {
    await _pump(
      tester,
      _FakeRivetRepository(),
      button: (context) => ElevatedButton(
        onPressed: () => RivetFormDialog.open(context),
        child: const Text('open'),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('rivet-type-Bimetal')));
    await tester.pump();
    await _type(tester, 'rivet-silverLayer', '0.25');

    await tester.tap(find.byKey(const ValueKey<String>('rivet-type-Copper')));
    await tester.pump();
    final silver = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('rivet-silverLayer')),
        matching: find.byType(TextField),
      ),
    );
    expect(silver.enabled, isFalse, reason: 'drawn disabled, not hidden');
    expect(silver.controller!.text, isEmpty, reason: 'cleared');
    expect(find.text('Only a bimetal rivet has one'), findsOneWidget);
    expect(tester.widget<RivetDrawing>(find.byType(RivetDrawing)).rivetType, 'Copper');
    expect(_preview(tester), endsWith('Flat'), reason: 'no (…) in the name');

    await tester.tap(find.byKey(const ValueKey<String>('rivet-type-Aluminium')));
    await tester.pump();
    expect(_preview(tester), startsWith('Aluminium Rivet'));
  });

  group('the item editor rail: Item, Rivet, Spring', () {
    RivetDefinition bimetal(int id) => _saved(
      const RivetInput(
        rivetType: 'Bimetal',
        headType: RivetHeadType.flat,
        dimensions: <RivetDimension, String>{
          RivetDimension.headOd: '3.5',
          RivetDimension.headDia: '1.3',
          RivetDimension.shankDia: '2.1',
          RivetDimension.shankLength: '2.0',
          RivetDimension.silverLayer: '2.0',
        },
        code: 'BR-1',
        vendors: <RivetVendorPrice>[],
      ),
      id,
    );

    Future<List<RivetDefinition>> host(
      WidgetTester tester,
      _FakeRivetRepository rivets, {
      int? itemId,
      bool isRivet = false,
    }) async {
      final saved = <RivetDefinition>[];
      await _pump(
        tester,
        rivets,
        button: (context) => SizedBox(
          width: 1500,
          height: 1000,
          child: ItemKindSwitcher(
            itemEditor: const Text('THE ITEM EDITOR'),
            itemId: itemId,
            isRivet: isRivet,
            onClose: () {},
            onRivetSaved: saved.add,
          ),
        ),
      );
      await tester.pumpAndSettle();
      return saved;
    }

    bool tappable(WidgetTester tester, ItemKind kind) =>
        tester.widget<InkWell>(find.byKey(ValueKey<String>('item-kind-${kind.name}'))).onTap != null;

    testWidgets('a rivet opens on its drawing form, filled in', (tester) async {
      final rivets = _FakeRivetRepository()..rivets = <RivetDefinition>[bimetal(697)];
      await host(tester, rivets, itemId: 697, isRivet: true);

      expect(find.byType(RivetFormDialog), findsOneWidget);
      expect(find.text('Edit rivet'), findsOneWidget);
      expect(find.text('BR-1'), findsOneWidget, reason: 'its code, loaded');
      expect(find.text('THE ITEM EDITOR'), findsNothing);
      expect(tappable(tester, ItemKind.item), isTrue);
      expect(tappable(tester, ItemKind.spring), isFalse, reason: 'a rivet is not a spring');
      expect(find.byTooltip('Only an item in Raw Materials › Springs is a spring.'), findsOneWidget);
    });

    testWidgets('switching to Item and back keeps what was typed', (tester) async {
      final rivets = _FakeRivetRepository()..rivets = <RivetDefinition>[bimetal(697)];
      await host(tester, rivets, itemId: 697, isRivet: true);
      await _type(tester, 'rivet-code', 'BR-77');

      await tester.tap(find.byKey(const ValueKey<String>('item-kind-item')));
      await tester.pumpAndSettle();
      expect(find.text('THE ITEM EDITOR'), findsOneWidget);
      expect(find.byType(RivetDrawing), findsNothing);

      await tester.tap(find.byKey(const ValueKey<String>('item-kind-rivet')));
      await tester.pumpAndSettle();
      expect(find.text('BR-77'), findsOneWidget);
    });

    testWidgets('any other item opens on Item; Rivet is drawn disabled, with why', (tester) async {
      await host(tester, _FakeRivetRepository(), itemId: 60);
      expect(find.text('THE ITEM EDITOR'), findsOneWidget);
      expect(tappable(tester, ItemKind.rivet), isFalse);
      expect(find.byTooltip('Only an item in Raw Materials › Rivets is a rivet.'), findsOneWidget);
    });

    testWidgets('a new item can be made a rivet', (tester) async {
      await host(tester, _FakeRivetRepository());
      expect(tappable(tester, ItemKind.rivet), isTrue);
      await tester.tap(find.byKey(const ValueKey<String>('item-kind-rivet')));
      await tester.pumpAndSettle();
      expect(find.text('Add rivet'), findsWidgets);
    });

    testWidgets('an item filed under Rivets with no spec gets one, on itself', (tester) async {
      final rivets = _FakeRivetRepository();
      final saved = await host(tester, rivets, itemId: 88, isRivet: true);
      expect(find.text('Edit rivet'), findsOneWidget, reason: 'not "Add": this item exists');
      await tester.tap(find.byKey(const ValueKey<String>('rivet-type-Copper')));
      await tester.pump();
      await _type(tester, 'rivet-headOd', '3.5');
      await _type(tester, 'rivet-headDia', '1.3');
      await _type(tester, 'rivet-shankDia', '2.0');
      await _type(tester, 'rivet-shankLength', '2.0');
      await tester.tap(find.byKey(const ValueKey<String>('rivet-save')));
      await tester.pumpAndSettle();
      expect(rivets.created, isEmpty, reason: 'no second rivet');
      expect(rivets.updated.single.$1, 88);
      expect(saved.single.itemId, 88);
    });
  });

  group('the group window', () {
    GroupOverview overviewOf(GroupDefinition group) => GroupOverview(
      group: group,
      itemSource: GroupItemSource.owned,
      items: const <GroupOverviewItem>[],
      children: const <GroupChild>[],
      properties: const <GroupProperty>[],
      lineage: const <GroupChild>[],
      summary: const GroupSummary(
        itemCount: 0,
        orderedItemCount: 0,
        orderLineCount: 0,
        variantCount: 0,
        withPipelineCount: 0,
        units: <String>[],
      ),
    );

    testWidgets('Rivets has Add rivet and lists its rivets', (tester) async {
      final rivets = _FakeRivetRepository()
        ..rivets = <RivetDefinition>[
          _saved(
            const RivetInput(
              rivetType: 'Bimetal',
              headType: RivetHeadType.flat,
              dimensions: <RivetDimension, String>{
                RivetDimension.headOd: '3.5',
                RivetDimension.headDia: '1.3',
                RivetDimension.shankDia: '2.0',
                RivetDimension.shankLength: '2.0',
                RivetDimension.silverLayer: '0.25',
              },
              code: 'BR-35',
              vendors: <RivetVendorPrice>[],
            ),
            41,
          ),
        ];
      final group = _group('Rivets', systemKey: rivetsGroupSystemKey);
      await _pump(
        tester,
        rivets,
        overview: overviewOf(group),
        button: (context) => ElevatedButton(
          onPressed: () => showGroupViewDialog(context, group: group),
          child: const Text('open'),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey<String>('group-add-rivet')), findsOneWidget);
      expect(find.text('Bimetal Rivet 3.5 X 1.3 / 2.0 X 2.0 Flat (0.25)'), findsOneWidget);
      expect(find.text('Code BR-35'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey<String>('group-add-rivet')));
      await tester.pumpAndSettle();
      expect(find.byType(RivetFormDialog), findsOneWidget);
    });

    testWidgets('any other group has no rivet button', (tester) async {
      final group = _group('Rivet stock');
      await _pump(
        tester,
        _FakeRivetRepository(),
        overview: overviewOf(group),
        button: (context) => ElevatedButton(
          onPressed: () => showGroupViewDialog(context, group: group),
          child: const Text('open'),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('group-add-rivet')),
        findsNothing,
        reason: 'keyed on the system key, not on a name that says rivet',
      );
    });
  });

  testWidgets('a flat head has a Head Length; the name is arranged under the drawing', (
    tester,
  ) async {
    final rivets = _FakeRivetRepository();
    await _pump(
      tester,
      rivets,
      button: (context) => ElevatedButton(
        onPressed: () => RivetFormDialog.open(context),
        child: const Text('open'),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // The head's sizes say what they are.
    expect(find.text('Head Outer Diameter'), findsWidgets);
    expect(find.text('Head Inner Diameter'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey<String>('rivet-type-Copper')));
    await tester.pump();
    await _type(tester, 'rivet-headOd', '4.0');
    await _type(tester, 'rivet-headDia', '2.0');
    await _type(tester, 'rivet-shankDia', '2.0');
    await _type(tester, 'rivet-shankLength', '3.0');
    await _type(tester, 'rivet-headLength', '0.8');
    expect(
      _preview(tester),
      'Copper Rivet 4.0 X 2.0 / 2.0 X 3.0 Flat',
      reason: 'Head Length is not in the name until it is put there',
    );

    // The naming format sits under the drawing; Head Length goes in after the
    // head's diameters, joined by X.
    expect(find.byKey(const ValueKey<String>('rivet-naming-format')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey<String>('name-add-headLength')));
    await tester.tap(find.byKey(const ValueKey<String>('name-add-headLength')));
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await tester.ensureVisible(find.byKey(const ValueKey<String>('name-left-headLength')));
      await tester.tap(find.byKey(const ValueKey<String>('name-left-headLength')));
      await tester.pump();
    }
    expect(_preview(tester), 'Copper Rivet 4.0 X 2.0 0.8 / 2.0 X 3.0 Flat');

    // A round head has none: the field is drawn disabled and its value left out.
    await tester.ensureVisible(find.text('R — Round'));
    await tester.tap(find.text('R — Round'));
    await tester.pump();
    final field = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('rivet-headLength')),
        matching: find.byType(TextField),
      ),
    );
    expect(field.enabled, isFalse);
    expect(_preview(tester), 'Copper Rivet 4.0 X 2.0 / 2.0 X 3.0 Round');
    await tester.ensureVisible(find.text('F — Flat'));
    await tester.tap(find.text('F — Flat'));
    await tester.pump();

    await tester.ensureVisible(find.byKey(const ValueKey<String>('rivet-save')));
    await tester.tap(find.byKey(const ValueKey<String>('rivet-save')));
    await tester.pumpAndSettle();
    final sent = rivets.created.single.toJson();
    expect(sent['headLength'], '0.8');
    final blocks = (sent['nameFormat'] as List).map((t) => (t as Map)['block']).toList();
    expect(blocks.indexOf('headLength'), blocks.indexOf('headDia') + 1);
  });

  test('the default format is the name every rivet already has', () {
    expect(defaultRivetNameFormat.map((t) => t.block), rivetNameBlocks.where((b) => b != 'headLength'));
    expect(
      rivetName(
        rivetType: 'Copper',
        headType: RivetHeadType.flat,
        dimensions: const {
          RivetDimension.headOd: '4',
          RivetDimension.headDia: '2',
          RivetDimension.shankDia: '2',
          RivetDimension.shankLength: '3',
          RivetDimension.headLength: '0.8',
        },
        format: const <NameToken>[
          NameToken('rivetType'),
          NameToken('rivet'),
          NameToken('headLength', NameSeparator.minus),
        ],
      ),
      'Copper Rivet - 0.8',
    );
  });

  testWidgets('dimensions can be entered in thou instead of mm', (tester) async {
    final rivets = _FakeRivetRepository();
    await _pump(
      tester,
      rivets,
      button: (context) => ElevatedButton(
        onPressed: () => RivetFormDialog.open(context),
        child: const Text('open'),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey<String>('rivet-type-Bimetal')));
    await tester.pump();
    await _type(tester, 'rivet-headOd', '3.5');
    await _type(tester, 'rivet-headDia', '1.3');
    await _type(tester, 'rivet-shankDia', '2.0');
    await _type(tester, 'rivet-shankLength', '2.0');

    await tester.ensureVisible(find.byKey(const ValueKey<String>('rivet-silverLayer-unit')));
    await tester.tap(find.byKey(const ValueKey<String>('rivet-silverLayer-unit')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'thou');
    await tester.pumpAndSettle();
    await tester.tap(find.text('thou').last);
    await tester.pumpAndSettle();

    await _type(tester, 'rivet-silverLayer', '50');
    expect(_preview(tester), 'Bimetal Rivet 3.5 X 1.3 / 2.0 X 2.0 Flat (50 thou)');

    await tester.ensureVisible(find.byKey(const ValueKey<String>('rivet-save')));
    await tester.tap(find.byKey(const ValueKey<String>('rivet-save')));
    await tester.pumpAndSettle();

    expect(rivets.created, hasLength(1));
    final sent = rivets.created.single.toJson();
    expect(sent['silverLayer'], <String, dynamic>{'text': '50', 'unit': 'thou'});
    expect(sent['headOd'], '3.5');
  });

  testWidgets('naming format order is retained for new forms and offered when editing', (tester) async {
    NamingFormatMemory.clearCache();
    addTearDown(NamingFormatMemory.clearCache);

    final rivets = _FakeRivetRepository();
    await _pump(
      tester,
      rivets,
      button: (context) => ElevatedButton(
        onPressed: () => RivetFormDialog.open(context),
        child: const Text('open'),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey<String>('rivet-type-Copper')));
    await tester.pump();
    await _type(tester, 'rivet-headOd', '4.0');
    await _type(tester, 'rivet-headDia', '2.0');
    await _type(tester, 'rivet-shankDia', '2.0');
    await _type(tester, 'rivet-shankLength', '3.0');
    await _type(tester, 'rivet-headLength', '0.8');

    await tester.ensureVisible(find.byKey(const ValueKey<String>('name-add-headLength')));
    await tester.tap(find.byKey(const ValueKey<String>('name-add-headLength')));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey<String>('rivet-save')));
    await tester.tap(find.byKey(const ValueKey<String>('rivet-save')));
    await tester.pumpAndSettle();

    // Next new rivet form retains Head Length in the naming format.
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('rivet-type-Copper')));
    await tester.pump();
    await _type(tester, 'rivet-headOd', '4.0');
    await _type(tester, 'rivet-headDia', '2.0');
    await _type(tester, 'rivet-shankDia', '2.0');
    await _type(tester, 'rivet-shankLength', '3.0');
    await _type(tester, 'rivet-headLength', '0.9');
    expect(_preview(tester), 'Copper Rivet 4.0 X 2.0 / 2.0 X 3.0 Flat 0.9');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    // Editing an older rivet with the default format asks if we want the last order.
    final older = RivetDefinition(
      itemId: 99,
      name: 'Copper Rivet 4.0 X 2.0 / 2.0 X 3.0 Flat',
      rivetType: 'Copper',
      headType: RivetHeadType.flat,
      dimensions: const <RivetDimension, RivetLength>{
        RivetDimension.headOd: RivetLength(mm: '4.0', nm: 4000000),
        RivetDimension.headDia: RivetLength(mm: '2.0', nm: 2000000),
        RivetDimension.shankDia: RivetLength(mm: '2.0', nm: 2000000),
        RivetDimension.shankLength: RivetLength(mm: '3.0', nm: 3000000),
        RivetDimension.headLength: RivetLength(mm: '0.8', nm: 800000),
      },
      code: '',
      vendors: const <RivetVendorPrice>[],
      nameFormat: defaultRivetNameFormat,
    );
    await _pump(
      tester,
      rivets,
      button: (context) => ElevatedButton(
        onPressed: () => RivetFormDialog.open(context, rivet: older),
        child: const Text('edit'),
      ),
    );
    await tester.tap(find.text('edit'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('name-last-order-banner')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey<String>('name-use-last-order')));
    await tester.tap(find.byKey(const ValueKey<String>('name-use-last-order')));
    await tester.pump();
    expect(_preview(tester), 'Copper Rivet 4.0 X 2.0 / 2.0 X 3.0 Flat 0.8');
    expect(find.byKey(const ValueKey<String>('name-last-order-banner')), findsNothing);
  });
}

const List<int> _png = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
];
