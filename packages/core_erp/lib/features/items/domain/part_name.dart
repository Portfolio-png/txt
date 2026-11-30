import 'item_definition.dart';

/// A part's name as people say it on the floor: with its number.
///
///     partNameWithNo('Patti', 1)  →  'Patti No. 1'
///     partNameWithNo('Patti', null) →  'Patti'
///
/// Owner, 2026-11-25: "when showing name of part show with number too … in
/// routing part will be Patti No. 1, then in raw material planning review
/// sheet show part name as Patti No. 1". The number is the part's Part No
/// (items.part_no) — the one the sheet's first line ends with.
String partNameWithNo(String name, int? partNo) {
  final trimmed = name.trim();
  if (partNo == null || partNo <= 0) return trimmed;
  // Already carries it (a label built twice must not read "No. 1 No. 1").
  if (trimmed.toLowerCase().endsWith(' no. $partNo')) return trimmed;
  return trimmed.isEmpty ? 'No. $partNo' : '$trimmed No. $partNo';
}

/// A part's name in the Items list, by the shop's convention (owner,
/// 2026-11-30): Part No, Alloy, Part Name, Group — "1 MS patti dolly". A piece
/// the part does not have is left out.
String partListName(ItemDefinition item, {String groupName = ''}) {
  final name = item.displayName.trim().isEmpty
      ? item.name.trim()
      : item.displayName.trim();
  final partNo = item.partNo;
  return [
    if (partNo != null && partNo > 0) '$partNo',
    partAlloyOf(item),
    name,
    groupName.trim(),
  ].where((piece) => piece.isNotEmpty).join(' ');
}

/// The part's alloy: the value under its Alloy property, wherever that sits
/// in its tree. Empty when it has none.
String partAlloyOf(ItemDefinition item) {
  String found = '';
  void visit(ItemVariationNodeDefinition node) {
    if (found.isNotEmpty) return;
    if (node.kind == ItemVariationNodeKind.property &&
        node.name.trim().toLowerCase() == 'alloy') {
      final value = node.activeChildren
          .where((child) => child.kind == ItemVariationNodeKind.value)
          .firstOrNull;
      if (value != null) {
        found = value.displayName.trim().isEmpty
            ? value.name.trim()
            : value.displayName.trim();
        return;
      }
    }
    node.activeChildren.forEach(visit);
  }

  item.activeVariationTree.forEach(visit);
  return found;
}
