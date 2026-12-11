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
///
/// [suffix] is the letters after the number: 'Patti No. 7B'.
String partNameWithNo(String name, int? partNo, [String suffix = '']) {
  final trimmed = name.trim();
  if (partNo == null || partNo <= 0) return trimmed;
  final no = '$partNo$suffix';
  // Already carries it (a label built twice must not read "No. 1 No. 1").
  if (trimmed.toLowerCase().endsWith(' no. ${no.toLowerCase()}')) {
    return trimmed;
  }
  // Nor when it carries the number with its letters and only the number was
  // handed here: 'Patti No. 7B' with 7 stays as it is.
  if (suffix.isEmpty &&
      RegExp(' no\\. $partNo[a-z]{1,3}\$').hasMatch(trimmed.toLowerCase())) {
    return trimmed;
  }
  return trimmed.isEmpty ? 'No. $no' : '$trimmed No. $no';
}

/// A part's name in the Items list, by the shop's convention: Part No with
/// "No." after it, Alloy, Part Name — "1 No. MS patti" (owner, 2026-11-30;
/// 2026-12-01: the group left out of the name, "No." after the number). A
/// piece the part does not have is left out.
String partListName(ItemDefinition item) {
  final name = item.displayName.trim().isEmpty
      ? item.name.trim()
      : item.displayName.trim();
  final partNo = item.partNo;
  return [
    if (partNo != null && partNo > 0) '${item.partNoLabel} No.',
    partAlloyOf(item),
    name,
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
