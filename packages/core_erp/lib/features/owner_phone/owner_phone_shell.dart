import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/soft_erp_theme.dart';
import '../work_orders/data/owner_week.dart';
import '../work_orders/data/pipeline_alerts.dart';
import '../work_orders/presentation/providers/work_orders_provider.dart';
import 'owner_order_screen.dart';
import 'owner_tabs.dart';

/// The owner's own phone app (owner, 2026-12-26; skill cnc-owner-manager
/// §0.5; Figma Mumbai, "Owner phone app · Scenario 1–3"): Today, Production,
/// Alerts and This week as bottom tabs. It reads what is in production, gets
/// the alerts and leaves notes; it makes no other entry. Shown in place of
/// the usual shell to a super admin on a phone-sized screen, where the
/// workspace says so (WorkspaceProfile.ownerPhoneApp).
class OwnerPhoneShell extends StatefulWidget {
  const OwnerPhoneShell({
    super.key,
    this.pendingOrder,
    this.onStarted,
    this.onSignOut,
    this.userName = '',
  });

  /// An order a tapped phone notification asked for; opened, then cleared.
  final ValueNotifier<String?>? pendingOrder;

  /// Called once the shell is up: the host sets up the phone's alerts.
  final VoidCallback? onStarted;

  final VoidCallback? onSignOut;

  /// Who is signed in, on the menu.
  final String userName;

  /// Narrower than this on its shortest side, a screen is a phone.
  static const double phoneSide = 600;

  /// Whether [size] is a phone's.
  static bool isPhone(Size size) => size.shortestSide < phoneSide;

  /// Whether this app is shown in place of the usual shell: the workspace
  /// has it, a super admin is signed in, and the screen is a phone's.
  /// [handheld] is an Android or iOS device, phone or tablet: entries are
  /// made on the PC, so a tablet gets this app too whatever its size.
  static bool wanted({
    required bool ownerPhoneApp,
    required bool superAdmin,
    required Size size,
    bool handheld = false,
  }) => ownerPhoneApp && superAdmin && (handheld || isPhone(size));

  @override
  State<OwnerPhoneShell> createState() => _OwnerPhoneShellState();
}

class _OwnerPhoneShellState extends State<OwnerPhoneShell> {
  int _tab = 0;
  OwnerFilter _filter = OwnerFilter.all;
  OwnerWeek? _week;
  String? _weekFailed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final jobs = context.read<WorkOrdersProvider>();
      if (jobs.workOrders.isEmpty && !jobs.isLoading) {
        unawaited(jobs.loadWorkOrders());
      }
      context.read<PipelineAlertsProvider>().start();
      unawaited(_loadWeek());
      widget.onStarted?.call();
      _openPending();
    });
    widget.pendingOrder?.addListener(_openPending);
  }

  @override
  void dispose() {
    widget.pendingOrder?.removeListener(_openPending);
    super.dispose();
  }

  void _openPending() {
    final pending = widget.pendingOrder;
    final order = pending?.value;
    if (order == null || !mounted) return;
    pending!.value = null;
    _openOrder(order);
  }

  Future<void> _loadWeek() async {
    try {
      final read = await context.read<PipelineAlertsProvider>().service.week();
      if (!mounted) return;
      setState(() {
        _week = read;
        _weekFailed = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _weekFailed = '$error'.replaceFirst('Bad state: ', ''));
    }
  }

  Future<void> _refresh() async {
    await Future.wait<void>([
      context.read<WorkOrdersProvider>().loadWorkOrders(),
      context.read<PipelineAlertsProvider>().refresh(),
      _loadWeek(),
    ]);
  }

  void _openOrder(String orderNo) {
    final navigator = Navigator.of(context);
    navigator.popUntil((route) => route.isFirst);
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => OwnerOrderScreen(orderNo: orderNo),
      ),
    );
  }

  void _show(int tab, {OwnerFilter? filter}) {
    setState(() {
      _tab = tab;
      if (filter != null) _filter = filter;
    });
    if (tab == 0 || tab == 3) unawaited(_loadWeek());
  }

  @override
  Widget build(BuildContext context) {
    final alerts = context.watch<PipelineAlertsProvider>().alerts;
    final tabs = <Widget>[
      OwnerTodayTab(
        week: _week,
        onOpen: _openOrder,
        onShow: (filter) => _show(1, filter: filter),
        onRefresh: _refresh,
      ),
      OwnerProductionTab(
        filter: _filter,
        onFilter: (filter) => setState(() => _filter = filter),
        onOpen: _openOrder,
        onRefresh: _refresh,
      ),
      OwnerAlertsTab(onOpen: _openOrder, onRefresh: _refresh),
      OwnerWeekTab(
        week: _week,
        failed: _weekFailed,
        onShow: (filter) => _show(1, filter: filter),
        onRefresh: _refresh,
      ),
    ];
    return Scaffold(
      key: const ValueKey<String>('owner_phone_shell'),
      backgroundColor: SoftErpTheme.canvas,
      appBar: AppBar(
        backgroundColor: SoftErpTheme.shellSurface,
        surfaceTintColor: Colors.transparent,
        title: const Text(
          'Linesight',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w500),
        ),
        actions: [
          PopupMenuButton<String>(
            key: const ValueKey<String>('owner_phone_menu'),
            icon: const Icon(Icons.account_circle_outlined),
            onSelected: (what) {
              if (what == 'out') widget.onSignOut?.call();
            },
            itemBuilder: (_) => [
              if (widget.userName.isNotEmpty)
                PopupMenuItem<String>(
                  enabled: false,
                  child: Text(
                    widget.userName,
                    style: const TextStyle(fontSize: 15),
                  ),
                ),
              const PopupMenuItem<String>(
                value: 'out',
                child: Text('Sign out', style: TextStyle(fontSize: 15)),
              ),
            ],
          ),
        ],
      ),
      body: Stack(
        children: [
          IndexedStack(index: _tab, children: tabs),
          Positioned(
            left: 16,
            right: 16,
            bottom: 14,
            child: SafeArea(
              top: false,
              child: OwnerTabBar(
                selected: _tab,
                alerts: alerts.length,
                onSelect: (tab) => _show(tab),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The floating pill of four tabs (Figma "Owner tab bar (phone)").
class OwnerTabBar extends StatelessWidget {
  const OwnerTabBar({
    super.key,
    required this.selected,
    required this.alerts,
    required this.onSelect,
  });

  final int selected;
  final int alerts;
  final ValueChanged<int> onSelect;

  static const List<(String, IconData)> tabs = <(String, IconData)>[
    ('Today', Icons.home_rounded),
    ('Production', Icons.precision_manufacturing_outlined),
    ('Alerts', Icons.notifications_rounded),
    ('This week', Icons.bar_chart_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 72,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(36),
        border: Border.all(color: SoftErpTheme.border),
        boxShadow: const [
          BoxShadow(
            color: Color(0x1A1F2540),
            blurRadius: 18,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        children: [
          for (final (i, (label, icon)) in tabs.indexed)
            Expanded(
              child: InkWell(
                key: ValueKey<String>('owner_tab_$i'),
                borderRadius: BorderRadius.circular(28),
                onTap: () => onSelect(i),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Container(
                          width: 58,
                          height: 30,
                          decoration: BoxDecoration(
                            color: i == selected
                                ? SoftErpTheme.accentSoft
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(15),
                          ),
                          child: Icon(
                            icon,
                            size: 22,
                            color: i == selected
                                ? SoftErpTheme.accent
                                : SoftErpTheme.textSecondary,
                          ),
                        ),
                        if (i == 2 && alerts > 0)
                          Positioned(
                            right: 6,
                            top: -4,
                            child: Container(
                              key: const ValueKey<String>('owner_tab_badge'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: SoftErpTheme.dangerText,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                alerts > 99 ? '99+' : '$alerts',
                                style: const TextStyle(
                                  fontSize: 13,
                                  height: 1.2,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: i == selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: i == selected
                              ? SoftErpTheme.accent
                              : SoftErpTheme.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Which orders Production shows (a Today tile or a This week bar picks it).
@immutable
class OwnerFilter {
  const OwnerFilter._(this.kind, [this.stage = '']);

  static const OwnerFilter all = OwnerFilter._('all');
  static const OwnerFilter timeUp = OwnerFilter._('timeUp');
  static const OwnerFilter now = OwnerFilter._('now');
  static const OwnerFilter atMaterial = OwnerFilter._('atMaterial');
  static const OwnerFilter doneToday = OwnerFilter._('doneToday');

  /// Orders whose pieces are at a stage named [name] now.
  factory OwnerFilter.at(String name) => OwnerFilter._('at', name);

  final String kind;
  final String stage;

  /// "Time up", "At material", "At Turning".
  String get label => switch (kind) {
    'timeUp' => 'Time up',
    'now' => 'Now',
    'atMaterial' => 'At material',
    'doneToday' => 'Done today',
    'at' => 'At $stage',
    _ => 'All',
  };

  @override
  bool operator ==(Object other) =>
      other is OwnerFilter && other.kind == kind && other.stage == stage;

  @override
  int get hashCode => Object.hash(kind, stage);
}
