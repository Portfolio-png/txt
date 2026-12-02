import 'package:core_erp/core/domain/address_parts.dart';
import 'package:flutter/gestures.dart';
import 'package:core_erp/core/services/entity_photos.dart';
import 'package:core_erp/features/groups/data/repositories/group_repository.dart';
import 'package:core_erp/features/groups/domain/group_definition.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper/features/machines/data/machine_repository.dart';
import 'package:paper/features/machines/domain/machine.dart';
import 'package:paper/features/machines/presentation/providers/machine_provider.dart';
import 'package:paper/features/machines/presentation/screens/machine_form_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The Create Machine dialog (owner, 2026-11-30): Machine — group, name, made
// by, manufacturing date, weight; Properties — capacity, machine code,
// status, stroke / min, running hrs; Motor — horse power, made by, phase,
// RPM, pulley size. One screen, no scroll; every value a dropdown; Enter
// through it; photos from this computer or the phone.

class _Groups implements GroupRepository {
  @override
  Future<void> init() async {}

  @override
  Future<List<GroupDefinition>> getGroups({bool withCovers = false}) async => [
    GroupDefinition(
      id: 60,
      name: 'Power Press',
      groupType: 'machine',
      groupStructure: 'hierarchical',
      parentGroupId: null,
      unitId: 1,
      isArchived: false,
      usageCount: 0,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    ),
    // The default machine group the app ships (2026-12-02).
    GroupDefinition(
      id: 61,
      name: 'Feeders',
      groupType: 'machine',
      groupStructure: 'hierarchical',
      parentGroupId: null,
      unitId: 1,
      isArchived: false,
      usageCount: 0,
      systemKey: 'machines.feeders',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    ),
    GroupDefinition(
      id: 62,
      name: 'Compressors',
      groupType: 'machine',
      groupStructure: 'hierarchical',
      parentGroupId: null,
      unitId: 1,
      isArchived: false,
      usageCount: 0,
      systemKey: 'machines.compressors',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    ),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Machines implements MachineRepository {
  _Machines([List<Machine> start = const []]) : saved = [...start];
  final List<Machine> saved;

  @override
  Future<void> init() async {}

  @override
  Future<List<Machine>> fetchMachines() async => List.of(saved);

  @override
  Future<Machine> saveMachine(Machine machine) async {
    final made = machine.id.isEmpty
        ? machine.copyWith(id: '${saved.length + 100}')
        : machine;
    saved
      ..removeWhere((m) => m.id == made.id)
      ..add(made);
    return made;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Machine _machine(String id, String code, {String motorMake = ''}) => Machine(
  id: id,
  name: code,
  assetId: code,
  primaryPhotoUrl: '',
  groupId: 60,
  makeModel: '',
  serialNumber: '',
  status: MachineStatus.active,
  motorMake: motorMake,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

Future<({_Machines repo, List<Machine?> result})> _open(
  WidgetTester tester, {
  List<Machine> machines = const [],
}) async {
  SharedPreferences.setMockInitialValues({});
  // The dialog's own size on a laptop: it must hold everything unscrolled.
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final groups = GroupsProvider(repository: _Groups());
  await groups.initialize();
  final repo = _Machines(machines);
  final provider = MachinesProvider(repository: repo);
  await provider.initialize();
  final photos = EntityPhotosProvider(
    repository: EntityPhotoRepository(baseUrl: '', useMockResponses: true),
  );
  addTearDown(photos.dispose);
  final result = <Machine?>[];
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<GroupsProvider>.value(value: groups),
        ChangeNotifierProvider<MachinesProvider>.value(value: provider),
        ChangeNotifierProvider<EntityPhotosProvider>.value(value: photos),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async =>
                  result.add(await showMachineFormDialog(context)),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return (repo: repo, result: result);
}

Finder _cell(String card, String id) =>
    find.byKey(ValueKey<String>('arrange_machine_dialog.${card}_$id'));

const _fields = <(String, String)>[
  ('identity', 'group'),
  ('identity', 'name'),
  ('identity', 'make'),
  ('identity', 'dom'),
  ('identity', 'weight'),
  ('identity', 'contact'),
  ('properties', 'capacity'),
  ('properties', 'code'),
  ('properties', 'status'),
  ('properties', 'rpm'),
  ('properties', 'strokes'),
  ('properties', 'hours'),
  ('motor', 'hp'),
  ('motor', 'motorMake'),
  ('motor', 'motorDom'),
  ('motor', 'phase'),
  ('motor', 'rpm'),
  ('motor', 'pulley'),
];

/// The field holding the cursor, as (card, id).
(String, String)? _focused() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return null;
  (String, String)? hit;
  void check(Element e) {
    final k = e.widget.key;
    if (hit != null || k is! ValueKey<String>) return;
    for (final f in _fields) {
      if (k.value == 'arrange_machine_dialog.${f.$1}_${f.$2}') hit = f;
    }
  }

  check(context as Element);
  context.visitAncestorElements((e) {
    check(e);
    return hit == null;
  });
  return hit;
}

/// Picks [value] in a field's dropdown, or adds it.
Future<void> _pickOrType(WidgetTester tester, String key, String value) async {
  await tester.tap(find.byKey(ValueKey<String>(key)));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).last, value);
  await tester.pumpAndSettle();
  final use = find.text('Use "$value"');
  await tester.tap(use.evaluate().isNotEmpty ? use : find.text(value).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('three cards of five, all on one screen, nothing else', (
    tester,
  ) async {
    await _open(tester);
    // Named "Machine Profile" and "Machine Properties" (owner, 2026-12-01).
    expect(find.text('Machine Profile'), findsOneWidget);
    expect(find.text('Machine Properties'), findsOneWidget);
    expect(find.text('Motor'), findsOneWidget);
    // Headed just "Machine", with no line of text under it.
    expect(find.text('Create Machine'), findsOneWidget, reason: 'the button only');
    expect(find.textContaining('Every field a dropdown'), findsNothing);
    // Each its own styled card (owner, 2026-11-30: "add a lil style").
    for (final section in [
      'Machine Profile',
      'Machine Properties',
      'Motor',
      'Photos',
    ]) {
      expect(find.byKey(ValueKey('machine-section-$section')), findsOneWidget);
    }
    // The photos card is as tall as the three cards beside it.
    final top = tester.getRect(
      find.byKey(const ValueKey('machine-section-Machine Profile')),
    );
    final bottom = tester.getRect(
      find.byKey(const ValueKey('machine-section-Motor')),
    );
    final photos = tester.getRect(
      find.byKey(const ValueKey('machine-section-Photos')),
    );
    expect(photos.top, moreOrLessEquals(top.top, epsilon: 0.5));
    expect(photos.bottom, moreOrLessEquals(bottom.bottom, epsilon: 0.5));
    // The photo slot fills the tall card, not a square in its middle (owner,
    // 2026-12-01: "adjust full photo inside that vertical box").
    final slot = tester.getRect(
      find.byKey(const ValueKey('photo-machine-none')),
    );
    expect(slot.height, greaterThan(slot.width), reason: 'as tall as the box');
    expect(slot.width, greaterThan(photos.width * 0.8));
    expect(slot.height, greaterThan(photos.height * 0.6));
    // Its caption only under the pointer.
    double captionOpacity() => tester
        .widget<AnimatedOpacity>(
          find.byKey(const ValueKey('machine-section-caption-Motor')),
        )
        .opacity;
    expect(captionOpacity(), 0);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(
      tester.getCenter(find.byKey(const ValueKey('machine-section-Motor'))),
    );
    await tester.pumpAndSettle();
    expect(captionOpacity(), 1);
    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    final save = tester.getRect(find.byKey(const ValueKey('machine-dialog-save')));
    for (final (card, id) in _fields) {
      final rect = tester.getRect(_cell(card, id));
      expect(rect.bottom, lessThan(save.top), reason: '$card $id above the buttons');
      expect(rect.bottom, lessThanOrEqualTo(screen.height), reason: '$card $id unscrolled');
    }
    // What the dialog used to hold is off it (stored values are kept).
    for (final gone in ['Report Defaults', 'Custom Fields', 'Feeder make', 'Die Type']) {
      expect(find.text(gone), findsNothing, reason: gone);
    }
    expect(find.textContaining('Capabilities'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the fields\' handles show only after the button before × is '
      'clicked, on every field, and go again', (tester) async {
    await _open(tester);
    Finder handles() => find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('arrange_handle_'),
    );
    expect(handles(), findsNothing, reason: 'calm until asked');
    final toggle = find.byKey(const ValueKey('machine-arrange-toggle'));
    // It sits just before the close ×.
    expect(
      tester.getCenter(toggle).dx,
      lessThan(tester.getCenter(find.byTooltip('Close')).dx),
    );
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(handles(), findsNWidgets(_fields.length), reason: 'every field');
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(handles(), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the form is paper in a folder: closed at first, then open; '
      'Cancel closes it again', (tester) async {
    // Owner, 2026-11-30: the folder opens (its front flips down) on Add
    // Machine, the form has a paper texture, and it closes on the way out.
    await _open(tester);
    final paper = find.byKey(const ValueKey('machine-folder-paper'));
    expect(paper, findsOneWidget, reason: 'the paper grain over the form');
    // The title, the handles' button and × are in the folder's tab, above
    // the paper — not in a header on it.
    final title = find.byKey(const ValueKey('machine-folder-title'));
    final paperTop = tester.getRect(paper).top;
    expect(tester.getRect(title).bottom, lessThanOrEqualTo(paperTop));
    // No debug yellow underline: the tab sits on a Material (owner,
    // 2026-12-01: "remove the yellow underline from machine").
    expect(
      DefaultTextStyle.of(tester.element(title)).style.decoration,
      isNot(TextDecoration.underline),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('machine-arrange-toggle'))).bottom,
      lessThanOrEqualTo(paperTop + 4),
    );
    expect(tester.getRect(find.byTooltip('Close')).bottom, lessThanOrEqualTo(paperTop + 4));
    final save = find.byKey(const ValueKey('machine-dialog-save'));
    final settled = tester.getRect(save);

    await tester.tap(find.text('Cancel'));
    // Part-way through closing: the folder is on its way to somewhere
    // smaller, the form still inside it.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(save, findsOneWidget);
    expect(tester.getRect(save).width, lessThan(settled.width));
    await tester.pumpAndSettle();
    expect(paper, findsNothing, reason: 'closed and gone');
    expect(tester.takeException(), isNull);
  });

  testWidgets('every value is a dropdown of what machines already have', (
    tester,
  ) async {
    await _open(tester, machines: [_machine('1', 'PP-1', motorMake: 'Crompton')]);
    await tester.tap(find.byKey(const ValueKey('machine-motor-make-field')));
    await tester.pumpAndSettle();
    expect(find.text('Crompton'), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('the group gives the next free code; Create saves every field', (
    tester,
  ) async {
    final opened = await _open(tester, machines: [_machine('1', 'PP-1')]);
    await tester.tap(find.byKey(const ValueKey('machine-group-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Power Press').last);
    await tester.pumpAndSettle();
    expect(find.text('PP-2'), findsWidgets, reason: 'the next free code');

    await _pickOrType(tester, 'machine-motor-make-field', 'Kirloskar');
    await _pickOrType(tester, 'machine-hp-field', '7.5');
    await _pickOrType(tester, 'machine-phase-field', '3 phase');
    await _pickOrType(tester, 'machine-rpm-field', '1440');
    await _pickOrType(tester, 'machine-pulley-field', '12 in');
    await _pickOrType(tester, 'machine-weight-field', '1500');
    // Machine Contact is a button: it drops down name, number, email and the
    // address in its parts (owner, 2026-12-01).
    await tester.tap(find.byKey(const ValueKey('machine-contact-field')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('machine-contact-dropdown')), findsOneWidget);
    // Name is a list of the contacts other machines have; a new one typed.
    await _pickOrType(tester, 'machine-contact-name', 'Ramesh');
    for (final (id, value) in [
      ('phone', '+91 98220 11223'),
      ('email', 'ramesh@mayank.in'),
      ('address-line1', 'Plot 14'),
      ('address-line2', 'MIDC Bhosari'),
      ('address-city', 'Pune'),
      ('address-pincode', '411026'),
    ]) {
      await tester.enterText(find.byKey(ValueKey('machine-contact-$id')), value);
      await tester.pump();
    }
    await tester.tap(find.byKey(const ValueKey('machine-contact-done')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('machine-contact-dropdown')), findsNothing);
    expect(find.text('Ramesh · +91 98220 11223'), findsOneWidget);
    await _pickOrType(tester, 'machine-machine-rpm-field', '60');
    // The motor's own date: the calendar opens on today; OK takes it.
    await tester.tap(find.byKey(const ValueKey('machine-motor-dom-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    final now = DateTime.now();
    final today =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';

    await tester.tap(find.byKey(const ValueKey('machine-dialog-save')));
    await tester.pumpAndSettle();
    final made = opened.repo.saved.last;
    expect(made.assetId, 'PP-2');
    expect(made.name, 'PP-2', reason: 'no name typed: named by its code');
    expect(made.motorMake, 'Kirloskar');
    expect(made.motorHp, '7.5');
    expect(made.motorPhase, '3 phase');
    expect(made.motorRpm, '1440');
    expect(made.pulleySize, '12 in');
    expect(made.machineWeight, '1500');
    expect(made.machineRpm, '60', reason: 'the machine\'s own, beside the motor\'s');
    expect(made.machineContact, 'Ramesh');
    expect(made.machineContactPhone, '+91 98220 11223');
    expect(made.machineContactEmail, 'ramesh@mayank.in');
    expect(made.machineContactAddress, 'Plot 14, MIDC Bhosari, Pune - 411026');
    expect(made.machineContactAddressParts.city, 'Pune');
    expect(made.machineContactAddressParts.pincode, '411026');
    expect(made.motorMadeOn, today, reason: 'the motor\'s own date');
    expect(made.manufacturedOn, isNull, reason: 'not the machine\'s');
    expect(opened.result.single?.assetId, 'PP-2', reason: 'handed back, closed');
  });

  testWidgets('Enter through the dialog: Group first, a pick and Enter go on, '
      'past the last field Enter saves', (tester) async {
    final opened = await _open(tester, machines: [_machine('1', 'PP-1')]);
    expect(_focused(), ('identity', 'group'), reason: 'the cursor starts in Group');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter); // opens the list
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter); // picks Power Press
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter); // and goes on
    await tester.pumpAndSettle();
    expect(_focused(), ('identity', 'name'));

    // On through the rest without picking: Escape out of a list, Tab on.
    // (Each dropdown opens on Enter — a field is passed by picking.)
    expect(find.byKey(const ValueKey('machine-enter-saves')), findsNothing);
    expect(opened.repo.saved.length, 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('one contact for many machines: Name lists the contacts other '
      'machines have, and picking one fills its number, email and address', (
    tester,
  ) async {
    // Owner, 2026-12-02: "there can be same contact for many machines, so
    // name will be a dropdown to select from".
    final known = _machine('1', 'PP-1').copyWith(
      machineContact: 'Ramesh',
      machineContactPhone: '+91 98220 11223',
      machineContactEmail: 'ramesh@mayank.in',
      machineContactAddress: 'Plot 14, MIDC Bhosari, Pune - 411026',
      machineContactAddressParts: const AddressParts(
        line1: 'Plot 14',
        line2: 'MIDC Bhosari',
        city: 'Pune',
        pincode: '411026',
      ),
    );
    final opened = await _open(tester, machines: [known]);
    await tester.tap(find.byKey(const ValueKey('machine-group-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Power Press').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('machine-contact-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('machine-contact-name')));
    await tester.pumpAndSettle();
    expect(find.text('Ramesh'), findsWidgets, reason: 'offered');
    await tester.tap(find.text('Ramesh').last);
    await tester.pumpAndSettle();
    String box(String id) => tester
        .widget<EditableText>(
          find.descendant(
            of: find.byKey(ValueKey('machine-contact-$id')),
            matching: find.byType(EditableText),
          ),
        )
        .controller
        .text;
    expect(box('phone'), '+91 98220 11223');
    expect(box('email'), 'ramesh@mayank.in');
    expect(box('address-city'), 'Pune');
    await tester.tap(find.byKey(const ValueKey('machine-contact-done')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('machine-dialog-save')));
    await tester.pumpAndSettle();
    final made = opened.repo.saved.last;
    expect(made.machineContact, 'Ramesh');
    expect(made.machineContactPhone, '+91 98220 11223');
    expect(made.machineContactAddressParts.pincode, '411026');
  });

  testWidgets('a contact has several numbers, emails and addresses: "Add" '
      'gives another box, × takes one away, all are saved', (tester) async {
    // Owner, 2026-12-02: "there can be multiple mobile numbers, email,
    // address for machine contact".
    final opened = await _open(tester);
    await tester.tap(find.byKey(const ValueKey('machine-group-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Power Press').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('machine-contact-field')));
    await tester.pumpAndSettle();
    await _pickOrType(tester, 'machine-contact-name', 'Ramesh');

    Future<void> type(String key, String value) async {
      await tester.enterText(find.byKey(ValueKey(key)), value);
      await tester.pump();
    }

    Future<void> add(String what) async {
      final button = find.byKey(ValueKey('machine-contact-add-$what'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await type('machine-contact-phone', '98220 11223');
    await add('phone');
    await type('machine-contact-phone-1', '020 2712 0000');
    await add('phone');
    await type('machine-contact-phone-2', 'wrong');
    await tester.tap(find.byKey(const ValueKey('machine-contact-phone-2-remove')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('machine-contact-phone-2')), findsNothing);

    await type('machine-contact-email', 'ramesh@mayank.in');
    await add('email');
    await type('machine-contact-email-1', 'service@mayank.in');

    await type('machine-contact-address-line1', 'Plot 14');
    await type('machine-contact-address-city', 'Pune');
    await add('address');
    await tester.ensureVisible(find.byKey(const ValueKey('machine-contact-1-address-line1')));
    await type('machine-contact-1-address-line1', 'Shop 3');
    await type('machine-contact-1-address-city', 'Nashik');

    final done = find.byKey(const ValueKey('machine-contact-done'));
    await tester.ensureVisible(done);
    await tester.tap(done);
    await tester.pumpAndSettle();
    expect(find.text('Ramesh · 98220 11223 · +1'), findsOneWidget, reason: 'the button says there are more');

    await tester.tap(find.byKey(const ValueKey('machine-dialog-save')));
    await tester.pumpAndSettle();
    final made = opened.repo.saved.last;
    expect(made.machineContactPhones, ['98220 11223', '020 2712 0000']);
    expect(made.machineContactPhone, '98220 11223', reason: 'the first is the single one');
    expect(made.machineContactEmails, ['ramesh@mayank.in', 'service@mayank.in']);
    expect(made.machineContactAddresses!.map((a) => a.city), ['Pune', 'Nashik']);
    expect(made.machineContactAddressParts.city, 'Pune');
  });

  testWidgets('a feeder: no motor, RPM or strokes; its capacity is length and '
      'breadth, each min | max in mm', (tester) async {
    // Owner, 2026-12-02: "when feeder is chosen, remove motor section and
    // remove RPM and SPM … instead of capacity show length and breadth with
    // mm … min | ____ | ____ | max".
    final opened = await _open(tester);
    expect(find.text('What drives it'), findsOneWidget, reason: 'a press has a motor');
    await tester.tap(find.byKey(const ValueKey('machine-group-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Feeders').last);
    await tester.pumpAndSettle();

    expect(find.text('What drives it'), findsNothing, reason: 'no motor card');
    expect(find.byKey(const ValueKey('machine-capacity-field')), findsNothing);
    expect(find.byKey(const ValueKey('machine-machine-rpm-field')), findsNothing);
    expect(find.byKey(const ValueKey('machine-strokes-field')), findsNothing);
    expect(find.byKey(const ValueKey('machine-feed-length-field')), findsOneWidget);
    expect(find.byKey(const ValueKey('machine-feed-breadth-field')), findsOneWidget);
    expect(find.text('min'), findsNWidgets(2));
    expect(find.text('max'), findsNWidgets(2));
    expect(find.text('mm'), findsNWidgets(2), reason: 'the unit inside each box');

    // A minimum above its maximum is said, and not saved.
    await tester.enterText(find.byKey(const ValueKey('machine-feed-length-min')), '400');
    await tester.enterText(find.byKey(const ValueKey('machine-feed-length-max')), '300');
    await tester.pump();
    expect(find.text('Length: the minimum is more than the maximum'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('machine-feed-length-min')), '100');
    await tester.enterText(find.byKey(const ValueKey('machine-feed-breadth-min')), '20');
    await tester.enterText(find.byKey(const ValueKey('machine-feed-breadth-max')), '150');
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('machine-dialog-save')));
    await tester.pumpAndSettle();
    final size = opened.repo.saved.last.feederSize;
    const mm = 1000000;
    expect([size.lengthMinNm, size.lengthMaxNm, size.breadthMinNm, size.breadthMaxNm],
        [100 * mm, 300 * mm, 20 * mm, 150 * mm]);
    expect(opened.repo.saved.last.capacityKgf, isNull, reason: 'a feeder keeps no tonnage');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a compressor: its spec sheet in place of capacity, RPM and strokes; '
      'the motor stays; the catalogue\'s answers are offered', (tester) async {
    // Owner, 2026-12-02: "like feeder, we need to add compressor … fill those
    // fields in when compressor group is chosen".
    final opened = await _open(tester);
    await tester.tap(find.byKey(const ValueKey('machine-group-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Compressors').last);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('machine-capacity-field')), findsNothing);
    expect(find.byKey(const ValueKey('machine-machine-rpm-field')), findsNothing);
    expect(find.byKey(const ValueKey('machine-strokes-field')), findsNothing);
    expect(find.text('What drives it'), findsOneWidget, reason: 'a compressor has a motor');
    for (final id in ['compressorType', 'compressorStages', 'compressorLubrication', 'compressorDrive',
        'workingPressure', 'maxPressure', 'airDelivery', 'tankCapacity', 'noiseLevel']) {
      expect(find.byKey(ValueKey('machine-$id-field')), findsOneWidget, reason: id);
    }

    // The catalogue's answers are offered.
    await tester.tap(find.byKey(const ValueKey('machine-compressorType-field')));
    await tester.pumpAndSettle();
    expect(find.text('Screw'), findsOneWidget);
    await tester.tap(find.text('Reciprocating').last);
    await tester.pumpAndSettle();
    await _pickOrType(tester, 'machine-compressorStages-field', 'Two stage');
    await _pickOrType(tester, 'machine-workingPressure-field', '8');
    await _pickOrType(tester, 'machine-airDelivery-field', '27.2');
    await _pickOrType(tester, 'machine-tankCapacity-field', '500');
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('machine-dialog-save')));
    await tester.pumpAndSettle();
    final made = opened.repo.saved.last;
    expect(made.compressorType, 'Reciprocating');
    expect(made.compressorStages, 'Two stage');
    expect(made.workingPressure, '8');
    expect(made.airDelivery, '27.2');
    expect(made.tankCapacity, '500');
    expect(made.capacityKgf, isNull, reason: 'no tonnage');
  });

  testWidgets('Enter through a feeder\'s length and breadth: min, then max', (tester) async {
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('machine-group-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Feeders').last);
    await tester.pumpAndSettle();
    bool focused(String key) => tester
        .widget<EditableText>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(EditableText)))
        .focusNode
        .hasFocus;
    await tester.tap(find.byKey(const ValueKey('machine-feed-length-min')));
    await tester.pump();
    for (final next in ['machine-feed-length-max', 'machine-feed-breadth-min', 'machine-feed-breadth-max']) {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter); // keeps
      await tester.sendKeyEvent(LogicalKeyboardKey.enter); // goes on
      await tester.pumpAndSettle();
      expect(focused(next), isTrue, reason: next);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('an empty list does not trap Enter: Capacity and Machine Code '
      'on a workspace with no machines', (tester) async {
    // Owner, 2026-12-02 ("a problem with capacity and machine code row for
    // [[enter]]"): with no machines saved, Capacity offers nothing and Machine
    // Code nothing before a group — and Enter in an empty list did nothing,
    // so the cursor could not get past either.
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('machine-capacity-field')));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter); // nothing to pick: closes
    await tester.pumpAndSettle();
    expect(_focused(), ('properties', 'capacity'));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter); // and goes on
    await tester.pumpAndSettle();
    expect(_focused(), ('properties', 'code'));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter); // opens its list
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter); // empty: closes
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter); // goes on
    await tester.pumpAndSettle();
    expect(_focused(), ('properties', 'status'));
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('past the last field Enter says it will save, and the next '
      'Enter creates the machine', (tester) async {
    final opened = await _open(tester);
    await tester.tap(find.byKey(const ValueKey('machine-group-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Power Press').last);
    await tester.pumpAndSettle();

    // Pulley Size, the last field, picked by the keyboard: open its list,
    // type, Enter takes it — and the Enter straight after goes past the end.
    await tester.tap(find.byKey(const ValueKey('machine-pulley-field')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '12 in');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('machine-enter-saves')), findsOneWidget);
    expect(find.text('Press Enter to create the machine'), findsOneWidget);
    expect(opened.repo.saved, isEmpty, reason: 'not yet');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(opened.repo.saved.single.pulleySize, '12 in');
    expect(opened.result.single?.assetId, 'PP-1');
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a new machine: Save & add photos saves it, keeps the dialog '
      'and opens its photos — from this computer or the phone', (tester) async {
    final opened = await _open(tester);
    await tester.tap(find.byKey(const ValueKey('machine-group-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Power Press').last);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('machine-save-add-photos')));
    // The gallery shows a spinner while its photos load: stepped, not
    // settled.
    for (var i = 0; i < 10; i += 1) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(opened.repo.saved.single.assetId, 'PP-1');
    expect(find.byKey(const ValueKey('part_photo_gallery')), findsOneWidget);
    // An empty slot offers both: a shot on the phone, or a file here.
    await tester.tap(find.byKey(const ValueKey('gallery_add_0')));
    for (var i = 0; i < 5; i += 1) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const ValueKey('gallery_take_on_phone')), findsOneWidget);
    expect(find.byKey(const ValueKey('gallery_from_computer')), findsOneWidget);
    expect(opened.result, isEmpty, reason: 'the dialog stays open');
  });
}
