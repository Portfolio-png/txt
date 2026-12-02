import 'package:core_erp/core/sync/replica_session.dart';
import 'package:core_erp/features/clients/presentation/providers/clients_provider.dart';
import 'package:core_erp/features/clients/presentation/providers/sub_contractors_provider.dart';
import 'package:core_erp/features/delivery_challans/presentation/providers/delivery_challan_provider.dart';
import 'package:core_erp/features/departments/presentation/providers/departments_provider.dart';
import 'package:core_erp/features/die_makers/presentation/providers/die_makers_provider.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'package:core_erp/features/inventory/presentation/providers/inventory_provider.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:core_erp/features/items/presentation/providers/sheet_properties_provider.dart';
import 'package:core_erp/features/orders/presentation/providers/orders_provider.dart';
import 'package:core_erp/features/units/presentation/providers/units_provider.dart';
import 'package:core_erp/features/vendors/presentation/providers/vendors_provider.dart';
import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../../features/dies/presentation/providers/die_provider.dart';
import '../../features/machines/presentation/providers/machine_provider.dart';

/// Re-reads every master and list the forms' dropdowns are built from.
///
/// After a wipe (Clear Data, a demo reload, a wipe made on another computer)
/// each provider still holds the list it loaded before, and the replica it
/// reads from held the deleted rows too — so every dropdown kept offering dies,
/// machines, clients and makers that no longer existed (owner, 2026-12-02).
///
/// [catchUpFirst] brings the replica up to date before anything re-reads it.
/// The wipe leaves a hole in the server's changelog, and the catch-up takes a
/// fresh copy when it finds one; a provider refreshing before that would read
/// the old copy straight back.
///
/// One provider failing does not stop the rest: a screen left stale is the bug
/// this exists to fix.
Future<void> refreshWorkspace(
  BuildContext context, {
  bool catchUpFirst = true,
}) async {
  // Read every provider before the first await: the context may be gone after.
  final refreshes = <Future<void> Function()>[
    context.read<GroupsProvider>().refresh,
    context.read<UnitsProvider>().refresh,
    context.read<ClientsProvider>().refresh,
    context.read<SubContractorsProvider>().loadAll,
    context.read<VendorsProvider>().refresh,
    context.read<ItemsProvider>().refresh,
    context.read<SheetPropertiesProvider>().refresh,
    context.read<OrdersProvider>().refresh,
    context.read<InventoryProvider>().refresh,
    context.read<DeliveryChallanProvider>().refresh,
    context.read<DiesProvider>().refresh,
    context.read<MachinesProvider>().refresh,
    context.read<DieMakersProvider>().refresh,
    context.read<DepartmentsProvider>().load,
  ];
  if (catchUpFirst) {
    await ReplicaSession.instance.service?.catchUp();
  }
  await Future.wait<void>([
    for (final refresh in refreshes)
      refresh().catchError((Object error) {
        debugPrint('Workspace refresh: $error');
      }),
  ]);
}
