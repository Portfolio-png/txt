import 'package:core_erp/features/groups/domain/group_definition.dart';

import 'machine.dart';

/// Machine groups in the order a picker offers them: the group whose machines
/// were added or changed most recently first, then the ones not used yet —
/// the shop's own A–Z, then the app's defaults (owner, 2026-12-02: the default Feeders group sat at the top of the
/// list though nobody had used it — "can we have top to be recently used?").
///
/// "Used" is read off the machines themselves, so every computer agrees and
/// nothing extra is stored.
List<GroupDefinition> machineGroupsByRecentUse(
  Iterable<GroupDefinition> groups,
  Iterable<Machine> machines,
) {
  final lastUsed = <int, DateTime>{};
  for (final machine in machines) {
    final id = machine.groupId;
    if (id == null) continue;
    final at = machine.updatedAt;
    final seen = lastUsed[id];
    if (seen == null || at.isAfter(seen)) lastUsed[id] = at;
  }
  final ordered = groups.toList();
  ordered.sort((a, b) {
    final ua = lastUsed[a.id];
    final ub = lastUsed[b.id];
    if (ua != null && ub != null) return ub.compareTo(ua);
    if (ua != null) return -1;
    if (ub != null) return 1;
    // Unused: the shop's own groups before the ones the app ships (Feeders),
    // which nobody chose.
    if (a.isSystem != b.isSystem) return a.isSystem ? 1 : -1;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return ordered;
}
