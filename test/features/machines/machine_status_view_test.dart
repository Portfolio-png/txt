import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper/features/machines/domain/machine.dart';
import 'package:paper/features/machines/domain/machine_status_view.dart';
import 'package:paper/features/machines/presentation/screens/machine_list_screen.dart';

// The Machines screen's status (owner, 2026-12-02): green ACTIVE, camel yellow
// STALLED (hover: why — no part assigned), orange MAINTENANCE, red
// DECOMMISSIONED; the pill carries total running hours = running hours a day ×
// the days from the date of manufacture till yesterday.

Machine _machine({
  MachineStatus status = MachineStatus.active,
  int? hoursPerDay,
  String? madeOn,
  int? year,
}) => Machine(
  id: '1',
  name: 'PP-1',
  assetId: 'PP-1',
  primaryPhotoUrl: '',
  groupId: 2,
  makeModel: '',
  serialNumber: '',
  status: status,
  runningHours: hoursPerDay,
  manufacturedOn: madeOn,
  manufacturedYear: year,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

void main() {
  final today = DateTime(2026, 12, 2);

  test('total running hours: hours a day × days from the date made to yesterday', () {
    // 1 Dec 2025 → 1 Dec 2026 (yesterday) is 366 days; 8 h a day.
    final m = _machine(hoursPerDay: 8, madeOn: '2025-12-01');
    expect(totalRunningHours(m, today: today), 8 * 366);
    expect(formatHours(8 * 366), '2,928 h');
    expect(formatHours(48200), '48,200 h');
    // Made yesterday: one day.
    expect(totalRunningHours(_machine(hoursPerDay: 10, madeOn: '2026-12-01'), today: today), 10);
  });

  test('no total without both: a year alone is not a date', () {
    expect(totalRunningHours(_machine(hoursPerDay: 8, year: 2011), today: today), isNull);
    expect(totalRunningHours(_machine(madeOn: '2011-08-12'), today: today), isNull);
    final view = machineStatusView(_machine(hoursPerDay: 8, year: 2011), partsAssigned: 1, today: today);
    expect(view.totalHours, isNull);
    expect(view.reason, contains('Add the date of manufacture'));
  });

  test('active with parts is ACTIVE; with none, STALLED and says why', () {
    final active = machineStatusView(_machine(), partsAssigned: 3, today: today);
    expect(active.status, ShownMachineStatus.active);
    expect(active.reason, contains('3 parts assigned'));
    final stalled = machineStatusView(_machine(hoursPerDay: 8, madeOn: '2025-12-01'), partsAssigned: 0, today: today);
    expect(stalled.status, ShownMachineStatus.stalled);
    expect(stalled.label, '', reason: 'the colour says it; the hover says why');
    expect(stalled.reason, startsWith('Stalled — in a pipeline, but no part assigned'));
    expect(stalled.totalHours, 2928, reason: 'hours on every status');
  });

  test('parts not loaded yet: nothing is called stalled on a guess', () {
    expect(machineStatusView(_machine(), partsAssigned: null, today: today).status, ShownMachineStatus.active);
  });

  test('maintenance and decommissioned keep their own status, parts or not', () {
    expect(
      machineStatusView(_machine(status: MachineStatus.maintenance), partsAssigned: 0, today: today).status,
      ShownMachineStatus.maintenance,
    );
    expect(
      machineStatusView(_machine(status: MachineStatus.decommissioned), partsAssigned: 0, today: today).status,
      ShownMachineStatus.decommissioned,
    );
  });

  test('hours as a span of time: 3Y2M1D, zero parts left out', () {
    // 3 years + 2 months + 1 day = (3×365 + 2×30 + 1) days × 24 h.
    expect(compactRunningTime((3 * 365 + 2 * 30 + 1) * 24), '3Y2M1D');
    expect(compactRunningTime((365 + 5) * 24), '1Y5D');
    expect(compactRunningTime(48200), '5Y6M3D');
    expect(compactRunningTime(15), '15H');
    expect(compactRunningTime(24 * 30), '1M');
  });

  testWidgets('the pill writes the hours in full when they fit, as 3Y2M1D when not', (tester) async {
    final view = MachineStatusView(
      status: ShownMachineStatus.active,
      reason: 'Active.',
      totalHours: (3 * 365 + 2 * 30 + 1) * 24,
    );
    Future<void> at(double width) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: width, child: MachineStatusPill(view: view)),
          ),
        ),
      ),
    );
    await at(400);
    expect(find.text('ACTIVE · 27,744 h'), findsOneWidget);
    await at(130);
    expect(find.text('ACTIVE · 3Y2M1D'), findsOneWidget, reason: 'too narrow for the hours');
    expect(tester.takeException(), isNull);
    await at(60);
    expect(find.text('ACTIVE · 3Y2M1D'), findsOneWidget, reason: 'shrunk, never cut');
    expect(tester.takeException(), isNull);
  });

  testWidgets('stalled: no word on the pill — the hours alone, or a dot; the '
      'hover says why', (tester) async {
    Future<void> pill(MachineStatusView view) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: SizedBox(width: 300, child: MachineStatusPill(view: view))),
        ),
      ),
    );
    await pill(const MachineStatusView(
      status: ShownMachineStatus.stalled,
      reason: 'Stalled — no part assigned to it.',
      totalHours: 2928,
    ));
    expect(find.text('2,928 h'), findsOneWidget);
    expect(find.textContaining('STALLED'), findsNothing);

    await pill(const MachineStatusView(
      status: ShownMachineStatus.stalled,
      reason: 'Stalled — no part assigned to it.',
    ));
    expect(find.byKey(const ValueKey('machine-status-pill')), findsOneWidget, reason: 'a dot');
    expect(find.byType(Text), findsNothing);
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(find.byKey(const ValueKey('machine-status-pill'))));
    await tester.pumpAndSettle();
    expect(find.text('Stalled — no part assigned to it.'), findsOneWidget, reason: 'the hover bubble');
  });

  test('stalled only when a pipeline uses the machine; otherwise active', () {
    // Owner, 2026-12-02: "at least one pipeline and machine is assigned to
    // pipeline, then only it makes sense to show that machine as stalled".
    final notInOne = machineStatusView(_machine(), partsAssigned: 0, inPipeline: false, today: today);
    expect(notInOne.status, ShownMachineStatus.active);
    expect(notInOne.reason, contains('not in any pipeline'));
    expect(
      machineStatusView(_machine(), partsAssigned: 0, inPipeline: null, today: today).status,
      ShownMachineStatus.active,
      reason: 'pipelines not read yet: no guess',
    );
    expect(
      machineStatusView(_machine(), partsAssigned: 0, inPipeline: true, today: today).status,
      ShownMachineStatus.stalled,
    );
  });

  test('a pipeline uses a machine it names, or any machine of a group it names', () {
    const use = PipelineMachines(ids: {'1'}, groupIds: {7});
    expect(use.uses(_machine()), isTrue, reason: 'named: id 1');
    final other = _machine().copyWith(id: '9', groupId: 7);
    expect(use.uses(other), isTrue, reason: 'its group is on a step');
    expect(use.uses(_machine().copyWith(id: '9', groupId: 8)), isFalse);
    expect(const PipelineMachines().uses(_machine()), isFalse, reason: 'no pipelines');
  });

  test('a feeder\'s capacity reads as its size; a press\'s as tons', () {
    const mm = 1000000;
    final feeder = _machine().copyWith(
      feederSize: const FeederSize(
        lengthMinNm: 100 * mm,
        lengthMaxNm: 300 * mm,
        breadthMinNm: 20 * mm,
        breadthMaxNm: 150 * mm,
      ),
    );
    expect(machineCapacityText(feeder), 'L 100–300 · B 20–150 mm');
    expect(
      machineCapacityText(_machine().copyWith(feederSize: const FeederSize(lengthMaxNm: 300 * mm))),
      'L up to 300 mm',
    );
    final press = _machine().copyWith(capacityKind: 'rated', capacityKgf: 35000);
    expect(machineCapacityText(press), '35 Ton');
  });

  test('a compressor\'s capacity reads as delivery, pressure and tank', () {
    final c = _machine().copyWith(airDelivery: '27.2', workingPressure: '8', tankCapacity: '500');
    expect(machineCapacityText(c), '27.2 CFM · 8 bar · 500 L');
  });
}
