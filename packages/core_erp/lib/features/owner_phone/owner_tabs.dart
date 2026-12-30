import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/soft_erp_theme.dart';
import '../work_orders/data/owner_week.dart';
import '../work_orders/data/pipeline_alerts.dart';
import '../work_orders/domain/work_order_models.dart';
import '../work_orders/presentation/providers/work_orders_provider.dart';
import '../work_orders/presentation/widgets/node_report_panel.dart';
import 'owner_order_now.dart';
import 'owner_phone_parts.dart';
import 'owner_phone_shell.dart';

/// Room under a tab's list for the floating tab bar.
const double _underBar = 110;

/// Every part on the floor with how it stands now.
List<(WorkOrderRecord, OwnerOrderNow)> _standing(
  List<WorkOrderRecord> jobs,
  List<PipelineAlert> alerts,
) => [
  for (final job in jobs)
    if (job.status != WorkOrderStatus.cancelled) (job, ownerNowOf(job, alerts)),
];

bool _today(String stamp) {
  final at = DateTime.tryParse(stamp)?.toLocal();
  if (at == null) return false;
  final now = DateTime.now();
  return at.year == now.year && at.month == now.month && at.day == now.day;
}

String _orderOf(WorkOrderRecord job) =>
    job.orderNo.isNotEmpty ? job.orderNo : job.woNo;

// ---------------------------------------------------------------------------
// Today (Figma 13)
// ---------------------------------------------------------------------------

class OwnerTodayTab extends StatelessWidget {
  const OwnerTodayTab({
    super.key,
    required this.week,
    required this.onOpen,
    required this.onShow,
    required this.onRefresh,
  });

  final OwnerWeek? week;
  final ValueChanged<String> onOpen;
  final ValueChanged<OwnerFilter> onShow;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final jobs = context.watch<WorkOrdersProvider>().workOrders;
    final alerts = context.watch<PipelineAlertsProvider>().alerts;
    final all = _standing(jobs, alerts);
    final open = all.where((one) => one.$2.isOpen).toList();
    final late = open
        .where((one) => one.$2.look == OwnerOrderLook.timeUp)
        .toList();
    // Pieces done today at any step, from the lots each order keeps.
    var piecesToday = 0;
    DateTime? lastToday;
    final ordersToday = <String>{};
    for (final (job, _) in all) {
      for (final lot in job.lots?.finished ?? const <LotFinished>[]) {
        if (!_today(lot.occurredAt)) continue;
        piecesToday += lot.pieces;
        ordersToday.add(_orderOf(job));
        final at = DateTime.tryParse(lot.occurredAt)?.toLocal();
        if (at != null && (lastToday == null || at.isAfter(lastToday))) {
          lastToday = at;
        }
      }
    }
    final day = MaterialLocalizations.of(
      context,
    ).formatMediumDate(DateTime.now());
    final said = week?.latest ?? const <OwnerFloorSaid>[];
    final orders = ordersToday.toList()..sort();
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        key: const ValueKey<String>('owner_today'),
        padding: const EdgeInsets.only(bottom: _underBar),
        children: [
          OwnerHeading(
            title: 'Today',
            sub:
                '$day · ${open.length} order${open.length == 1 ? '' : 's'} '
                'in production',
          ),
          // The one thing first (owner, 2026-12-29, Figma R1): what needs
          // him, or that nothing does.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: late.isEmpty
                ? _AllOnTime(open: open.length)
                : _NeedsYou(
                    job: late.first.$1,
                    now: late.first.$2,
                    more: late.length - 1,
                    onOpen: () => onOpen(_orderOf(late.first.$1)),
                    onAll: () => onShow(OwnerFilter.timeUp),
                  ),
          ),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: OwnerCard(
              key: const ValueKey<String>('owner_today_pieces'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Pieces done today, at any step',
                    style: TextStyle(
                      fontSize: 15,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        ownerCount(piecesToday),
                        style: TextStyle(
                          fontSize: 38,
                          fontWeight: FontWeight.w700,
                          color: SoftErpTheme.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'pcs',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w500,
                          color: SoftErpTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  Text(
                    orders.isEmpty
                        ? 'Nothing reported yet today'
                        : [
                            'On ${orders.take(3).join(', ')}'
                                '${orders.length > 3 ? ' and ${orders.length - 3} more' : ''}',
                            if (lastToday != null)
                              'last ${ownerWhen(context, lastToday)}',
                          ].join(' · '),
                    style: TextStyle(
                      fontSize: 15,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const OwnerSectionTitle(title: 'From the floor'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: OwnerCard(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: said.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text(
                        'No reports yet',
                        style: TextStyle(
                          fontSize: 15,
                          color: SoftErpTheme.textSecondary,
                        ),
                      ),
                    )
                  : Column(
                      children: [
                        for (final (i, one) in said.take(5).indexed) ...[
                          if (i > 0)
                            Divider(height: 1, color: SoftErpTheme.border),
                          _FloorRow(
                            said: one,
                            onTap: () => onOpen(one.orderNo),
                          ),
                        ],
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The top of Today when something is past its time: the first such order,
/// big, with one button to open it.
class _NeedsYou extends StatelessWidget {
  const _NeedsYou({
    required this.job,
    required this.now,
    required this.more,
    required this.onOpen,
    required this.onAll,
  });

  final WorkOrderRecord job;
  final OwnerOrderNow now;
  final int more;
  final VoidCallback onOpen;
  final VoidCallback onAll;

  @override
  Widget build(BuildContext context) {
    final order = _orderOf(job);
    final pieces = ownerPiecesOf(job);
    return OwnerCard(
      key: const ValueKey<String>('owner_needs_you'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: SoftErpTheme.dangerText,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  more > 0 ? 'Needs you · ${more + 1} orders' : 'Needs you',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: SoftErpTheme.dangerText,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            [order, job.itemName].where((one) => one.isNotEmpty).join(' · '),
            style: TextStyle(
              fontSize: 25,
              fontWeight: FontWeight.w700,
              color: SoftErpTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            now.line,
            style: TextStyle(fontSize: 16, color: SoftErpTheme.textPrimary),
          ),
          const SizedBox(height: 2),
          Text(
            [
              if (job.clientName.isNotEmpty) job.clientName,
              '${ownerCount(pieces.count)} of ${ownerCount(pieces.of)} pcs'
                  '${pieces.word.isEmpty ? '' : ' ${pieces.word}'}',
            ].join(' · '),
            style: TextStyle(fontSize: 15, color: SoftErpTheme.textSecondary),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            height: 50,
            child: FilledButton(
              key: const ValueKey<String>('owner_needs_you_open'),
              onPressed: onOpen,
              style: FilledButton.styleFrom(
                backgroundColor: SoftErpTheme.accent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: Text(
                'Open $order',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          if (more > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Center(
                child: TextButton(
                  key: const ValueKey<String>('owner_needs_you_all'),
                  onPressed: onAll,
                  child: Text(
                    'See all ${more + 1} late',
                    style: const TextStyle(fontSize: 15),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The top of Today when nothing is past its time.
class _AllOnTime extends StatelessWidget {
  const _AllOnTime({required this.open});

  final int open;

  @override
  Widget build(BuildContext context) {
    return OwnerCard(
      key: const ValueKey<String>('owner_all_on_time'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'All on time',
            style: TextStyle(
              fontSize: 25,
              fontWeight: FontWeight.w700,
              color: SoftErpTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            open == 0
                ? 'Nothing in production'
                : 'Nothing past its time on $open '
                      'order${open == 1 ? '' : 's'}',
            style: TextStyle(fontSize: 15, color: SoftErpTheme.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _FloorRow extends StatelessWidget {
  const _FloorRow({required this.said, required this.onTap});

  final OwnerFloorSaid said;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final log = said.log;
    final at = DateTime.tryParse(log.createdAt)?.toLocal();
    final isNote = log.eventType == 'node_noted';
    final stage = log.note.split(':').first;
    final line = isNote
        ? '$stage: note · ${log.payload['text'] ?? ''}'
        : '$stage · ${nodeReportLine(log.payload)}';
    return InkWell(
      key: ValueKey<String>('owner_floor_${log.id}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            OwnerInitials(name: log.actorName),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    [
                      if (log.actorName.isNotEmpty) log.actorName,
                      if (at != null) ownerWhen(context, at),
                    ].join(' · '),
                    style: TextStyle(
                      fontSize: 14,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                  Text(
                    [
                      said.orderNo,
                      said.itemName,
                    ].where((one) => one.isNotEmpty).join(' · '),
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: SoftErpTheme.textPrimary,
                    ),
                  ),
                  Text(
                    line,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      color: SoftErpTheme.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Production (Figma 14, 22)
// ---------------------------------------------------------------------------

enum OwnerSort {
  client('Client'),
  timeUpFirst('Late first'),
  orderNo('Order number'),
  newest('Newest first');

  const OwnerSort(this.label);
  final String label;
}

class OwnerProductionTab extends StatefulWidget {
  const OwnerProductionTab({
    super.key,
    required this.filter,
    required this.onFilter,
    required this.onOpen,
    required this.onRefresh,
    this.showTimeUp = true,
  });

  final OwnerFilter filter;
  final ValueChanged<OwnerFilter> onFilter;
  final ValueChanged<String> onOpen;
  final Future<void> Function() onRefresh;

  /// The Time up chip and sort. Off on the manager's phone, which gets no
  /// alerts (only the owner does), so it would always say none.
  final bool showTimeUp;

  @override
  State<OwnerProductionTab> createState() => _OwnerProductionTabState();
}

class _OwnerProductionTabState extends State<OwnerProductionTab> {
  // The owner looks for what is late; the manager works client by client
  // (owner, 2026-12-29, Figma R2).
  late OwnerSort _sort = widget.showTimeUp
      ? OwnerSort.timeUpFirst
      : OwnerSort.client;

  bool _shows(WorkOrderRecord job, OwnerOrderNow now) {
    final filter = widget.filter;
    return switch (filter.kind) {
      'timeUp' => now.look == OwnerOrderLook.timeUp,
      'now' => now.look == OwnerOrderLook.now,
      'atMaterial' => now.isOpen && now.atMaterial,
      'doneToday' => now.look == OwnerOrderLook.done && _today(job.updatedAt),
      // A This week bar names a stage or an option ("Traub").
      'at' =>
        now.isOpen &&
            (now.node.toLowerCase() == filter.stage.toLowerCase() ||
                now.line.toLowerCase().contains(filter.stage.toLowerCase())),
      _ => now.isOpen,
    };
  }

  @override
  Widget build(BuildContext context) {
    final jobs = context.watch<WorkOrdersProvider>();
    final alerts = context.watch<PipelineAlertsProvider>().alerts;
    final all = _standing(jobs.workOrders, alerts);
    final open = all.where((one) => one.$2.isOpen).toList();
    final nowCount = open
        .where((one) => one.$2.look == OwnerOrderLook.now)
        .length;
    final shown = all.where((one) => _shows(one.$1, one.$2)).toList();
    final filter = widget.filter;

    final children = <Widget>[
      const OwnerHeading(title: 'Production'),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            PopupMenuButton<OwnerSort>(
              key: const ValueKey<String>('owner_sort'),
              onSelected: (sort) => setState(() => _sort = sort),
              itemBuilder: (_) => [
                for (final sort in OwnerSort.values)
                  if (widget.showTimeUp || sort != OwnerSort.timeUpFirst)
                    PopupMenuItem<OwnerSort>(
                      value: sort,
                      child: Text(
                        sort.label,
                        style: const TextStyle(fontSize: 15),
                      ),
                    ),
              ],
              child: _Pill(
                label: widget.showTimeUp ? _sort.label : 'Sort: ${_sort.label}',
                icon: widget.showTimeUp ? null : Icons.sort_rounded,
                bg: SoftErpTheme.cardSurface,
                ink: SoftErpTheme.textPrimary,
                trailing: Icons.expand_more_rounded,
              ),
            ),
            // One sort only on the owner's phone; the manager keeps Now.
            if (!widget.showTimeUp) ...[
              const SizedBox(width: 8),
              _Pill(
                key: const ValueKey<String>('owner_chip_now'),
                label: 'Now $nowCount',
                bg: SoftErpTheme.accentSoft,
                ink: SoftErpTheme.accentInk,
                on: filter == OwnerFilter.now,
                onTap: () => widget.onFilter(
                  filter == OwnerFilter.now ? OwnerFilter.all : OwnerFilter.now,
                ),
              ),
            ],
          ],
        ),
      ),
      // A tile or a bar picked this filter: on its own line, so it is never
      // scrolled out of sight.
      if (filter != OwnerFilter.all &&
          (widget.showTimeUp || filter != OwnerFilter.now))
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Align(
            alignment: Alignment.centerLeft,
            child: _Pill(
              key: const ValueKey<String>('owner_chip_filter'),
              label: '${filter.label} ${shown.length}',
              bg: SoftErpTheme.warningBg,
              ink: SoftErpTheme.warningText,
              on: true,
              trailing: Icons.close_rounded,
              onTap: () => widget.onFilter(OwnerFilter.all),
            ),
          ),
        ),
      const SizedBox(height: 8),
    ];

    if (jobs.isLoading && jobs.workOrders.isEmpty) {
      children.add(
        const Padding(
          padding: EdgeInsets.all(40),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    } else if (shown.isEmpty) {
      children.add(
        Padding(
          padding: const EdgeInsets.all(16),
          child: OwnerCard(
            child: Text(
              jobs.errorMessage ?? 'No orders here',
              style: TextStyle(fontSize: 15, color: SoftErpTheme.textSecondary),
            ),
          ),
        ),
      );
    } else if (_sort == OwnerSort.client) {
      final byClient = <String, List<(WorkOrderRecord, OwnerOrderNow)>>{};
      for (final one in shown) {
        final client = one.$1.clientName.isEmpty
            ? 'No client'
            : one.$1.clientName;
        byClient.putIfAbsent(client, () => []).add(one);
      }
      final clients = byClient.keys.toList()..sort();
      for (final client in clients) {
        final orders = byClient[client]!;
        final count = orders.map((one) => _orderOf(one.$1)).toSet().length;
        children
          ..add(
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Row(
                children: [
                  OwnerInitials(name: client),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      client,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: SoftErpTheme.textPrimary,
                      ),
                    ),
                  ),
                  Text(
                    count == 1 ? '1 order' : '$count orders',
                    style: TextStyle(
                      fontSize: 14,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          )
          ..addAll(_cards(orders));
      }
    } else {
      final sorted = [...shown];
      switch (_sort) {
        case OwnerSort.timeUpFirst:
          int rank(OwnerOrderNow now) => switch (now.look) {
            OwnerOrderLook.timeUp => 0,
            OwnerOrderLook.now => 1,
            OwnerOrderLook.pick => 2,
            OwnerOrderLook.waiting => 3,
            OwnerOrderLook.done => 4,
          };
          sorted.sort((a, b) => rank(a.$2).compareTo(rank(b.$2)));
        case OwnerSort.orderNo:
          sorted.sort((a, b) => _orderOf(a.$1).compareTo(_orderOf(b.$1)));
        case OwnerSort.newest:
          sorted.sort((a, b) => b.$1.createdAt.compareTo(a.$1.createdAt));
        case OwnerSort.client:
          break;
      }
      children
        ..add(const SizedBox(height: 6))
        ..addAll(_cards(sorted));
    }
    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: ListView(
        key: const ValueKey<String>('owner_production'),
        padding: const EdgeInsets.only(bottom: _underBar),
        children: children,
      ),
    );
  }

  Iterable<Widget> _cards(List<(WorkOrderRecord, OwnerOrderNow)> orders) => [
    for (final (job, now) in orders)
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: OwnerOrderCard(
          job: job,
          now: now,
          onTap: () => widget.onOpen(_orderOf(job)),
        ),
      ),
  ];
}

class _Pill extends StatelessWidget {
  const _Pill({
    super.key,
    required this.label,
    required this.bg,
    required this.ink,
    this.icon,
    this.trailing,
    this.on = false,
    this.onTap,
  });

  final String label;
  final Color bg;
  final Color ink;
  final IconData? icon;
  final IconData? trailing;
  final bool on;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final body = Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(19),
        border: Border.all(
          color: on ? ink : SoftErpTheme.border,
          width: on ? 1.5 : 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18, color: ink),
            const SizedBox(width: 6),
          ],
          Text(label, style: TextStyle(fontSize: 14, color: ink)),
          if (trailing != null) ...[
            const SizedBox(width: 4),
            Icon(trailing, size: 18, color: ink),
          ],
        ],
      ),
    );
    if (onTap == null) return body;
    return InkWell(
      borderRadius: BorderRadius.circular(19),
      onTap: onTap,
      child: body,
    );
  }
}

// ---------------------------------------------------------------------------
// Alerts (Figma 20)
// ---------------------------------------------------------------------------

class OwnerAlertsTab extends StatefulWidget {
  const OwnerAlertsTab({
    super.key,
    required this.onOpen,
    required this.onRefresh,
  });

  final ValueChanged<String> onOpen;
  final Future<void> Function() onRefresh;

  @override
  State<OwnerAlertsTab> createState() => _OwnerAlertsTabState();
}

class _OwnerAlertsTabState extends State<OwnerAlertsTab> {
  PipelineAlertKind? _only;

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<PipelineAlertsProvider>();
    final alerts = provider.alerts;
    final late = alerts
        .where((one) => one.kind == PipelineAlertKind.late)
        .length;
    final done = alerts
        .where((one) => one.kind == PipelineAlertKind.done)
        .length;
    final shown = [
      for (final alert in alerts)
        if (_only == null || alert.kind == _only) alert,
    ]..sort((a, b) => b.raisedAt.compareTo(a.raisedAt));
    Widget chip(String label, PipelineAlertKind? kind) => Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        key: ValueKey<String>('owner_alerts_${kind?.name ?? 'all'}'),
        label: Text(label, style: const TextStyle(fontSize: 14)),
        selected: _only == kind,
        onSelected: (_) => setState(() => _only = kind),
      ),
    );
    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: ListView(
        key: const ValueKey<String>('owner_alerts'),
        padding: const EdgeInsets.only(bottom: _underBar),
        children: [
          const OwnerHeading(title: 'Alerts'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              runSpacing: 8,
              children: [
                chip('All ${alerts.length}', null),
                chip('Time up $late', PipelineAlertKind.late),
                chip('Done $done', PipelineAlertKind.done),
              ],
            ),
          ),
          const SizedBox(height: 10),
          if (shown.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: OwnerCard(
                child: Text(
                  provider.failed ?? 'No alerts',
                  style: TextStyle(
                    fontSize: 15,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              ),
            ),
          for (final alert in shown)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: _AlertCard(
                alert: alert,
                onTap: () => widget.onOpen(alert.order),
                onPutAway: () => provider.dismiss(alert),
              ),
            ),
        ],
      ),
    );
  }
}

class _AlertCard extends StatelessWidget {
  const _AlertCard({
    required this.alert,
    required this.onTap,
    required this.onPutAway,
  });

  final PipelineAlert alert;
  final VoidCallback onTap;
  final VoidCallback onPutAway;

  @override
  Widget build(BuildContext context) {
    final (word, ink, bg, icon) = switch (alert.kind) {
      PipelineAlertKind.late => (
        'Time up',
        SoftErpTheme.dangerText,
        SoftErpTheme.dangerBg,
        Icons.alarm_rounded,
      ),
      PipelineAlertKind.done => (
        'Done',
        SoftErpTheme.successText,
        SoftErpTheme.successBg,
        Icons.check_rounded,
      ),
      PipelineAlertKind.soon => (
        'Soon',
        SoftErpTheme.warningText,
        SoftErpTheme.warningBg,
        Icons.schedule_rounded,
      ),
    };
    final step = alert.machineNames.isEmpty
        ? alert.stepName
        : '${alert.stepName} · ${alert.machineNames}';
    return OwnerCard(
      key: ValueKey<String>('owner_alert_${alert.id}'),
      onTap: onTap,
      padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
            child: Icon(icon, size: 20, color: ink),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$word: ${alert.order} · $step',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    alert.itemName,
                    if (alert.pieces > 0)
                      alert.pieces == 1 ? '1 pc' : '${alert.pieces} pcs',
                    ownerWhen(context, alert.raisedAt),
                  ].where((one) => one.isNotEmpty).join(' · '),
                  style: TextStyle(
                    fontSize: 14,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            key: ValueKey<String>('owner_alert_away_${alert.id}'),
            tooltip: 'Put away',
            onPressed: onPutAway,
            icon: Icon(
              Icons.close_rounded,
              size: 20,
              color: SoftErpTheme.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// This week (Figma 21)
// ---------------------------------------------------------------------------

class OwnerWeekTab extends StatelessWidget {
  const OwnerWeekTab({
    super.key,
    required this.week,
    required this.failed,
    required this.onShow,
    required this.onRefresh,
  });

  final OwnerWeek? week;
  final String? failed;
  final ValueChanged<OwnerFilter> onShow;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final read = week;
    final local = MaterialLocalizations.of(context);
    final sub = read == null
        ? ''
        : '${local.formatShortMonthDay(read.weekStart)} – '
              '${local.formatShortMonthDay(DateTime.now())}';
    final children = <Widget>[OwnerHeading(title: 'This week', sub: sub)];
    if (read == null) {
      children.add(
        Padding(
          padding: const EdgeInsets.all(16),
          child: failed == null
              ? const Center(child: CircularProgressIndicator())
              : OwnerCard(
                  child: Text(
                    failed!,
                    style: TextStyle(
                      fontSize: 15,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                ),
        ),
      );
    } else {
      final longest = read.waits.isEmpty
          ? Duration.zero
          : read.waits.first.average;
      children.addAll([
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: OwnerCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _cardTitle('Where orders wait longest'),
                const SizedBox(height: 6),
                if (read.waits.isEmpty)
                  Text(
                    'Nothing has left a stage this week',
                    style: TextStyle(
                      fontSize: 15,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                for (final (i, wait) in read.waits.indexed)
                  _WaitBar(
                    wait: wait,
                    share: longest.inSeconds == 0
                        ? 0
                        : wait.average.inSeconds / longest.inSeconds,
                    first: i == 0,
                    onTap: () => onShow(OwnerFilter.at(wait.name)),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: OwnerCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(child: _cardTitle('Time up this week')),
                    Text(
                      '${read.timeUpCount}',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: read.timeUpCount > 0
                            ? SoftErpTheme.dangerText
                            : SoftErpTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
                for (final one in read.timeUps)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            one.label,
                            style: TextStyle(
                              fontSize: 15,
                              color: SoftErpTheme.textPrimary,
                            ),
                          ),
                        ),
                        Text(
                          '${one.times}',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: SoftErpTheme.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: OwnerCard(
            child: Row(
              children: [
                _Count(
                  value: read.ordersDone,
                  label: read.ordersDone == 1 ? 'order done' : 'orders done',
                ),
                _Count(
                  value: read.nodesDone,
                  label: read.nodesDone == 1 ? 'node done' : 'nodes done',
                ),
                _Count(
                  value: read.notes,
                  label: read.notes == 1 ? 'note' : 'notes',
                ),
              ],
            ),
          ),
        ),
      ]);
    }
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        key: const ValueKey<String>('owner_week'),
        padding: const EdgeInsets.only(bottom: _underBar),
        children: children,
      ),
    );
  }

  Widget _cardTitle(String title) => Text(
    title,
    style: TextStyle(
      fontSize: 17,
      fontWeight: FontWeight.w600,
      color: SoftErpTheme.textPrimary,
    ),
  );
}

class _WaitBar extends StatelessWidget {
  const _WaitBar({
    required this.wait,
    required this.share,
    required this.first,
    required this.onTap,
  });

  final OwnerWeekWait wait;
  final double share;
  final bool first;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ink = first ? SoftErpTheme.warningText : SoftErpTheme.accent;
    return InkWell(
      key: ValueKey<String>('owner_wait_${wait.name}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    wait.name,
                    style: TextStyle(
                      fontSize: 15,
                      color: SoftErpTheme.textPrimary,
                    ),
                  ),
                ),
                if (wait.ordersNow > 0) ...[
                  Text(
                    '${wait.ordersNow} now',
                    style: TextStyle(
                      fontSize: 13,
                      color: SoftErpTheme.textMuted,
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Text(
                  wait.pieces == 0 ? '—' : ownerSpan(wait.average),
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: first ? ink : SoftErpTheme.textPrimary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: share.clamp(0.03, 1.0),
                minHeight: 8,
                backgroundColor: SoftErpTheme.sectionSurface,
                valueColor: AlwaysStoppedAnimation<Color>(ink),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Count extends StatelessWidget {
  const _Count({required this.value, required this.label});

  final int value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$value',
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w600,
              color: SoftErpTheme.successText,
            ),
          ),
          Text(
            label,
            style: TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
          ),
        ],
      ),
    );
  }
}
