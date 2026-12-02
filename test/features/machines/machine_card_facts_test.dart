import 'package:core_erp/features/groups/data/repositories/group_repository.dart';
import 'package:core_erp/features/groups/domain/group_definition.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper/features/machines/data/machine_repository.dart';
import 'package:paper/features/machines/domain/machine.dart';
import 'package:paper/features/machines/domain/machine_status_view.dart';
import 'package:paper/features/machines/presentation/providers/machine_provider.dart';
import 'package:paper/features/machines/presentation/screens/machine_list_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// A machine's card shows its values (owner, 2026-11-30) — the bigger the
// card, the more: at its biggest, Machine (made by, manufactured), Properties
// (capacity, code, RPM, stroke / min, running hrs) and Motor (horse power,
// made by, pulley size), beside the name, group, status and barcode it had.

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
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Machines implements MachineRepository {
  _Machines(this.machines);
  final List<Machine> machines;

  @override
  Future<void> init() async {}

  @override
  Future<List<Machine>> fetchMachines() async => List.of(machines);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _press = Machine(
  id: '1',
  name: 'J-1',
  assetId: 'J-1',
  primaryPhotoUrl: '',
  groupId: 60,
  makeModel: '',
  serialNumber: '',
  status: MachineStatus.active,
  machineMake: 'Mayank',
  manufacturedOn: '2011-04-03',
  capacityKind: 'rated',
  capacityKgf: 35000,
  machineRpm: '60',
  strokesPerMinute: 110,
  runningHours: 5001,
  motorHp: '7.5',
  motorMake: 'Crompton',
  pulleySize: '12 in',
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

Future<void> _pump(WidgetTester tester, double scale, {bool grid = true}) async {
  // A fresh screen each time: it reads the card size once, as it opens.
  await tester.pumpWidget(const SizedBox());
  SharedPreferences.setMockInitialValues({
    'machines_grid_view': grid,
    'machines_card_scale': scale,
  });
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final groups = GroupsProvider(repository: _Groups());
  await groups.initialize();
  final machines = MachinesProvider(repository: _Machines([_press]));
  await machines.initialize();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<GroupsProvider>.value(value: groups),
        ChangeNotifierProvider<MachinesProvider>.value(value: machines),
      ],
      child: const MaterialApp(home: Scaffold(body: MachinesScreen())),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets('the biggest card shows every value, in its three groups', (
    tester,
  ) async {
    await _pump(tester, 2.0);
    expect(find.byKey(const ValueKey('machine-card-facts-3')), findsOneWidget);
    for (final text in [
      'MACHINE',
      'PROPERTIES',
      'MOTOR',
      'Mayank',
      '03/04/2011',
      '35 Ton',
      '60',
      '110',
      '5001',
      '7.5',
      'Crompton',
      '12 in',
      'Power Press',
    ]) {
      expect(find.text(text), findsWidgets, reason: text);
    }
    expect(tester.takeException(), isNull, reason: 'nothing overflows');
  });

  test('a bare pulley number reads in inches; typed words stay', () {
    // Owner, 2026-12-01: "for pulley size, give inch unit".
    expect(pulleyInInches('12'), '12 in');
    expect(pulleyInInches(' 7.5 '), '7.5 in');
    expect(pulleyInInches('12 in'), '12 in');
    expect(pulleyInInches('300 mm'), '300 mm');
    expect(pulleyInInches(''), '');
  });

  testWidgets('smaller cards show less, and nothing overflows at any size', (
    tester,
  ) async {
    for (final (scale, tier) in [
      (0.5, 0),
      (0.8, 0),
      (1.0, 1),
      (1.2, 2),
      (1.5, 2),
      (1.6, 3),
      (2.0, 3),
    ]) {
      await _pump(tester, scale);
      for (final t in [1, 2, 3]) {
        expect(
          find.byKey(ValueKey('machine-card-facts-$t')),
          t == tier ? findsOneWidget : findsNothing,
          reason: 'at ${scale}x',
        );
      }
      expect(tester.takeException(), isNull, reason: 'at ${scale}x');
    }
  });

  testWidgets('the list shows capacity, SPM, running hrs and pulley; the '
      'status pill is coloured and carries the total running hours', (tester) async {
    // Owner, 2026-12-02: those columns in place of group and capabilities;
    // total = running hours a day × days from the date made till yesterday.
    await _pump(tester, 1.0, grid: false);
    for (final header in ['Capacity', 'SPM', 'Running Hrs', 'Pulley Size', 'Status']) {
      expect(find.text(header), findsOneWidget, reason: header);
    }
    expect(find.text('Group'), findsNothing);
    expect(find.text('Capabilities'), findsNothing);
    expect(find.text('35 Ton'), findsOneWidget);
    expect(find.text('110'), findsOneWidget);
    expect(find.text('5001 h/day'), findsOneWidget);
    expect(find.text('12 in'), findsOneWidget);
    final total = totalRunningHours(_press)!;
    expect(find.text('ACTIVE · ${formatHours(total)}'), findsOneWidget);
    expect(tester.takeException(), isNull, reason: 'nothing overflows');
  });
}
