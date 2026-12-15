import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/utils/quantity_shorthand.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/confirm_dialog.dart';
import '../../../../core/widgets/soft_master_data.dart';
import '../../../units/domain/mass.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';
import '../widgets/cnc_job_dialogs.dart';
import '../widgets/job_pipeline.dart';
import '../widgets/order_link.dart';
import '../widgets/scrap_dialog.dart';
import '../widgets/shop_floor_view.dart';

/// Production in a shop that cuts parts from customers' files: the orders
/// taken in, handed out to machines (Shop floor), and every job with what it
/// has made and sent (All jobs).
class WorkOrdersScreen extends StatefulWidget {
  const WorkOrdersScreen({
    super.key,
    this.machines = const <OrderMachine>[],
    this.onDispatched,
    this.openChallansNavigation,
  });

  final List<OrderMachine> machines;
  final VoidCallback? onDispatched;
  final VoidCallback? openChallansNavigation;

  @override
  State<WorkOrdersScreen> createState() => _WorkOrdersScreenState();
}

enum _ProductionView { floor, jobs }

class _WorkOrdersScreenState extends State<WorkOrdersScreen> {
  _ProductionView _view = _ProductionView.floor;
  String _statusFilter = '';

  /// The one order shown, when Production was opened from it.
  String? _onlyOrder;

  @override
  void initState() {
    super.initState();
    final jobs = context.read<WorkOrdersProvider>();
    _onlyOrder = jobs.takeOrderToOpen();
    // An order that has gone out has nothing on the floor: its jobs say so.
    final parts = jobs.workOrders.where((w) => w.orderNo == _onlyOrder);
    if (parts.isNotEmpty && parts.every((w) => w.isClosed)) {
      _view = _ProductionView.jobs;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(context.read<WorkOrdersProvider>().loadWorkOrders());
    });
  }

  void _say(String message, {AppToastKind kind = AppToastKind.info}) =>
      showAppToast(context, message, kind: kind);

  Future<void> _addOne(WorkOrderRecord wo) async {
    final jobs = context.read<WorkOrdersProvider>();
    final after = await jobs.recordProgress(wo.id, completedDelta: 1);
    if (after == null && mounted) {
      _say(
        jobs.errorMessage ?? 'The piece was not recorded.',
        kind: AppToastKind.error,
      );
    }
  }

  Future<void> _dispatch(WorkOrderRecord wo) async {
    final jobs = context.read<WorkOrdersProvider>();
    final qty = wo.completedQty > 0 ? wo.completedQty : wo.targetQty;
    // Dispatching closes the job, whatever its machines still hold.
    if (wo.remainingQty > 0) {
      final sure = await showConfirmDialog(
        context,
        title: 'Dispatch ${wo.itemName} now?',
        message: wo.completedQty == 0
            ? 'No pieces are recorded as made. The challan will say all '
                  '${piecesLabel(qty)}, and the job closes.'
            : 'Only ${formatIndianNumber(qty)} of ${piecesLabel(wo.targetQty)} '
                  'are made. The challan will say ${piecesLabel(qty)}, and the '
                  'job closes: the other ${formatIndianNumber(wo.remainingQty)} '
                  'cannot be made on it.',
        confirmLabel: 'Dispatch ${formatIndianNumber(qty)}',
        destructive: false,
      );
      if (!sure || !mounted) return;
    }
    final res = await jobs.dispatchWorkOrder(wo.id, quantity: qty);
    if (!mounted) return;
    if (res == null) {
      _say(
        jobs.errorMessage ?? 'The part was not dispatched.',
        kind: AppToastKind.error,
      );
      return;
    }
    widget.onDispatched?.call();
    _say(
      res.challanNo.isNotEmpty
          ? 'Dispatched on challan ${res.challanNo}.'
          : 'Dispatched ${wo.woNo}.',
      kind: AppToastKind.success,
    );
  }

  static Map<int, int> _scrapByMachine(List<WorkOrderRecord> jobs) {
    final total = <int, int>{};
    for (final job in jobs) {
      for (final one in job.scrap) {
        final id = one.machineId;
        if (id != null) total[id] = (total[id] ?? 0) + one.weightMg;
      }
    }
    return total;
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<WorkOrdersProvider>();
    final needle = provider.searchQuery.trim().toLowerCase();
    final only = _onlyOrder;
    final found = provider.workOrders
        .where((w) {
          if (only != null && w.orderNo != only) return false;
          if (needle.isEmpty) return true;
          return [
            w.woNo,
            w.orderNo,
            w.itemName,
            w.clientName,
            w.machineName,
          ].any((text) => text.toLowerCase().contains(needle));
        })
        .toList(growable: false);

    final Widget body;
    if (provider.isLoading && provider.workOrders.isEmpty) {
      body = const Center(child: CircularProgressIndicator(strokeWidth: 2));
    } else if (provider.workOrders.isEmpty) {
      body = Center(
        child: Text(
          provider.errorMessage == null
              ? 'Nothing to make yet.\nAn order taken in on the Orders '
                    'screen comes here, to be handed out to the machines.'
              : 'The jobs could not be read.\n${provider.errorMessage}',
          textAlign: TextAlign.center,
          style: ShopFloorView.soft.copyWith(fontSize: 15),
        ),
      );
    } else {
      body = switch (_view) {
        _ProductionView.floor => ShopFloorView(
          key: const ValueKey<String>('production_floor'),
          parts: found,
          machines: widget.machines,
          scrapMg: _scrapByMachine(provider.workOrders),
        ),
        _ProductionView.jobs => _jobs(found, saving: provider.isSaving),
      };
    }

    return Scaffold(
      backgroundColor: SoftErpTheme.canvas,
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                SoftSegmentedFilter<_ProductionView>(
                  key: const ValueKey<String>('production_view'),
                  options: const [
                    SoftSegmentOption(
                      value: _ProductionView.floor,
                      label: 'Shop floor',
                    ),
                    SoftSegmentOption(
                      value: _ProductionView.jobs,
                      label: 'All jobs',
                    ),
                  ],
                  selected: _view,
                  onChanged: (to) => setState(() => _view = to),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: only == null
                        ? null
                        : InputChip(
                            key: const ValueKey<String>(
                              'production_only_order',
                            ),
                            label: Text(
                              'Only $only',
                              style: const TextStyle(fontSize: 14),
                            ),
                            deleteButtonTooltipMessage: 'Show every order',
                            onDeleted: () => setState(() => _onlyOrder = null),
                          ),
                  ),
                ),
                IconButton(
                  tooltip: 'Read again',
                  onPressed: provider.isLoading
                      ? null
                      : () => provider.loadWorkOrders(),
                  color: SoftErpTheme.textSecondary,
                  icon: const Icon(Icons.refresh_rounded, size: 22),
                ),
                const SizedBox(width: 8),
                AppButton(
                  key: const ValueKey<String>('production_add_scrap'),
                  label: 'Add scrap',
                  icon: Icons.add_rounded,
                  dense: true,
                  onPressed: provider.workOrders.isEmpty
                      ? null
                      : () => showScrapDialog(
                          context,
                          machines: widget.machines,
                          part: only == null ? null : found.firstOrNull,
                        ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }

  Widget _jobs(List<WorkOrderRecord> found, {required bool saving}) {
    final shown = _statusFilter.isEmpty
        ? found
        : found.where((w) => w.status.apiValue == _statusFilter).toList();
    return Column(
      key: const ValueKey<String>('production_jobs'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (value, label) in <(String, String)>[
              ('', 'All (${found.length})'),
              ('queued', 'Queued'),
              ('in_progress', 'In progress'),
              ('done', 'All made'),
              ('dispatched', 'Dispatched'),
            ])
              ChoiceChip(
                label: Text(label, style: const TextStyle(fontSize: 14)),
                selected: _statusFilter == value,
                onSelected: (_) => setState(() => _statusFilter = value),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Expanded(
          child: shown.isEmpty
              ? Center(child: Text('No jobs here.', style: ShopFloorView.soft))
              : ListView.separated(
                  itemCount: shown.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final wo = shown[index];
                    return _JobCard(
                      key: ValueKey<String>('job_${wo.id}'),
                      wo: wo,
                      isSaving: saving,
                      onHandOut: () => showHandOutDialog(
                        context,
                        part: wo,
                        machines: widget.machines,
                      ),
                      onAddOne: () => _addOne(wo),
                      onLog: () => showLogPiecesDialog(context, part: wo),
                      onScrap: () => showScrapDialog(
                        context,
                        machines: widget.machines,
                        part: wo,
                      ),
                      onDispatch: () => _dispatch(wo),
                      openChallans: widget.openChallansNavigation,
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _JobCard extends StatelessWidget {
  const _JobCard({
    super.key,
    required this.wo,
    required this.isSaving,
    required this.onHandOut,
    required this.onAddOne,
    required this.onLog,
    required this.onScrap,
    required this.onDispatch,
    this.openChallans,
  });

  final WorkOrderRecord wo;
  final bool isSaving;
  final VoidCallback onHandOut;
  final VoidCallback onAddOne;
  final VoidCallback onLog;
  final VoidCallback onScrap;
  final VoidCallback onDispatch;
  final VoidCallback? openChallans;

  static const TextStyle _button = TextStyle(fontSize: 14);

  @override
  Widget build(BuildContext context) {
    final statusColor = switch (wo.status) {
      WorkOrderStatus.queued => SoftErpTheme.textSecondary,
      WorkOrderStatus.inProgress => SoftErpTheme.infoText,
      WorkOrderStatus.paused => SoftErpTheme.warningText,
      WorkOrderStatus.done => SoftErpTheme.successText,
      WorkOrderStatus.dispatched => SoftErpTheme.accentInk,
      WorkOrderStatus.cancelled => SoftErpTheme.dangerText,
    };
    final left = wo.leftToHandOut;
    final shared = wo.machines.length > 1;
    final scrap = OutlinedButton(
      key: ValueKey<String>('job_scrap_${wo.id}'),
      onPressed: isSaving ? null : onScrap,
      child: const Text('Add scrap', style: _button),
    );
    final one = OutlinedButton(
      onPressed: isSaving || shared ? null : onAddOne,
      child: const Text('+1 made', style: _button),
    );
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
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      wo.itemName,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: SoftErpTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        if (wo.orderNo.isNotEmpty) wo.orderNo,
                        if (wo.clientName.isNotEmpty) wo.clientName,
                        wo.woNo,
                        if (wo.stepSeq > 1) 'step ${wo.stepSeq}',
                      ].join(' · '),
                      style: ShopFloorView.soft,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Text(
                wo.status.label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: statusColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          JobPipelineView(job: wo),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: wo.progressRatio,
              minHeight: 8,
              backgroundColor: SoftErpTheme.sectionSurface,
              valueColor: AlwaysStoppedAnimation<Color>(statusColor),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            [
              '${formatIndianNumber(wo.completedQty)} of '
                  '${piecesLabel(wo.targetQty)} made',
              if (wo.scrapQty > 0)
                '${formatIndianNumber(wo.scrapQty)} rejected',
              if (wo.scrapMg > 0) '${kilogramsText(wo.scrapMg)} scrap',
            ].join(' · '),
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: SoftErpTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            [
              for (final m in wo.machines)
                '${m.machineName}: ${formatIndianNumber(m.completedQty)} of '
                    '${formatIndianNumber(m.quantity)}',
              if (!wo.isClosed && left > 0)
                '${formatIndianNumber(left)} not handed out',
            ].join('   '),
            style: ShopFloorView.soft,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OrderLink(
                key: ValueKey<String>('job_order_${wo.id}'),
                part: wo,
                outlined: true,
              ),
              if (!wo.isClosed) ...[
                Tooltip(
                  message: left > 0
                      ? ''
                      : 'Every piece is with a machine or made.',
                  child: OutlinedButton(
                    key: ValueKey<String>('job_hand_out_${wo.id}'),
                    onPressed: isSaving || left == 0 ? null : onHandOut,
                    child: const Text('Hand out', style: _button),
                  ),
                ),
                shared
                    ? Tooltip(
                        message:
                            'Shared between '
                            '${wo.machines.map((m) => m.machineName).join(' and ')}: '
                            'use Record pieces and say which machine.',
                        child: one,
                      )
                    : one,
                OutlinedButton(
                  key: ValueKey<String>('job_log_${wo.id}'),
                  onPressed: isSaving ? null : onLog,
                  child: const Text('Record pieces', style: _button),
                ),
                scrap,
                FilledButton(
                  key: ValueKey<String>('job_dispatch_${wo.id}'),
                  onPressed: isSaving ? null : onDispatch,
                  child: const Text('Dispatch', style: _button),
                ),
              ] else ...[
                scrap,
                if (wo.challanNo.isNotEmpty) ActionChip(
                  avatar: const Icon(Icons.local_shipping_outlined, size: 18),
                  label: Text('Challan ${wo.challanNo}', style: _button),
                  onPressed: openChallans,
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
