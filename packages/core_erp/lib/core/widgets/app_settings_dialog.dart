import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:core_erp/core/widgets/app_toast.dart';
import 'package:core_erp/app/preferences/preferences_provider.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';
import 'package:core_erp/features/auth/presentation/providers/auth_provider.dart';
import 'package:core_erp/features/clients/presentation/providers/clients_provider.dart';
import 'package:core_erp/features/delivery_challans/presentation/providers/delivery_challan_provider.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'package:core_erp/features/inventory/presentation/providers/inventory_provider.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:core_erp/features/orders/presentation/providers/orders_provider.dart';
import 'package:core_erp/features/units/presentation/providers/units_provider.dart';
import 'package:core_erp/features/vendors/presentation/providers/vendors_provider.dart';

class AppSettingsDialog extends StatefulWidget {
  const AppSettingsDialog();

  @override
  State<AppSettingsDialog> createState() => AppSettingsDialogState();
}

class AppSettingsDialogState extends State<AppSettingsDialog> {
  bool _isResetting = false;

  Future<void> _handleClear() async {
    setState(() {
      _isResetting = true;
    });
    final auth = context.read<AuthProvider>();
    final success = await auth.clearBackendDatabase();
    if (!mounted) {
      return;
    }
    if (!success) {
      setState(() {
        _isResetting = false;
      });
      showAppSnack(
        SnackBar(
          content: Text(
            auth.errorMessage ?? 'Failed to clear backend database.',
          ),
        ),
      );
      return;
    }

    await Future.wait<void>(<Future<void>>[
      context.read<GroupsProvider>().refresh(),
      context.read<UnitsProvider>().refresh(),
      context.read<ClientsProvider>().refresh(),
      context.read<VendorsProvider>().refresh(),
      context.read<ItemsProvider>().refresh(),
      context.read<OrdersProvider>().refresh(),
      context.read<InventoryProvider>().refresh(),
      context.read<DeliveryChallanProvider>().refresh(),
    ]);

    if (!mounted) {
      return;
    }
    setState(() {
      _isResetting = false;
    });
    showAppSnack(
      const SnackBar(content: Text('Backend database cleared successfully.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: SoftErpTheme.cardSurface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 22, 24, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Settings & Preferences',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: SoftErpTheme.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'Clear operational data. Users, sessions, permissions, and track data stay intact.',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: SoftErpTheme.textSecondary,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 20),
                Consumer<PreferencesProvider>(
                  builder: (context, preferences, _) {
                    return Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: SoftErpTheme.cardSurfaceAlt,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: SoftErpTheme.border),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            value: preferences.maintainStocks,
                            onChanged: preferences.toggleMaintainStocks,
                            title: Text(
                              'Maintain Stocks',
                              style: TextStyle(
                                color: SoftErpTheme.textPrimary,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            subtitle: Text(
                              'Turn off for typewriter challans that print documents without touching inventory.',
                              style: TextStyle(
                                color: SoftErpTheme.textSecondary,
                              ),
                            ),
                          ),
                          const Divider(height: 24),
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            value: preferences.enableTrading,
                            onChanged: preferences.toggleTrading,
                            title: Text(
                              'Trading Mode',
                              style: TextStyle(
                                color: SoftErpTheme.textPrimary,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            subtitle: Text(
                              'Enable direct buy/sell flow and standard retail/wholesale inventory stock.',
                              style: TextStyle(
                                color: SoftErpTheme.textSecondary,
                              ),
                            ),
                          ),

                          const Divider(height: 24),
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            value: preferences.enableManufacturing,
                            onChanged: preferences.toggleManufacturing,
                            title: Text(
                              'Manufacturing Mode',
                              style: TextStyle(
                                color: SoftErpTheme.textPrimary,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            subtitle: Text(
                              'Enable linkage to production runs, tracking raw material vs. finished goods.',
                              style: TextStyle(
                                color: SoftErpTheme.textSecondary,
                              ),
                            ),
                          ),
                          const Divider(height: 24),
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            value: preferences.enableServiceMode,
                            onChanged: preferences.toggleServiceMode,
                            title: Text(
                              'Service (Job Work) Mode',
                              style: TextStyle(
                                color: SoftErpTheme.textPrimary,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            subtitle: Text(
                              'Enable customer-owned stock receipt (Inward), printing/processing, and return.',
                              style: TextStyle(
                                color: SoftErpTheme.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: _isResetting
                          ? null
                          : () => Navigator.of(context).pop(),
                      child: const Text('Close'),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton(
                      onPressed: _isResetting ? null : _handleClear,
                      child: _isResetting
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Clear DB (Empty)'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
