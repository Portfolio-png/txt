import 'package:core_erp/features/items/domain/developed_for.dart';
import 'package:core_erp/features/items/domain/item_definition.dart';
import 'package:core_erp/features/items/domain/part_name.dart';
import 'package:flutter_test/flutter_test.dart';

// The Items list names a part Part No, Alloy, Part Name, Group — "1 MS patti
// dolly" (owner, 2026-11-30).

ItemVariationNodeDefinition _node(
  int id,
  String name,
  ItemVariationNodeKind kind, [
  List<ItemVariationNodeDefinition> children = const [],
]) => ItemVariationNodeDefinition(
  id: id,
  itemId: 1,
  parentNodeId: null,
  kind: kind,
  name: name,
  displayName: name,
  position: 0,
  isArchived: false,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
  children: children,
);

ItemDefinition _part({int? partNo, List<ItemVariationNodeDefinition> tree = const []}) =>
    ItemDefinition(
      id: 1,
      name: 'patti',
      alias: '',
      displayName: 'patti',
      partNo: partNo,
      partCode: '',
      quantity: 0,
      groupId: 2,
      unitId: 3,
      developedFor: DevelopedFor.empty,
      isArchived: false,
      usageCount: 0,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      variationTree: tree,
    );

void main() {
  test('Part No, Alloy, Part Name, Group', () {
    final part = _part(
      partNo: 1,
      tree: [
        _node(10, 'Alloy', ItemVariationNodeKind.property, [
          _node(11, 'MS', ItemVariationNodeKind.value),
        ]),
        _node(12, 'Thickness', ItemVariationNodeKind.property, [
          _node(13, '1.2 mm', ItemVariationNodeKind.value),
        ]),
      ],
    );
    expect(partListName(part, groupName: 'dolly'), '1 MS patti dolly');
  });

  test('a piece the part does not have is left out', () {
    expect(partListName(_part(), groupName: 'dolly'), 'patti dolly');
    expect(partListName(_part(partNo: 2)), '2 patti');
  });
}
