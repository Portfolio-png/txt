import 'dart:typed_data';

import 'package:core_erp/core/services/entity_photos.dart';
import 'package:core_erp/features/groups/data/repositories/group_repository.dart';
import 'package:core_erp/features/groups/domain/group_definition.dart';
import 'package:core_erp/features/groups/domain/group_overview.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'package:core_erp/features/groups/presentation/widgets/group_view_dialog.dart';
import 'package:core_erp/features/raw_materials/data/naming_format_memory.dart';
import 'package:core_erp/features/raw_materials/data/rivet_repository.dart';
import 'package:core_erp/features/raw_materials/data/spring_repository.dart';
import 'package:core_erp/features/raw_materials/domain/rivet.dart';
import 'package:core_erp/features/raw_materials/domain/spring.dart';
import 'package:core_erp/features/raw_materials/presentation/item_kind_switcher.dart';
import 'package:core_erp/features/raw_materials/presentation/spring_drawing.dart';
import 'package:core_erp/features/raw_materials/presentation/spring_form_dialog.dart';
import 'package:core_erp/features/vendors/data/repositories/vendor_repository.dart';
import 'package:core_erp/features/vendors/domain/vendor_definition.dart';
import 'package:core_erp/features/vendors/presentation/providers/vendors_provider.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Raw Materials › Springs, from the owner's drawing (2026-11-25): Coil Length
/// 114, Coil Number 6, Coil Hook Double Hook → "Double Hook Spring 114 X 6".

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
    _vendor(1, 'Coil Works', raw: true),
  ];

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

SpringDefinition _saved(SpringInput input, int id, {String? type}) => SpringDefinition(
  itemId: id,
  name: springName(
    kind: input.kind,
    springType: type ?? input.springType,
    sizes: input.sizes,
    wireGauge: input.wireGauge,
    wireGrade: input.wireGrade,
    format: input.nameFormat,
    code: input.code,
  ),
  code: input.code,
  kind: input.kind,
  springType: type ?? input.springType,
  sizes: Map.of(input.sizes),
  wireGauge: input.wireGauge,
  wireGrade: input.wireGrade,
  nameFormat: input.nameFormat,
  vendors: input.vendors,
);

SpringInput _drawingInput({String code = '', String gauge = ''}) => SpringInput(
  kind: SpringKind.doubleHook,
  springType: '',
  sizes: const <SpringSize, String>{SpringSize.coilLength: '114', SpringSize.coilNumber: '6'},
  wireGauge: gauge,
  wireGrade: '',
  code: code,
  nameFormat: defaultSpringNameFormat(SpringKind.doubleHook),
  vendors: const <RivetVendorPrice>[],
);

class _FakeSpringRepository implements SpringRepository {
  final List<SpringInput> created = <SpringInput>[];
  final List<(int, SpringInput)> updated = <(int, SpringInput)>[];
  SpringApiException? refuse;
  List<SpringDefinition> springs = <SpringDefinition>[];

  @override
  Future<List<SpringDefinition>> list() async => springs;

  @override
  Future<SpringDefinition?> get(int itemId) async {
    for (final s in springs) {
      if (s.itemId == itemId) return s;
    }
    return null;
  }

  @override
  Future<SpringDefinition> create(SpringInput input) async {
    if (refuse != null) throw refuse!;
    created.add(input);
    return _saved(input, 71);
  }

  @override
  Future<SpringDefinition> update(int itemId, SpringInput input) async {
    updated.add((itemId, input));
    return _saved(input, itemId);
  }
}

class _NoRivets implements RivetRepository {
  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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
  id: 8,
  name: name,
  parentGroupId: 5,
  isArchived: false,
  usageCount: 0,
  systemKey: systemKey,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

/// Records each photo put on a record.
class _PhotoRepo extends EntityPhotoRepository {
  _PhotoRepo() : super(baseUrl: 'http://x');

  final List<(String, String, String)> uploaded = [];

  @override
  Future<Map<String, EntityPhoto>> primaryPhotos(String owner, List<String> ids) async =>
      const {};

  @override
  Future<EntityPhoto> upload(String owner, String id, XFile file, {bool isPrimary = true}) async {
    uploaded.add((owner, id, file.name));
    return EntityPhoto(assetId: 1, url: 'http://x/$id', fetchedAt: DateTime.now());
  }
}

Future<void> _pump(
  WidgetTester tester,
  _FakeSpringRepository springs, {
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
        Provider<SpringRepository>.value(value: springs),
        Provider<RivetRepository>.value(value: _NoRivets()),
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
    .widget<SelectableText>(find.byKey(const ValueKey<String>('spring-name-preview')))
    .data!;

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

Future<void> _openForm(WidgetTester tester, _FakeSpringRepository springs) async {
  await _pump(
    tester,
    springs,
    button: (context) => ElevatedButton(
      onPressed: () => SpringFormDialog.open(context),
      child: const Text('open'),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    NamingFormatMemory.clearCache();
  });

  test('the name rule matches the drawing, and follows a naming format', () {
    final sizes = <SpringSize, String>{SpringSize.coilLength: '114', SpringSize.coilNumber: '6'};
    expect(
      springName(
        kind: SpringKind.doubleHook,
        springType: '',
        sizes: sizes,
        wireGauge: '22 SWG',
        wireGrade: '',
        format: defaultSpringNameFormat(SpringKind.doubleHook),
      ),
      'Double Hook Spring 114 X 6',
    );
    expect(
      springName(
        kind: SpringKind.doubleHook,
        springType: '',
        sizes: sizes,
        wireGauge: '22 SWG',
        wireGrade: '',
        format: const <NameToken>[
          NameToken('coilLength'),
          NameToken('coilNumber', NameSeparator.times),
          NameToken('wireGauge', NameSeparator.minus),
          NameToken('kind', NameSeparator.plus),
          NameToken('springType'),
        ],
      ),
      '114 X 6 - 22 SWG + Double Hook',
      reason: 'an empty block (no type) is left out with its separator',
    );
    expect(isValidCoilNumber('6.5'), isTrue);
    expect(isValidCoilNumber('0'), isFalse);
    expect(coilIdUnderOd('8.0', '9'), isFalse);
  });

  testWidgets('the type chips are the types the springs already have', (tester) async {
    final springs = _FakeSpringRepository()
      ..springs = <SpringDefinition>[
        _saved(_drawingInput(code: 'A1'), 81, type: '15 a steel'),
        _saved(_drawingInput(code: 'A2'), 82, type: '1.5 Cell'),
        _saved(_drawingInput(code: 'A3'), 83, type: '15 A Steel'),
        _saved(_drawingInput(code: 'A4'), 84),
      ];
    await _openForm(tester, springs);
    final chips = tester
        .widgetList<ChoiceChip>(find.byType(ChoiceChip))
        .map((c) => (c.key! as ValueKey<String>).value)
        .where((k) => k.startsWith('spring-type-'))
        .toList();
    expect(chips, ['spring-type-1.5 Cell', 'spring-type-15 A Steel'],
        reason: 'each once, A→Z; a spring with no type offers none');
    expect(find.byKey(const ValueKey<String>('spring-type-add')), findsOneWidget);
  });

  testWidgets('the form: kind, type, sizes, a name arranged with blocks', (tester) async {
    final springs = _FakeSpringRepository();
    await _openForm(tester, springs);

    expect(find.byType(SpringDrawing), findsOneWidget);
    // No fixed types: + adds one, which is picked and offered from then on.
    expect(find.byKey(const ValueKey<String>('spring-type-5 A Steel')), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('spring-type-add')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey<String>('spring-type-new')), '5 a steel');
    await tester.tap(find.byKey(const ValueKey<String>('spring-type-new-add')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('spring-type-5 A Steel')), findsOneWidget);
    expect(
      tester.widget<TextFormField>(find.byKey(const ValueKey<String>('spring-type'))).controller!.text,
      '5 A Steel',
    );
    await _type(tester, 'spring-coilLength', '114');
    await _type(tester, 'spring-coilNumber', '6');
    await _type(tester, 'spring-wireGauge', '22 SWG');
    expect(_preview(tester), 'Double Hook Spring 114 X 6', reason: 'the default format');

    // Wire Gauge into the name, joined by "-".
    await tester.ensureVisible(find.byKey(const ValueKey<String>('name-add-wireGauge')));
    await tester.tap(find.byKey(const ValueKey<String>('name-add-wireGauge')));
    await tester.pump();
    expect(_preview(tester), 'Double Hook Spring 114 X 6 22 SWG');
    await tester.tap(find.byKey(const ValueKey<String>('name-sep-wireGauge')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('name-sep-option-minus')).last);
    await tester.pumpAndSettle();
    expect(_preview(tester), 'Double Hook Spring 114 X 6 - 22 SWG');
    // The type in too, moved to the front.
    await tester.tap(find.byKey(const ValueKey<String>('name-add-springType')));
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await tester.tap(find.byKey(const ValueKey<String>('name-left-springType')));
      await tester.pump();
    }
    expect(_preview(tester), '5 A Steel Double Hook Spring 114 X 6 - 22 SWG');
    expect(
      tester.widget<IconButton>(find.byKey(const ValueKey<String>('name-left-springType'))).onPressed,
      isNull,
      reason: 'first already',
    );

    await tester.tap(find.byKey(const ValueKey<String>('spring-save')));
    await tester.pumpAndSettle();
    final sent = springs.created.single.toJson();
    expect(sent['kind'], 'Double Hook');
    expect(sent['springType'], '5 A Steel');
    expect(sent['coilLength'], '114');
    expect(sent['wireGauge'], '22 SWG');
    expect(sent.containsKey('freeLength'), isFalse, reason: 'only the kind\'s own sizes');
    expect((sent['nameFormat'] as List).map((t) => '${t['block']}${t['sep']}').toList(), [
      'springType ', 'kind ', 'spring ', 'coilLength ', 'coilNumberx', 'wireGauge-',
    ]);
  });

  testWidgets('a conical spring has its own sizes and drawing', (tester) async {
    final springs = _FakeSpringRepository();
    await _openForm(tester, springs);
    await tester.tap(find.byKey(const ValueKey<String>('spring-kind-conical')));
    await tester.pump();
    expect(tester.widget<SpringDrawing>(find.byType(SpringDrawing)).kind, SpringKind.conical);
    expect(find.byKey(const ValueKey<String>('spring-coilLength')), findsNothing);
    expect(find.byKey(const ValueKey<String>('spring-wireGauge')), findsNothing, reason: 'its wire is a diameter');
    await _type(tester, 'spring-freeLength', '20');
    await _type(tester, 'spring-totalCoils', '5');
    await _type(tester, 'spring-largeOd', '6');
    await _type(tester, 'spring-smallOd', '12');
    expect(_preview(tester), 'Conical Spring 20 X 5', reason: 'its default format follows the kind');
    await tester.tap(find.byKey(const ValueKey<String>('spring-save')));
    await tester.pumpAndSettle();
    expect(find.text('Smaller than Large OD'), findsOneWidget);
    expect(springs.created, isEmpty);
  });

  testWidgets('what the name needs is required', (tester) async {
    final springs = _FakeSpringRepository();
    await _openForm(tester, springs);
    await _type(tester, 'spring-coilOd', '8');
    await _type(tester, 'spring-coilId', '9');
    await tester.tap(find.byKey(const ValueKey<String>('spring-save')));
    await tester.pumpAndSettle();
    expect(find.text('Coil Length is needed'), findsOneWidget);
    expect(find.text('Coil Number is needed'), findsOneWidget);
    expect(find.text('Smaller than Coil OD'), findsOneWidget);
    expect(springs.created, isEmpty);
  });

  testWidgets('the same spring twice: says so, and opens the one that exists', (tester) async {
    final springs = _FakeSpringRepository();
    springs.refuse = SpringApiException(
      'This spring already exists: Double Hook Spring 114 X 6.',
      code: 'spring_exists',
      existing: _saved(_drawingInput(code: 'OLD-SP'), 9),
    );
    await _openForm(tester, springs);
    await _type(tester, 'spring-coilLength', '114');
    await _type(tester, 'spring-coilNumber', '6');
    await tester.tap(find.byKey(const ValueKey<String>('spring-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('already exists'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('spring-open-existing')));
    await tester.pumpAndSettle();
    expect(find.text('Edit spring'), findsOneWidget);
    expect(find.text('OLD-SP'), findsOneWidget);
  });

  testWidgets('the Springs window has Add spring and lists its springs', (tester) async {
    final springs = _FakeSpringRepository()
      ..springs = <SpringDefinition>[_saved(_drawingInput(code: 'SP-114', gauge: '22 SWG'), 71)];
    final group = _group('Springs', systemKey: springsGroupSystemKey);
    await _pump(
      tester,
      springs,
      overview: GroupOverview(group: group),
      button: (context) => ElevatedButton(
        onPressed: () => showGroupViewDialog(context, group: group),
        child: const Text('open'),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Double Hook Spring 114 X 6'), findsOneWidget);
    expect(find.text('Code SP-114'), findsOneWidget);
    expect(find.text('6 coils'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('group-add-rivet')), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('group-add-spring')));
    await tester.pumpAndSettle();
    expect(find.byType(SpringFormDialog), findsOneWidget);
  });

  testWidgets('the editor rail: a spring opens on Spring', (tester) async {
    final springs = _FakeSpringRepository()
      ..springs = <SpringDefinition>[_saved(_drawingInput(code: 'SP-114'), 71)];
    await _pump(
      tester,
      springs,
      button: (context) => SizedBox(
        width: 1500,
        height: 1000,
        child: ItemKindSwitcher(
          itemEditor: const Text('THE ITEM EDITOR'),
          itemId: 71,
          isRivet: false,
          isSpring: true,
          onClose: () {},
          onRivetSaved: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SpringFormDialog), findsOneWidget);
    expect(find.text('Edit spring'), findsOneWidget);
    expect(find.text('SP-114'), findsOneWidget);
    InkWell entry(ItemKind kind) =>
        tester.widget<InkWell>(find.byKey(ValueKey<String>('item-kind-${kind.name}')));
    expect(entry(ItemKind.rivet).onTap, isNull, reason: 'a spring is not a rivet');
    expect(entry(ItemKind.item).onTap, isNotNull);
  });

  testWidgets('an Other spring: its photo in the drawing\'s place, type and code', (
    tester,
  ) async {
    final springs = _FakeSpringRepository();
    final photoRepo = _PhotoRepo();
    final photos = EntityPhotosProvider(repository: photoRepo, listen: false);
    addTearDown(photos.dispose);
    SpringFormDialog.debugPickPhoto = () async => XFile.fromData(
      Uint8List.fromList(_png),
      name: 'spring.png',
      mimeType: 'image/png',
    );
    addTearDown(() => SpringFormDialog.debugPickPhoto = null);
    await _pump(
      tester,
      springs,
      photos: photos,
      button: (context) => ElevatedButton(
        onPressed: () => SpringFormDialog.open(context),
        child: const Text('open'),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // Beside Iron Connector.
    await tester.tap(find.byKey(const ValueKey<String>('spring-kind-other')));
    await tester.pumpAndSettle();
    expect(find.byType(SpringDrawing), findsNothing, reason: 'no drawing');
    expect(find.byKey(const ValueKey<String>('spring-photo-pick')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('spring-coilLength')), findsNothing, reason: 'no sizes');
    expect(find.byKey(const ValueKey<String>('spring-wireGrade')), findsNothing,
        reason: 'no gauge or grade');
    expect(find.byKey(const ValueKey<String>('spring-wireThickness')), findsOneWidget,
        reason: 'its wire\'s thickness, typed (owner, 2026-12-07)');

    // Type and code are both needed.
    await tester.tap(find.byKey(const ValueKey<String>('spring-save')));
    await tester.pumpAndSettle();
    expect(find.text('Spring Type is needed'), findsOneWidget);
    expect(find.text('Spring Code is needed: it tells this spring apart'), findsOneWidget);
    expect(springs.created, isEmpty);

    await _type(tester, 'spring-type', '5 A Steel');
    await _type(tester, 'spring-code', 'SP12');
    await _type(tester, 'spring-wireThickness', '22 SWG');
    expect(_preview(tester), '5 A Steel Spring - SP12',
        reason: 'in the name only when the naming format puts it there');

    // The photo is held until the spring exists, then put on it.
    await tester.tap(find.byKey(const ValueKey<String>('spring-photo-pick')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('spring-photo-drop')), findsOneWidget);
    expect(photoRepo.uploaded, isEmpty, reason: 'nothing to put it on yet');
    await tester.tap(find.byKey(const ValueKey<String>('spring-save')));
    await tester.pumpAndSettle();

    expect(springs.created, hasLength(1));
    final sent = springs.created.single.toJson();
    expect(sent['kind'], 'Other');
    expect(sent.containsKey('coilLength'), isFalse);
    expect(sent.containsKey('wireGrade'), isFalse);
    expect(sent['wireThickness'], '22 SWG');
    expect(
      photoRepo.uploaded.map((u) => (u.$1, u.$2)),
      [('item', '71')],
      reason: 'the photo picked is now the new spring\'s',
    );
  });

  testWidgets('Enter: starts in the first box, goes size to size, and a kind picked '
      'with the mouse sends the cursor on (owner, 2026-12-18)', (tester) async {
    final springs = _FakeSpringRepository();
    await _openForm(tester, springs);
    expect(_focusedKey(), 'spring-type', reason: 'opened with the cursor in the first box');

    await tester.enterText(find.byKey(const ValueKey<String>('spring-type')), '5 A Steel');
    await _enter(tester);
    await _enter(tester);
    expect(_focusedKey(), 'spring-code');
    await _enter(tester);
    await _enter(tester);
    expect(_focusedKey(), 'spring-coilLength-input');

    await tester.enterText(find.byKey(const ValueKey<String>('spring-coilLength-input')), '114');
    await _enter(tester);
    await _enter(tester);
    expect(_focusedKey(), 'spring-coilNumber',
        reason: 'the unit beside a size is not a stop: Enter goes to the next box');

    await tester.tap(find.byKey(const ValueKey<String>('spring-kind-conical')));
    await tester.pumpAndSettle();
    expect(_focusedKey(), 'spring-code',
        reason: 'after a pick with the mouse, the first box still empty');
  });

  testWidgets('a drawn spring has its photo beside the name, put on it once saved', (
    tester,
  ) async {
    final springs = _FakeSpringRepository();
    final photoRepo = _PhotoRepo();
    final photos = EntityPhotosProvider(repository: photoRepo, listen: false);
    addTearDown(photos.dispose);
    SpringFormDialog.debugPickPhoto = () async => XFile.fromData(
      Uint8List.fromList(_png),
      name: 'spring.png',
      mimeType: 'image/png',
    );
    addTearDown(() => SpringFormDialog.debugPickPhoto = null);
    await _pump(
      tester,
      springs,
      photos: photos,
      // Hosted, as in the item editor: the form stays open on the saved spring.
      button: (context) => SizedBox(
        width: 1500,
        height: 1000,
        child: SpringFormDialog(onSaved: (_) {}, onCancel: () {}),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SpringDrawing), findsOneWidget, reason: 'the drawing stays');
    await tester.tap(find.byKey(const ValueKey<String>('spring-photo-pick')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('spring-photo-drop')), findsOneWidget);

    await _type(tester, 'spring-coilLength', '114');
    await _type(tester, 'spring-coilNumber', '6');
    await tester.tap(find.byKey(const ValueKey<String>('spring-save')));
    await tester.pumpAndSettle();

    expect(springs.created, hasLength(1));
    expect(photoRepo.uploaded.map((u) => (u.$1, u.$2)), [('item', '71')]);
    expect(find.byKey(const ValueKey<String>('spring-photo')), findsOneWidget,
        reason: 'saved: the spring\'s own photo slot');
    expect(find.byType(SpringDrawing), findsOneWidget);
  });

  testWidgets('sizes can be entered in thou and OD vs ID compares across units', (tester) async {
    final springs = _FakeSpringRepository();
    await _pump(
      tester,
      springs,
      button: (context) => ElevatedButton(
        onPressed: () => SpringFormDialog.open(context),
        child: const Text('open'),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await _type(tester, 'spring-coilNumber', '6');

    await tester.ensureVisible(find.byKey(const ValueKey<String>('spring-coilLength-unit')));
    await tester.tap(find.byKey(const ValueKey<String>('spring-coilLength-unit')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'thou');
    await tester.pumpAndSettle();
    await tester.tap(find.text('thou').last);
    await tester.pumpAndSettle();
    await _type(tester, 'spring-coilLength', '50');
    expect(_preview(tester), 'Double Hook Spring 50 thou X 6');

    // Cross-unit validation: OD = 1 in, ID = 1200 thou -> error; ID = 500 thou -> valid.
    await tester.ensureVisible(find.byKey(const ValueKey<String>('spring-coilOd-unit')));
    await tester.tap(find.byKey(const ValueKey<String>('spring-coilOd-unit')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'inch');
    await tester.pumpAndSettle();
    await tester.tap(find.text('in').last);
    await tester.pumpAndSettle();
    await _type(tester, 'spring-coilOd', '1');

    await tester.ensureVisible(find.byKey(const ValueKey<String>('spring-coilId-unit')));
    await tester.tap(find.byKey(const ValueKey<String>('spring-coilId-unit')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'thou');
    await tester.pumpAndSettle();
    await tester.tap(find.text('thou').last);
    await tester.pumpAndSettle();
    await _type(tester, 'spring-coilId', '1200');

    await tester.ensureVisible(find.byKey(const ValueKey<String>('spring-save')));
    await tester.tap(find.byKey(const ValueKey<String>('spring-save')));
    await tester.pumpAndSettle();
    expect(find.text('Smaller than Coil OD'), findsOneWidget);
    expect(springs.created, isEmpty);

    await _type(tester, 'spring-coilId', '500');
    await tester.ensureVisible(find.byKey(const ValueKey<String>('spring-save')));
    await tester.tap(find.byKey(const ValueKey<String>('spring-save')));
    await tester.pumpAndSettle();

    expect(springs.created, hasLength(1));
    final sent = springs.created.single.toJson();
    expect(sent['coilLength'], <String, dynamic>{'text': '50', 'unit': 'thou'});
    expect(sent['coilOd'], <String, dynamic>{'text': '1', 'unit': 'in'});
    expect(sent['coilId'], <String, dynamic>{'text': '500', 'unit': 'thou'});
    expect(sent['coilNumber'], '6');
  });

  testWidgets('Coil ID calculates from Coil OD and Wire Gauge when linked, and stops when unlinked', (tester) async {
    final springs = _FakeSpringRepository();
    await _openForm(tester, springs);

    // Linked by default: 10 mm OD and 22 SWG (0.711 mm) -> 10 - 2*0.711 = 8.578 mm.
    expect(find.byIcon(Icons.link), findsOneWidget);
    await _type(tester, 'spring-coilOd', '10');
    await _type(tester, 'spring-wireGauge', '22 SWG');
    await tester.pump();

    TextField coilIdField() => tester.widget<TextField>(
      find.byKey(const ValueKey<String>('spring-coilId-input')),
    );
    expect(coilIdField().controller!.text, '8.578');

    // Clicking the link icon unlinks Coil ID; changing OD no longer overwrites it.
    await tester.ensureVisible(find.byKey(const ValueKey<String>('spring-coilId-link')));
    await tester.tap(find.byKey(const ValueKey<String>('spring-coilId-link')));
    await tester.pump();
    expect(find.byIcon(Icons.link_off), findsOneWidget);

    await _type(tester, 'spring-coilOd', '12');
    await tester.pump();
    expect(coilIdField().controller!.text, '8.578');

    // Re-linking recalculates immediately: 12 - 2*0.711 = 10.578. Typing
    // scrolled the field into view: taps wait for the scroll to stop.
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey<String>('spring-coilId-link')));
    await tester.tap(find.byKey(const ValueKey<String>('spring-coilId-link')));
    await tester.pump();
    expect(find.byIcon(Icons.link), findsOneWidget);
    expect(coilIdField().controller!.text, '10.578');
  });

  testWidgets('naming format order is retained for new springs and offered when editing', (tester) async {
    NamingFormatMemory.clearCache();
    addTearDown(NamingFormatMemory.clearCache);

    final springs = _FakeSpringRepository();
    await _openForm(tester, springs);

    await _type(tester, 'spring-coilLength', '114');
    await _type(tester, 'spring-coilNumber', '6');
    await _type(tester, 'spring-wireGauge', '22 SWG');
    await tester.ensureVisible(find.byKey(const ValueKey<String>('name-add-wireGauge')));
    await tester.tap(find.byKey(const ValueKey<String>('name-add-wireGauge')));
    await tester.pump();

    await tester.ensureVisible(find.byKey(const ValueKey<String>('spring-save')));
    await tester.tap(find.byKey(const ValueKey<String>('spring-save')));
    await tester.pumpAndSettle();

    // Next new spring form retains Wire Gauge in the naming format.
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await _type(tester, 'spring-coilLength', '50');
    await _type(tester, 'spring-coilNumber', '8');
    await _type(tester, 'spring-wireGauge', '24 SWG');
    expect(_preview(tester), 'Double Hook Spring 50 X 8 24 SWG');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    // Editing an older spring with the default format asks if we want the last order.
    final older = _saved(
      SpringInput(
        kind: SpringKind.doubleHook,
        springType: '',
        sizes: const <SpringSize, String>{
          SpringSize.coilLength: '90',
          SpringSize.coilNumber: '5',
        },
        wireGauge: '20 SWG',
        wireGrade: '',
        code: '',
        vendors: const <RivetVendorPrice>[],
        nameFormat: defaultSpringNameFormat(SpringKind.doubleHook),
      ),
      88,
    );
    await _pump(
      tester,
      springs,
      button: (context) => ElevatedButton(
        onPressed: () => SpringFormDialog.open(context, spring: older),
        child: const Text('edit'),
      ),
    );
    await tester.tap(find.text('edit'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('name-last-order-banner')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey<String>('name-use-last-order')));
    await tester.tap(find.byKey(const ValueKey<String>('name-use-last-order')));
    await tester.pump();
    expect(_preview(tester), 'Double Hook Spring 90 X 5 20 SWG');
    expect(find.byKey(const ValueKey<String>('name-last-order-banner')), findsNothing);
  });
}

/// A 1×1 PNG.
const List<int> _png = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
];
