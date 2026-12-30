import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/soft_erp_theme.dart';
import '../owner_phone/owner_phone_shell.dart';
import '../owner_phone/owner_tabs.dart';
import '../work_orders/presentation/providers/work_orders_provider.dart';
import '../work_orders/presentation/widgets/cnc_order_part_panel.dart';
import 'manager_order_screen.dart';

/// The manager's phone app (owner's sketch, 2026-12-27; skill
/// cnc-owner-manager §5; Figma Mumbai 23–24): the orders on the floor by
/// client, and an order's nodes down the side with the Update panel beside
/// the node that is now. The manager reports; the PC and the owner's phone
/// see it.
///
/// Shown in place of the usual shell to anyone but a super admin on a
/// phone-sized screen, where the workspace says so
/// (WorkspaceProfile.ownerPhoneApp). The server still refuses a report from
/// someone who may not update orders.
class ManagerPhoneShell extends StatefulWidget {
  const ManagerPhoneShell({
    super.key,
    this.onSignOut,
    this.userName = '',
    this.upload,
    this.fetch,
  });

  final VoidCallback? onSignOut;

  /// Who is signed in, on the menu.
  final String userName;

  /// Where a report's photo is stored, and how it is read back; the
  /// server's own when null.
  final OrderFileUpload? upload;
  final OrderFileFetch? fetch;

  /// Whether this app is shown in place of the usual shell: the workspace
  /// has the phone apps, someone other than a super admin is signed in, and
  /// the screen is a phone's.
  /// [handheld]: an Android or iOS phone or tablet, whatever its size.
  static bool wanted({
    required bool ownerPhoneApp,
    required bool superAdmin,
    required Size size,
    bool handheld = false,
  }) =>
      ownerPhoneApp &&
      !superAdmin &&
      (handheld || OwnerPhoneShell.isPhone(size));

  @override
  State<ManagerPhoneShell> createState() => _ManagerPhoneShellState();
}

class _ManagerPhoneShellState extends State<ManagerPhoneShell> {
  OwnerFilter _filter = OwnerFilter.all;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final jobs = context.read<WorkOrdersProvider>();
      if (jobs.workOrders.isEmpty && !jobs.isLoading) {
        unawaited(jobs.loadWorkOrders());
      }
    });
  }

  void _openOrder(String orderNo) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ManagerOrderScreen(
          orderNo: orderNo,
          upload: widget.upload,
          fetch: widget.fetch,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const ValueKey<String>('manager_phone_shell'),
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
            key: const ValueKey<String>('manager_phone_menu'),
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
      body: OwnerProductionTab(
        filter: _filter,
        onFilter: (filter) => setState(() => _filter = filter),
        onOpen: _openOrder,
        onRefresh: () => context.read<WorkOrdersProvider>().loadWorkOrders(),
        showTimeUp: false,
      ),
    );
  }
}
