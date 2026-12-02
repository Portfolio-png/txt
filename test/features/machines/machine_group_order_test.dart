import 'package:core_erp/features/groups/domain/group_definition.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper/features/machines/domain/machine.dart';
import 'package:paper/features/machines/domain/machine_group_order.dart';

// The machine dialog's Group list: recently used first, not the default
// Feeders by the alphabet (owner, 2026-12-02).

GroupDefinition _group(int id, String name, {String? systemKey}) => GroupDefinition(
  id: id,
  name: name,
  parentGroupId: null,
  isArchived: false,
  usageCount: 0,
  systemKey: systemKey,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

Machine _machine(String id, int groupId, DateTime at) => Machine(
  id: id,
  name: id,
  assetId: id,
  primaryPhotoUrl: '',
  groupId: groupId,
  makeModel: '',
  serialNumber: '',
  status: MachineStatus.active,
  createdAt: at,
  updatedAt: at,
);

void main() {
  final feeders = _group(1, 'Feeders', systemKey: feedersGroupSystemKey);
  final press = _group(2, 'Power Press');
  final punch = _group(3, 'Punching M');
  final bend = _group(4, 'Bending');

  test('the group used most recently is first; unused ones after, A–Z', () {
    final ordered = machineGroupsByRecentUse(
      [feeders, press, punch, bend],
      [
        _machine('PP-1', 2, DateTime(2026, 11, 1)),
        _machine('PM-1', 3, DateTime(2026, 12, 1)),
        _machine('PP-2', 2, DateTime(2026, 11, 20)),
      ],
    );
    expect(ordered.map((g) => g.name), ['Punching M', 'Power Press', 'Bending', 'Feeders']);
  });

  test('a feeder added just now puts Feeders first', () {
    final ordered = machineGroupsByRecentUse(
      [feeders, press],
      [
        _machine('PP-1', 2, DateTime(2026, 11, 1)),
        _machine('F-1', 1, DateTime(2026, 12, 2)),
      ],
    );
    expect(ordered.first.name, 'Feeders');
  });

  test('nothing used yet: the shop\'s own A–Z, the default Feeders last', () {
    final ordered = machineGroupsByRecentUse([press, feeders, bend], const []);
    expect(ordered.map((g) => g.name), ['Bending', 'Power Press', 'Feeders']);
  });
}
