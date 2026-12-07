import 'package:core_erp/features/items/domain/item_definition.dart';
import 'package:core_erp/features/items/domain/part_versions.dart';
import 'package:flutter_test/flutter_test.dart';

// A part's versions: the saved parts under one group with one name, in Part
// No order (Docs/architecture/16-part-versions.md).

ItemDefinition _part(int id, String name, {int groupId = 7, int? partNo, DateTime? made}) =>
    ItemDefinition(
      id: id,
      name: name,
      displayName: name,
      alias: '',
      partNo: partNo,
      groupId: groupId,
      unitId: 1,
      quantity: 0,
      namingFormat: const <String>[],
      variationTree: const [],
      usageCount: 0,
      isArchived: false,
      createdAt: made ?? DateTime(2026, 1, id),
      updatedAt: DateTime(2026),
    );

void main() {
  test('same group and name, oldest number first; spaces and case do not matter', () {
    final items = [
      _part(1, 'Dolly Patti', partNo: 2),
      _part(2, 'dolly  patti', partNo: 1),
      _part(3, 'Dolly Patti', groupId: 8, partNo: 3), // another Type
      _part(4, 'Dolly Plate', partNo: 4), // another name
      _part(5, 'Dolly Patti'), // never numbered: last
      _part(6, ' Dolly Patti ', partNo: 3),
    ];
    expect(
      partVersionsOf(items, groupId: 7, name: 'DOLLY PATTI').map((p) => p.id),
      [2, 1, 6, 5],
    );
  });

  test('a blank name has no family', () {
    expect(partVersionsOf([_part(1, '')], groupId: 7, name: '  '), isEmpty);
  });

  test('one number twice: the older part first', () {
    final items = [
      _part(9, 'Patti', partNo: 1, made: DateTime(2026, 3)),
      _part(8, 'Patti', partNo: 1, made: DateTime(2026, 2)),
    ];
    expect(partVersionsOf(items, groupId: 7, name: 'Patti').map((p) => p.id), [8, 9]);
  });
}
