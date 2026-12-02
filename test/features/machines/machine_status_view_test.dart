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
    expect(stalled.label, 'STALLED');
    expect(stalled.reason, startsWith('Stalled — no part assigned'));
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
}
