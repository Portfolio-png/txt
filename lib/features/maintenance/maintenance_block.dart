import 'dart:async';

import 'package:core_erp/core/theme/soft_erp_theme.dart';
import 'package:core_erp/core/widgets/soft_primitives.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../dies/domain/die.dart';
import '../dies/presentation/providers/die_provider.dart';
import '../dies/presentation/screens/die_list_screen.dart';
import '../machines/domain/machine.dart';
import '../machines/presentation/providers/machine_provider.dart';
import '../machines/presentation/screens/machine_list_screen.dart';

/// Why something is on the Maintenance block, worst first.
enum MaintenanceReason { overLife, needsRepair, underMaintenance, dueSoon }

/// One machine or die that needs looking after.
class MaintenanceEntry {
  const MaintenanceEntry({
    required this.reason,
    required this.detail,
    this.machine,
    this.die,
  });

  final MaintenanceReason reason;

  /// "92% of 1,00,000 strokes", "Marked needs repair".
  final String detail;
  final Machine? machine;
  final Die? die;
}

/// A die this close to its stroke life is due (owner's dashboard, 2026-12-01).
const double kDieDueAt = 0.9;

/// What needs maintenance: machines marked Under maintenance; dies marked
/// Needs repair; dies at or past [kDieDueAt] of their stroke life. Obsolete
/// dies and decommissioned machines are not asked about. Worst first.
List<MaintenanceEntry> maintenanceDue(List<Machine> machines, List<Die> dies) {
  final out = <MaintenanceEntry>[];
  for (final machine in machines) {
    if (machine.status == MachineStatus.maintenance) {
      out.add(
        MaintenanceEntry(
          reason: MaintenanceReason.underMaintenance,
          detail: 'Marked under maintenance',
          machine: machine,
        ),
      );
    }
  }
  for (final die in dies) {
    if (die.status == DieStatus.obsolete) continue;
    final strokes = die.strokeCount;
    final life = die.maxStrokes;
    final used = (strokes != null && life != null && life > 0)
        ? strokes / life
        : null;
    if (used != null && used >= 1) {
      out.add(
        MaintenanceEntry(
          reason: MaintenanceReason.overLife,
          detail: 'Past its stroke life — $strokes of $life strokes',
          die: die,
        ),
      );
    } else if (die.status == DieStatus.needsRepair) {
      out.add(
        MaintenanceEntry(
          reason: MaintenanceReason.needsRepair,
          detail: 'Marked needs repair',
          die: die,
        ),
      );
    } else if (used != null && used >= kDieDueAt) {
      out.add(
        MaintenanceEntry(
          reason: MaintenanceReason.dueSoon,
          detail: '${(used * 100).floor()}% of its stroke life — $strokes of $life',
          die: die,
        ),
      );
    }
  }
  out.sort((a, b) => a.reason.index.compareTo(b.reason.index));
  return out;
}

/// The dashboard's Maintenance block (owner, 2026-12-01: "add maintenance
/// block in dashboard tab"): what needs looking after now, each opening its
/// own editor.
class MaintenanceBlock extends StatefulWidget {
  const MaintenanceBlock({super.key});

  @override
  State<MaintenanceBlock> createState() => _MaintenanceBlockState();
}

class _MaintenanceBlockState extends State<MaintenanceBlock> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Read once here; each list keeps itself fresh after.
      try {
        unawaited(context.read<MachinesProvider>().initialize());
      } catch (_) {}
      try {
        unawaited(context.read<DiesProvider>().initialize());
      } catch (_) {}
    });
  }

  @override
  Widget build(BuildContext context) {
    List<Machine> machines = const [];
    List<Die> dies = const [];
    try {
      machines = context.watch<MachinesProvider>().machines;
    } catch (_) {}
    try {
      dies = context.watch<DiesProvider>().dies;
    } catch (_) {}
    final due = maintenanceDue(machines, dies);
    final count = <MaintenanceReason, int>{};
    for (final e in due) {
      count[e.reason] = (count[e.reason] ?? 0) + 1;
    }

    return SoftSurface(
      key: const ValueKey<String>('dashboard-maintenance'),
      padding: const EdgeInsets.all(24),
      child: SizedBox(
        width: 664,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: SoftErpTheme.accent.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.build_circle_outlined,
                    color: SoftErpTheme.accentInk,
                    size: 28,
                  ),
                ),
                const SizedBox(width: 14),
                const Expanded(
                  child: Text(
                    'Maintenance',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 20),
                  ),
                ),
                Text(
                  due.isEmpty ? 'All clear' : '${due.length} to look at',
                  key: const ValueKey<String>('maintenance-count'),
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: due.isEmpty
                        ? SoftErpTheme.adaptInk(const Color(0xFF15803D))
                        : SoftErpTheme.adaptInk(const Color(0xFFB45309)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final reason in MaintenanceReason.values)
                  _Chip(reason: reason, count: count[reason] ?? 0),
              ],
            ),
            const SizedBox(height: 12),
            if (due.isEmpty)
              Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Row(
                  children: [
                    Icon(Icons.check_circle_outline, color: SoftErpTheme.adaptInk(const Color(0xFF15803D))),
                    SizedBox(width: 10),
                    Text(
                      'No machine or die needs maintenance.',
                      style: TextStyle(
                        fontSize: 15,
                        color: SoftErpTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              )
            else
              for (final entry in due.take(8)) _Row(entry: entry),
            if (due.length > 8)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'and ${due.length - 8} more',
                  style: TextStyle(
                    fontSize: 14,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

(String, IconData, Color) _look(MaintenanceReason reason) => switch (reason) {
  MaintenanceReason.overLife => (
    'Past stroke life',
    Icons.report_outlined,
    SoftErpTheme.adapt(const Color(0xFFB91C1C)),
  ),
  MaintenanceReason.needsRepair => (
    'Needs repair',
    Icons.handyman_outlined,
    SoftErpTheme.adapt(const Color(0xFFC2410C)),
  ),
  MaintenanceReason.underMaintenance => (
    'Under maintenance',
    Icons.precision_manufacturing_outlined,
    SoftErpTheme.adapt(const Color(0xFFB45309)),
  ),
  MaintenanceReason.dueSoon => (
    'Due soon',
    Icons.schedule_outlined,
    SoftErpTheme.adapt(const Color(0xFF1D4ED8)),
  ),
};

class _Chip extends StatelessWidget {
  const _Chip({required this.reason, required this.count});
  final MaintenanceReason reason;
  final int count;

  @override
  Widget build(BuildContext context) {
    final (label, icon, color) = _look(reason);
    final on = count > 0;
    return Container(
      key: ValueKey<String>('maintenance-chip-${reason.name}'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: on ? color.withValues(alpha: 0.10) : SoftErpTheme.adapt(const Color(0xFFF1F5F9)),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: on ? color : SoftErpTheme.textSecondary),
          const SizedBox(width: 6),
          Text(
            '$label · $count',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: on ? color : SoftErpTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.entry});
  final MaintenanceEntry entry;

  @override
  Widget build(BuildContext context) {
    final (label, icon, color) = _look(entry.reason);
    final machine = entry.machine;
    final die = entry.die;
    final name = machine != null
        ? (machine.assetId.trim().isEmpty ? machine.name : machine.assetId)
        : dieItemName(context, die!);
    final kind = machine != null ? 'Machine' : 'Die ${die!.toolCode}';
    return InkWell(
      key: ValueKey<String>(
        'maintenance-row-${machine != null ? 'machine-${machine.id}' : 'die-${die!.id}'}',
      ),
      borderRadius: BorderRadius.circular(12),
      onTap: () => machine != null
          ? MachinesScreen.openMachineEditor(context, machine: machine)
          : DiesScreen.openDieEditor(context, die: die),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Row(
          children: [
            Icon(icon, size: 20, color: color),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    '$kind · ${entry.detail}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
            Icon(Icons.chevron_right, color: SoftErpTheme.textSecondary),
          ],
        ),
      ),
    );
  }
}
