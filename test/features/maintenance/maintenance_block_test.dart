import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper/features/dies/domain/die.dart';
import 'package:paper/features/machines/domain/machine.dart';
import 'package:paper/features/maintenance/maintenance_block.dart';

// The dashboard's Maintenance block (owner, 2026-12-01): machines under
// maintenance, dies marked for repair, and dies at or past 90% of their
// stroke life — worst first.

Machine _machine(String id, MachineStatus status) => Machine(
  id: id,
  name: 'Press $id',
  assetId: 'PP-$id',
  primaryPhotoUrl: '',
  groupId: null,
  makeModel: '',
  serialNumber: '',
  status: status,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

Die _die(
  String id, {
  DieStatus status = DieStatus.ready,
  int? strokes,
  int? life,
}) => Die(
  id: id,
  name: 'Die $id',
  toolCode: 'T-$id',
  photoUrls: const [],
  operationalNotes: '',
  compatibleMachineGroupIds: const [],
  strokeCount: strokes,
  maxStrokes: life,
  status: status,
  ownership: DieOwnership.inHouse,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

void main() {
  test('what needs maintenance, worst first', () {
    final due = maintenanceDue(
      [
        _machine('1', MachineStatus.active),
        _machine('2', MachineStatus.maintenance),
        _machine('3', MachineStatus.decommissioned),
      ],
      [
        _die('a', strokes: 10, life: 100), // fine
        _die('b', strokes: 91, life: 100), // due soon
        _die('c', strokes: 120, life: 100), // past its life
        _die('d', status: DieStatus.needsRepair), // marked
        _die('e', status: DieStatus.obsolete, strokes: 500, life: 100), // gone
        _die('f', strokes: 50), // no life known
      ],
    );
    expect(
      [for (final e in due) e.machine?.id ?? e.die!.id],
      ['c', 'd', '2', 'b'],
    );
    expect(due.first.reason, MaintenanceReason.overLife);
    expect(due.last.detail, contains('91%'));
  });

  testWidgets('nothing due: the block says all clear', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: MaintenanceBlock())),
    );
    await tester.pump();
    expect(find.text('Maintenance'), findsOneWidget);
    expect(find.text('All clear'), findsOneWidget);
    expect(find.text('No machine or die needs maintenance.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
