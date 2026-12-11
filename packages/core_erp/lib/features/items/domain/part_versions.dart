/// A part's versions (Docs/architecture/16-part-versions.md).
///
/// When the physical part changes — a new die, other dimensions — the shop
/// makes a NEW part that keeps the Group, Type and Part Name and takes the
/// next Part No: the Part No is the die generation ("part number is like
/// version", owner, 2026-11-25). So a part's versions are the saved parts
/// filed under the same group (the Type, when there is one) with the same
/// name, in Part No order — the very scope the backend counts Part Nos in
/// (`nextPartNo`, backend/modules/items/part-identity.js). No link is stored:
/// renaming a part takes it out of the family, as renaming means.
library;

import 'item_definition.dart';

/// A name as the family matches it: spaces collapsed, case ignored — the
/// backend's normalizeName.
String partFamilyName(String name) =>
    name.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

/// The saved parts under [groupId] named [name], oldest Part No first; a part
/// with no number comes after the numbered ones, oldest made first.
List<ItemDefinition> partVersionsOf(
  Iterable<ItemDefinition> items, {
  required int groupId,
  required String name,
}) {
  final wanted = partFamilyName(name);
  if (wanted.isEmpty) return const <ItemDefinition>[];
  final out = [
    for (final item in items)
      if (item.groupId == groupId && partFamilyName(item.name) == wanted) item,
  ];
  out.sort((a, b) {
    final an = a.partNo;
    final bn = b.partNo;
    if (an != null && bn != null && an != bn) return an.compareTo(bn);
    // 7, then 7A, then 7B.
    if (an != null && bn != null && a.partNoSuffix != b.partNoSuffix) {
      return a.partNoSuffix.compareTo(b.partNoSuffix);
    }
    if (an != null && bn == null) return -1;
    if (an == null && bn != null) return 1;
    final made = a.createdAt.compareTo(b.createdAt);
    return made != 0 ? made : a.id.compareTo(b.id);
  });
  return out;
}
