import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../quotes/domain/quote_models.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';

class WorkOrdersScreen extends StatefulWidget {
  const WorkOrdersScreen({
    super.key,
    this.machines = const <QuoteMachineOption>[],
    this.onDispatched,
    this.openChallansNavigation,
  });

  final List<QuoteMachineOption> machines;
  final VoidCallback? onDispatched;
  final VoidCallback? openChallansNavigation;

  @override
  State<WorkOrdersScreen> createState() => _WorkOrdersScreenState();
}

class _WorkOrdersScreenState extends State<WorkOrdersScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _statusFilter = '';
  int? _machineFilter;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(context.read<WorkOrdersProvider>().loadWorkOrders());
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _addCustomPieces(WorkOrderRecord wo) async {
    final qtyCtrl = TextEditingController(text: '${wo.remainingQty > 0 ? wo.remainingQty : 1}');
    final scrapCtrl = TextEditingController(text: '0');
    final noteCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Log Pieces · ${wo.woNo}'),
        content: SizedBox(
          width: 340,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: qtyCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Good Pieces Completed (+delta)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: scrapCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Scrap Pieces (+delta)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: noteCtrl,
                decoration: const InputDecoration(
                  labelText: 'Operator / Shift Note',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Save Progress'),
          ),
        ],
      ),
    );
    final goodDelta = int.tryParse(qtyCtrl.text.trim()) ?? 0;
    final scrapDelta = int.tryParse(scrapCtrl.text.trim()) ?? 0;
    final note = noteCtrl.text.trim();
    qtyCtrl.dispose();
    scrapCtrl.dispose();
    noteCtrl.dispose();
    if (ok != true || !mounted) return;

    final updated = await context.read<WorkOrdersProvider>().recordProgress(
      wo.id,
      completedDelta: goodDelta,
      scrapDelta: scrapDelta,
      note: note,
    );
    if (!mounted) return;
    if (updated == null) {
      showAppSnack(
        SnackBar(
          content: Text(
            context.read<WorkOrdersProvider>().errorMessage ?? 'Update failed.',
          ),
        ),
      );
    }
  }

  Future<void> _dispatch(WorkOrderRecord wo) async {
    final qty = wo.completedQty > 0 ? wo.completedQty : wo.targetQty;
    final res = await context.read<WorkOrdersProvider>().dispatchWorkOrder(
      wo.id,
      quantity: qty,
    );
    if (!mounted) return;
    if (res == null) {
      showAppSnack(
        SnackBar(
          content: Text(
            context.read<WorkOrdersProvider>().errorMessage ?? 'Dispatch failed.',
          ),
        ),
      );
      return;
    }
    widget.onDispatched?.call();
    showAppSnack(
      SnackBar(
        content: Text(
          res.challanNo.isNotEmpty
              ? 'Dispatched via Challan ${res.challanNo}.'
              : 'Dispatched ${wo.woNo}.',
        ),
        action: widget.openChallansNavigation == null
            ? null
            : SnackBarAction(
                label: 'View Challans',
                onPressed: widget.openChallansNavigation!,
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<WorkOrdersProvider>();
    final needle = _searchController.text.trim().toLowerCase();
    final filtered = provider.workOrders.where((w) {
      if (_statusFilter.isNotEmpty && w.status.apiValue != _statusFilter) {
        return false;
      }
      if (_machineFilter != null && w.machineId != _machineFilter) {
        return false;
      }
      if (needle.isNotEmpty) {
        return w.woNo.toLowerCase().contains(needle) ||
            w.orderNo.toLowerCase().contains(needle) ||
            w.itemName.toLowerCase().contains(needle) ||
            w.clientName.toLowerCase().contains(needle) ||
            w.machineName.toLowerCase().contains(needle);
      }
      return true;
    }).toList(growable: false);

    return Scaffold(
      backgroundColor: SoftErpTheme.canvas,
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'CNC Work Orders',
                  style: TextStyle(
                    color: SoftErpTheme.textPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 280,
                  child: TextField(
                    controller: _searchController,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search_rounded, size: 18),
                      hintText: 'Search WO #, Order, Part, Client…',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh queue',
                  onPressed: provider.isLoading ? null : () => provider.loadWorkOrders(),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Machine queue & status filters
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final entry in <String, String>{
                    '': 'All (${provider.workOrders.length})',
                    'queued': 'Queued',
                    'in_progress': 'In Progress',
                    'done': 'Done',
                    'dispatched': 'Dispatched',
                  }.entries)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(entry.value),
                        selected: _statusFilter == entry.key,
                        onSelected: (_) => setState(() => _statusFilter = entry.key),
                      ),
                    ),
                  if (widget.machines.isNotEmpty) ...[
                    const SizedBox(width: 10),
                    ChoiceChip(
                      label: const Text('All Machines'),
                      selected: _machineFilter == null,
                      onSelected: (_) => setState(() => _machineFilter = null),
                    ),
                    const SizedBox(width: 6),
                    for (final m in widget.machines)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          avatar: const Icon(Icons.precision_manufacturing_outlined, size: 14),
                          label: Text(m.name),
                          selected: _machineFilter == m.id,
                          onSelected: (_) => setState(
                            () => _machineFilter = _machineFilter == m.id ? null : m.id,
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),

            Expanded(
              child: provider.isLoading && provider.workOrders.isEmpty
                  ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                  : filtered.isEmpty
                      ? Center(
                          child: Text(
                            'No work orders in this view.\n'
                            'Convert an approved CNC quote into an order to queue jobs here.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: SoftErpTheme.textSecondary,
                              fontSize: 13.5,
                            ),
                          ),
                        )
                      : ListView.separated(
                          itemCount: filtered.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 10),
                          itemBuilder: (context, index) => _WorkOrderCard(
                            wo: filtered[index],
                            machines: widget.machines,
                            isSaving: provider.isSaving,
                            onAssignMachine: (m) => provider.assignMachine(
                              filtered[index].id,
                              machineId: m?.id,
                              machineName: m?.name ?? '',
                            ),
                            onAddOne: () => provider.recordProgress(
                              filtered[index].id,
                              completedDelta: 1,
                            ),
                            onLogCustom: () => _addCustomPieces(filtered[index]),
                            onDispatch: () => _dispatch(filtered[index]),
                            openChallans: widget.openChallansNavigation,
                          ),
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WorkOrderCard extends StatelessWidget {
  const _WorkOrderCard({
    required this.wo,
    required this.machines,
    required this.isSaving,
    required this.onAssignMachine,
    required this.onAddOne,
    required this.onLogCustom,
    required this.onDispatch,
    this.openChallans,
  });

  final WorkOrderRecord wo;
  final List<QuoteMachineOption> machines;
  final bool isSaving;
  final ValueChanged<QuoteMachineOption?> onAssignMachine;
  final VoidCallback onAddOne;
  final VoidCallback onLogCustom;
  final VoidCallback onDispatch;
  final VoidCallback? openChallans;

  @override
  Widget build(BuildContext context) {
    final locked = wo.isDispatched || wo.status == WorkOrderStatus.cancelled;
    final statusColor = switch (wo.status) {
      WorkOrderStatus.queued => const Color(0xFF64748B),
      WorkOrderStatus.inProgress => const Color(0xFF2563EB),
      WorkOrderStatus.paused => const Color(0xFFD97706),
      WorkOrderStatus.done => const Color(0xFF059669),
      WorkOrderStatus.dispatched => const Color(0xFF7C3AED),
      WorkOrderStatus.cancelled => const Color(0xFFDC2626),
    };

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusMd),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                wo.woNo,
                style: TextStyle(
                  color: SoftErpTheme.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: statusColor.withValues(alpha: 0.35)),
                ),
                child: Text(
                  wo.status.label,
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Chip(
                label: Text('Step ${wo.stepSeq} · ${wo.stageName}'),
                visualDensity: VisualDensity.compact,
              ),
              if (wo.orderNo.isNotEmpty)
                Text(
                  'Order ${wo.orderNo}',
                  style: TextStyle(
                    color: SoftErpTheme.textSecondary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              const SizedBox(width: 6),
              Text(
                '${wo.itemName}${wo.clientName.isNotEmpty ? ' • ${wo.clientName}' : ''}',
                style: TextStyle(
                  color: SoftErpTheme.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Progress bar + machine + action buttons
          Wrap(
            spacing: 12,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 210,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      children: [
                        Text(
                          '${wo.completedQty} / ${wo.targetQty} pcs',
                          style: TextStyle(
                            color: SoftErpTheme.textPrimary,
                            fontWeight: FontWeight.w800,
                            fontSize: 13,
                          ),
                        ),
                        if (wo.scrapQty > 0)
                          Text(
                            '(${wo.scrapQty} scrap)',
                            style: TextStyle(
                              color: SoftErpTheme.dangerText,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: wo.progressRatio,
                        minHeight: 7,
                        backgroundColor: SoftErpTheme.sectionSurface,
                        valueColor: AlwaysStoppedAnimation<Color>(statusColor),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                width: 210,
                child: DropdownButtonFormField<int?>(
                  isExpanded: true,
                  initialValue: machines.any((m) => m.id == wo.machineId)
                      ? wo.machineId
                      : null,
                  decoration: const InputDecoration(
                    labelText: 'Machine Queue',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    const DropdownMenuItem<int?>(
                      value: null,
                      child: Text('Unassigned'),
                    ),
                    ...machines.map(
                      (m) => DropdownMenuItem<int?>(
                        value: m.id,
                        child: Text(m.name, overflow: TextOverflow.ellipsis),
                      ),
                    ),
                  ],
                  onChanged: locked || isSaving
                      ? null
                      : (v) => onAssignMachine(
                          machines.where((m) => m.id == v).firstOrNull,
                        ),
                ),
              ),
              if (!locked) ...[
                OutlinedButton.icon(
                  onPressed: isSaving ? null : onAddOne,
                  icon: const Icon(Icons.add_rounded, size: 16),
                  label: const Text('+1 Pc'),
                ),
                OutlinedButton.icon(
                  onPressed: isSaving ? null : onLogCustom,
                  icon: const Icon(Icons.edit_note_rounded, size: 16),
                  label: const Text('Log Qty'),
                ),
                FilledButton.icon(
                  onPressed: isSaving ? null : onDispatch,
                  icon: const Icon(Icons.local_shipping_outlined, size: 16),
                  label: const Text('Dispatch'),
                ),
              ] else if (wo.challanNo.isNotEmpty)
                ActionChip(
                  avatar: const Icon(Icons.local_shipping_outlined, size: 16),
                  label: Text('Challan ${wo.challanNo}'),
                  onPressed: openChallans,
                ),
            ],
          ),
        ],
      ),
    );
  }
}
