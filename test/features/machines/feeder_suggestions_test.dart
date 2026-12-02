import 'package:flutter_test/flutter_test.dart';
import 'package:paper/features/machines/domain/machine.dart';
import 'package:paper/features/machines/domain/machine_sheet_suggestions.dart';

// Feeders — machines in the default Feeders group — are offered only as a
// coil's or roll's FEEDER (owner, 2026-12-02), never as a machine a part runs
// on.

Machine _machine(String id, String assetId, int groupId, {
  String make = '',
  MachineStatus status = MachineStatus.active,
}) => Machine(
  id: id,
  name: assetId,
  assetId: assetId,
  primaryPhotoUrl: '',
  groupId: groupId,
  makeModel: '',
  serialNumber: '',
  status: status,
  machineMake: make,
  createdAt: DateTime(2026, 12, 1),
  updatedAt: DateTime(2026, 12, 1),
);

void main() {
  const feeders = 9;
  final all = [
    _machine('1', 'PP-1', 3, make: 'Bhurji'),
    _machine('7', 'F-1', feeders, make: 'Kaiser'),
    _machine('8', 'F-2', feeders, make: 'Vasant', status: MachineStatus.maintenance),
  ];

  test('feeders are offered as feeders, and nowhere else on the sheet', () {
    final offered = machineSheetSuggestionsFrom(all, feedersGroupId: feeders);
    expect(offered.machines.map((m) => m.assetId), ['PP-1']);
    expect(offered.makes, ['Bhurji'], reason: "a feeder's make is not a press make");
    expect(offered.feeders.map((m) => m.assetId), ['F-1'], reason: 'working feeders only');
    expect(offered.feeders.single.machineMake, 'Kaiser');
  });

  test('before groups load, nothing is called a feeder', () {
    final offered = machineSheetSuggestionsFrom(all, feedersGroupId: null);
    expect(offered.machines, hasLength(3));
    expect(offered.feeders, isEmpty);
  });
}
