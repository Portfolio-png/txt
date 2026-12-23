import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:core_erp/core/services/app_performance.dart';
import 'package:core_erp/core/services/config_service.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';
import 'package:core_erp/core/widgets/app_button.dart';
import 'package:core_erp/core/widgets/soft_primitives.dart';
import 'package:core_erp/features/auth/domain/auth_user.dart';
import 'package:core_erp/features/auth/presentation/providers/auth_provider.dart';
import 'package:core_erp/features/clients/presentation/providers/clients_provider.dart';
import 'package:core_erp/features/search/domain/search_result.dart';
import 'package:core_erp/features/vendors/presentation/providers/vendors_provider.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'package:core_erp/features/inventory/presentation/providers/inventory_provider.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:core_erp/features/orders/presentation/providers/orders_provider.dart';
import 'package:core_erp/features/materials/presentation/providers/materials_provider.dart';
import 'package:core_erp/features/units/presentation/providers/units_provider.dart';
import 'package:core_erp/features/delivery_challans/presentation/widgets/company_profile_dialog.dart';
import 'package:core_erp/features/auth/presentation/widgets/my_account_dialog.dart';
import 'package:core_erp/features/search/presentation/providers/search_provider.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/features/work_orders/data/pipeline_alerts.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/cnc_order_parts_view.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/pipeline_alerts_bell.dart';
import '../../core/services/desktop_alerts.dart';
import '../../core/services/phone_alerts.dart';
import '../../features/machines/presentation/providers/machine_provider.dart';
import '../../features/dies/presentation/providers/die_provider.dart';
import 'navigation_provider.dart';

enum ShellTopStripSearchLayoutMode { centered, leading, expanded }

enum ShellTopStripActionStyle { button, chip, toggle }

class ShellTopStripSearchConfig {
  const ShellTopStripSearchConfig({
    required this.placeholder,
    required this.initialValue,
    required this.onChanged,
    this.layoutMode = ShellTopStripSearchLayoutMode.centered,
    this.maxWidth = 420,
  });

  final String placeholder;
  final String initialValue;
  final ValueChanged<String> onChanged;
  final ShellTopStripSearchLayoutMode layoutMode;
  final double maxWidth;
}

class ShellTopStripAction {
  const ShellTopStripAction({
    required this.label,
    required this.onPressed,
    this.icon,
    this.style = ShellTopStripActionStyle.button,
    this.isSelected = false,
    this.isPrimary = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final ShellTopStripActionStyle style;
  final bool isSelected;
  final bool isPrimary;
}

class ShellTopStripConfig {
  const ShellTopStripConfig({
    this.title,
    this.leadingBuilder,
    this.search,
    this.actions = const <ShellTopStripAction>[],
  });

  final String? title;
  final WidgetBuilder? leadingBuilder;
  final ShellTopStripSearchConfig? search;
  final List<ShellTopStripAction> actions;
}

ShellTopStripConfig resolveTopStrip(String selectedKey, BuildContext context) {
  switch (selectedKey) {
    case 'quotes':
      return const ShellTopStripConfig(title: 'CNC Quotes');
    case 'work_orders':
      final provider = context.watch<WorkOrdersProvider>();
      return ShellTopStripConfig(
        search: ShellTopStripSearchConfig(
          placeholder: 'Search orders, parts, clients, or machines',
          initialValue: provider.searchQuery,
          onChanged: provider.setSearchQuery,
        ),
      );
    case 'orders':
      final provider = context.watch<OrdersProvider>();
      return ShellTopStripConfig(
        search: ShellTopStripSearchConfig(
          placeholder: 'Search orders, clients, PO, items, or status',
          initialValue: provider.searchQuery,
          onChanged: provider.setSearchQuery,
        ),
      );
    case 'configurator_clients':
      final provider = context.watch<ClientsProvider>();
      return ShellTopStripConfig(
        search: ShellTopStripSearchConfig(
          placeholder: 'Search clients, people, phone, GST, or address',
          initialValue: provider.searchQuery,
          onChanged: provider.setSearchQuery,
        ),
      );
    case 'configurator_items':
      final provider = context.watch<ItemsProvider>();
      return ShellTopStripConfig(
        search: ShellTopStripSearchConfig(
          placeholder: 'Search items, properties, values, or leaf paths',
          initialValue: provider.searchQuery,
          onChanged: provider.setSearchQuery,
        ),
      );
    case 'configurator_groups':
      final provider = context.watch<GroupsProvider>();
      return ShellTopStripConfig(
        search: ShellTopStripSearchConfig(
          placeholder: 'Search groups or parent groups',
          initialValue: provider.searchQuery,
          onChanged: provider.setSearchQuery,
        ),
      );
    case 'configurator_sets':
      final provider = context.watch<InventoryProvider>();
      return ShellTopStripConfig(
        search: ShellTopStripSearchConfig(
          // Searching inside a set is the point: the question people arrive
          // with is which set holds a part, not what the set is called.
          placeholder: 'Search sets or the items in them',
          initialValue: provider.setsQuery,
          onChanged: provider.setSetsQuery,
        ),
      );
    case 'configurator_units':
      final provider = context.watch<UnitsProvider>();
      return ShellTopStripConfig(
        search: ShellTopStripSearchConfig(
          placeholder: 'Search units or symbols',
          initialValue: provider.searchQuery,
          onChanged: provider.setSearchQuery,
        ),
      );
    case 'configurator_materials':
      final materialsProvider = context.watch<MaterialsProvider>();
      return ShellTopStripConfig(
        search: ShellTopStripSearchConfig(
          placeholder: 'Search alloys by name, category or note',
          initialValue: materialsProvider.searchQuery,
          onChanged: materialsProvider.setSearchQuery,
        ),
      );
    case 'configurator_machines':
      final machinesProvider = context.watch<MachinesProvider>();
      return ShellTopStripConfig(
        search: ShellTopStripSearchConfig(
          placeholder: 'Search machines by name, model, asset ID or group',
          initialValue: machinesProvider.searchQuery,
          onChanged: machinesProvider.setSearchQuery,
        ),
      );
    case 'configurator_dies':
      final diesProvider = context.watch<DiesProvider>();
      return ShellTopStripConfig(
        search: ShellTopStripSearchConfig(
          placeholder: 'Search dies by tool code or produced parts',
          initialValue: diesProvider.searchQuery,
          onChanged: diesProvider.setSearchQuery,
        ),
      );
    case 'inventory':
      final provider = context.watch<InventoryProvider>();
      return ShellTopStripConfig(
        search: ShellTopStripSearchConfig(
          placeholder: 'Search groups, items, barcode, supplier, or notes',
          initialValue: provider.searchQuery,
          onChanged: provider.setSearchQuery,
        ),
        actions: [
          ShellTopStripAction(
            label: 'Open Scan',
            icon: Icons.qr_code_scanner_outlined,
            onPressed: () {
              context.read<NavigationProvider>().select('inventory_scan');
            },
          ),
        ],
      );
    case 'inventory_scan':
      return const ShellTopStripConfig(title: 'Material Scan');
    case 'delivery_challans':
      return const ShellTopStripConfig(title: 'Challans');
    case 'challan_invoice_report':
      return const ShellTopStripConfig(title: 'Report');
    case 'production':
      return const ShellTopStripConfig(title: 'Production');
    case 'production_pipelines':
      return const ShellTopStripConfig(title: 'Pipelines');
    case 'configurator_pipelines':
      // The page says its own name.
      return const ShellTopStripConfig();
    case 'configurator':
      return const ShellTopStripConfig(title: 'Configurator');
    case 'configurator_vendors':
    case 'configurator_suppliers':
      final provider = context.watch<VendorsProvider>();
      return ShellTopStripConfig(
        search: ShellTopStripSearchConfig(
          placeholder: selectedKey == 'configurator_suppliers'
              ? 'Search suppliers, contact, phone, GST, or address'
              : 'Search vendors, contact, phone, GST, or address',
          initialValue: provider.searchQuery,
          onChanged: provider.setSearchQuery,
        ),
      );
    case 'pm':
      return ShellTopStripConfig(
        title: ConfigService.instance.marketplace ? 'Marketplace' : 'PM',
      );
    default:
      return const ShellTopStripConfig(title: 'Dashboard');
  }
}

class AppTopBar extends StatelessWidget {
  const AppTopBar({super.key});

  @override
  Widget build(BuildContext context) {
    final selectedKey = context.select<NavigationProvider, String>(
      (navigation) => navigation.selectedKey,
    );

    final config = resolveTopStrip(selectedKey, context);
    final currentUser = context.select<AuthProvider, AuthUser?>(
      (auth) => auth.user,
    );
    final searchConfig = config.search == null
        ? const ShellTopStripSearchConfig(
            placeholder: 'Search',
            initialValue: '',
            onChanged: _noopSearch,
          )
        : ShellTopStripSearchConfig(
            placeholder: config.search!.placeholder,
            initialValue: config.search!.initialValue,
            onChanged: config.search!.onChanged,
            layoutMode: ShellTopStripSearchLayoutMode.centered,
            maxWidth: config.search!.maxWidth,
          );

    return Container(
      height: 78,
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
      decoration: const BoxDecoration(color: Colors.transparent),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final compact = width < 1240;
          final profileWidth = compact ? 66.0 : 206.0;
          final searchMaxWidth = compact ? 500.0 : 715.0;

          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: config.search != null
                    ? Center(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: searchMaxWidth),
                          child: ShellTopStripSearchField(search: searchConfig),
                        ),
                      )
                    : const SizedBox(),
              ),
              if (config.actions.isNotEmpty) ...[
                const SizedBox(width: 10),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: _TopStripActions(actions: config.actions),
                ),
              ],
              const SizedBox(width: 10),
              // Pieces waiting too long at a step: told to super admins where
              // the workspace keeps pipeline alerts (doc 22 S3).
              if (ConfigService.instance.stepAlerts &&
                  (currentUser?.isSuperAdmin ?? false)) ...[
                const _AlertsAction(),
                const SizedBox(width: 2),
              ],
              const _ScanAction(),
              const SizedBox(width: 14),
              SizedBox(
                width: profileWidth,
                child: TopStripProfileCard(user: currentUser),
              ),
            ],
          );
        },
      ),
    );
  }
}

void _noopSearch(String _) {}

/// Opens a record found by the lookup in its own master screen, with that
/// screen's search set to its name so it is the row on top.
void openLookupRecord(BuildContext context, SearchResult record) {
  final navigation = context.read<NavigationProvider>();
  final name = record.label.trim();
  switch (record.type) {
    case 'client':
      context.read<ClientsProvider>().setSearchQuery(name);
      navigation.select('configurator_clients');
    case 'vendor':
      context.read<VendorsProvider>().setSearchQuery(name);
      navigation.select('configurator_vendors');
    case 'machine':
      context.read<MachinesProvider>().setSearchQuery(name);
      navigation.select('configurator_machines');
    case 'die':
      context.read<DiesProvider>().setSearchQuery(name);
      navigation.select('configurator_dies');
    case 'employee' || 'department':
      navigation.select('configurator_employees');
    default:
      context.read<ItemsProvider>().setSearchQuery(name);
      navigation.select('configurator_items');
  }
}

/// Opens the barcode lookup, from anywhere.
///
/// The scanner gun needs no button — it types wherever it is pointed and the
/// listener picks it up. This is for the other half: a code read by eye off a
/// label that the gun refuses, which until now meant opening search and knowing
/// which of its two fields was the right one.
/// The alerts bell; each alert raised while the app is open is also shown as
/// the computer's own notification, pressed to open its order.
class _AlertsAction extends StatefulWidget {
  const _AlertsAction();

  @override
  State<_AlertsAction> createState() => _AlertsActionState();
}

class _AlertsActionState extends State<_AlertsAction> {
  PipelineAlertsProvider? _alerts;

  void _open(BuildContext context, PipelineAlert alert) {
    CncOrderPartsView.loadIfEmpty(context);
    CncOrderPartsView.openInProduction(context, alert.order);
  }

  @override
  void initState() {
    super.initState();
    // On an Android phone: the order a tapped notification asked for, once
    // signed in (doc 22 S4).
    PhoneAlerts.pendingOrder.addListener(_openPending);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openPending());
  }

  void _openPending() {
    final order = PhoneAlerts.pendingOrder.value;
    if (order == null || !mounted) return;
    PhoneAlerts.pendingOrder.value = null;
    CncOrderPartsView.loadIfEmpty(context);
    CncOrderPartsView.openInProduction(context, order);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final alerts = context.read<PipelineAlertsProvider>();
    if (identical(alerts, _alerts)) return;
    _alerts = alerts;
    alerts.onNew = (alert) => DesktopAlerts.show(
      alert,
      onClick: () {
        if (mounted) _open(context, alert);
      },
    );
    // A phone keeps telling the owner with the app closed. Nothing on a
    // desktop.
    final service = alerts.service;
    unawaited(PhoneAlerts.enable(newKey: service.newPhoneKey, baseUrl: service.root));
  }

  @override
  void dispose() {
    PhoneAlerts.pendingOrder.removeListener(_openPending);
    _alerts?.onNew = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PipelineAlertsBell(onOpen: _open);
}

class _ScanAction extends StatelessWidget {
  const _ScanAction();

  @override
  Widget build(BuildContext context) {
    final isApple =
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.iOS;
    return Tooltip(
      message: 'Scan or look up a barcode  (${isApple ? '⌘B' : 'Ctrl+B'})',
      child: IconButton(
        onPressed: () => context.read<SearchProvider>().openBarcodeLookup(),
        icon: const Icon(Icons.qr_code_scanner_rounded, size: 21),
        style: IconButton.styleFrom(
          foregroundColor: SoftErpTheme.textSecondary,
        ),
      ),
    );
  }
}

class ShellTopStripSearchField extends StatefulWidget {
  const ShellTopStripSearchField({super.key, required this.search});

  final ShellTopStripSearchConfig search;

  @override
  State<ShellTopStripSearchField> createState() =>
      _ShellTopStripSearchFieldState();
}

class _ShellTopStripSearchFieldState extends State<ShellTopStripSearchField> {
  late final TextEditingController _controller;
  FocusNode? _focusNode;
  int _lastConsumedSearchTextRevision = 0;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.search.initialValue);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextFocusNode = context
        .read<NavigationProvider>()
        .topStripSearchFocusNode;
    if (_focusNode == nextFocusNode) {
      return;
    }
    _focusNode?.removeListener(_handleFocusChanged);
    _focusNode = nextFocusNode;
    _focusNode?.addListener(_handleFocusChanged);
  }

  @override
  void didUpdateWidget(covariant ShellTopStripSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_controller.text != widget.search.initialValue) {
      _controller.value = TextEditingValue(
        text: widget.search.initialValue,
        selection: TextSelection.collapsed(
          offset: widget.search.initialValue.length,
        ),
      );
    }
  }

  @override
  void dispose() {
    _focusNode?.removeListener(_handleFocusChanged);
    _controller.dispose();
    super.dispose();
  }

  void _handleFocusChanged() {
    if (_focusNode?.hasFocus ?? false) {
      _controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _controller.text.length,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final searchTextRevision = context.select<NavigationProvider, int>(
      (navigation) => navigation.topStripSearchTextRevision,
    );
    if (searchTextRevision != _lastConsumedSearchTextRevision) {
      _lastConsumedSearchTextRevision = searchTextRevision;
      final pendingText = context
          .read<NavigationProvider>()
          .consumePendingTopStripSearchText();
      if (pendingText.isNotEmpty) {
        final selection = _controller.selection;
        final text = _controller.text;
        final start = selection.isValid
            ? math.min(selection.start, selection.end)
            : text.length;
        final end = selection.isValid
            ? math.max(selection.start, selection.end)
            : text.length;
        final nextText = text.replaceRange(start, end, pendingText);
        final nextOffset = start + pendingText.length;
        _controller.value = TextEditingValue(
          text: nextText,
          selection: TextSelection.collapsed(offset: nextOffset),
        );
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _controller.text != nextText) {
            return;
          }
          widget.search.onChanged(nextText);
        });
      }
    }

    return TextField(
      key: const ValueKey<String>('shell_top_strip_search_field'),
      focusNode: _focusNode,
      controller: _controller,
      // Typed into: it searches the screen it sits over. It used to be read
      // only and open the lookup on a click, so Clients and Vendors — any
      // master — could not be searched with the mouse at all (owner,
      // 2026-12-11: "no search happening for client and vendors screen,
      // click doesn't work"). The lookup is the button at its end, and ⌘K.
      onChanged: widget.search.onChanged,
      style: const TextStyle(fontSize: 15),
      decoration: InputDecoration(
        hintText: widget.search.placeholder,
        hintStyle: TextStyle(fontSize: 15, color: SoftErpTheme.textSecondary),
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_controller.text.isNotEmpty)
              IconButton(
                key: const ValueKey<String>('shell_top_strip_search_clear'),
                tooltip: 'Clear the search',
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: () {
                  _controller.clear();
                  widget.search.onChanged('');
                },
              ),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: IconButton(
                key: const ValueKey<String>('shell_top_strip_lookup'),
                tooltip: 'Look up anything — clients, vendors, people, '
                    'machines, dies, parts (Cmd+K)',
                icon: const Icon(Icons.travel_explore_rounded, size: 20),
                onPressed: () =>
                    context.read<SearchProvider>().toggleOverlay(),
              ),
            ),
          ],
        ),
        prefixIcon: Icon(
          Icons.search_rounded,
          size: 18,
          color: SoftErpTheme.textSecondary,
        ),
        filled: true,
        fillColor: SoftErpTheme.glassFill,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 18,
          vertical: 12,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(999),
          borderSide: BorderSide(color: SoftErpTheme.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(999),
          borderSide: BorderSide(color: SoftErpTheme.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(999),
          borderSide: BorderSide(color: SoftErpTheme.accent),
        ),
      ),
    );
  }
}

class _TopStripActions extends StatelessWidget {
  const _TopStripActions({required this.actions});

  final List<ShellTopStripAction> actions;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        for (var index = 0; index < actions.length; index++) ...[
          if (index > 0) const SizedBox(width: 12),
          _buildAction(actions[index]),
        ],
      ],
    );
  }

  Widget _buildAction(ShellTopStripAction action) {
    return switch (action.style) {
      ShellTopStripActionStyle.button => AppButton(
        label: action.label,
        icon: action.icon,
        onPressed: action.onPressed,
        variant: action.isPrimary
            ? AppButtonVariant.primary
            : AppButtonVariant.secondary,
      ),
      ShellTopStripActionStyle.chip => _TopStripChipAction(action: action),
      ShellTopStripActionStyle.toggle => _TopStripChipAction(
        action: action,
        isToggle: true,
      ),
    };
  }
}

class _TopStripChipAction extends StatelessWidget {
  const _TopStripChipAction({required this.action, this.isToggle = false});

  final ShellTopStripAction action;
  final bool isToggle;

  @override
  Widget build(BuildContext context) {
    final isSelected = action.isSelected;
    return SoftPill(
      label: action.label,
      onTap: action.onPressed,
      background: isSelected
          ? SoftErpTheme.successBg
          : SoftErpTheme.cardSurface,
      borderColor: isSelected
          ? SoftErpTheme.successBorder
          : SoftErpTheme.border,
      foreground: SoftErpTheme.textPrimary,
      padding: EdgeInsets.symmetric(horizontal: 14, vertical: isToggle ? 6 : 8),
      leading: action.icon == null
          ? null
          : Icon(action.icon, size: 16, color: SoftErpTheme.textSecondary),
    );
  }
}

class TopStripProfileCard extends StatelessWidget {
  const TopStripProfileCard({super.key, required this.user});

  final AuthUser? user;

  @override
  Widget build(BuildContext context) {
    final name = user?.name.trim().isNotEmpty == true
        ? user!.name.trim()
        : 'Your Name';
    final role = user == null ? 'Senior Manager' : _roleLabel(user!.role);
    final initials = name
        .split(RegExp(r'\s+'))
        .where((segment) => segment.isNotEmpty)
        .take(2)
        .map((segment) => segment[0].toUpperCase())
        .join();

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 190;
        return Align(
          alignment: Alignment.centerRight,
          child: PopupMenuButton<String>(
            tooltip: 'Account',
            position: PopupMenuPosition.under,
            onSelected: (value) => _onAccountAction(context, value),
            itemBuilder: (menuContext) => [
              // Your own login, access and security — the panel People shows
              // for a person, about whoever is signed in.
              const PopupMenuItem<String>(
                key: ValueKey<String>('profile-account-access'),
                value: 'account_access',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.manage_accounts_outlined),
                  title: Text('Account & Access'),
                  subtitle: Text('Password, sessions, what you can do'),
                ),
              ),
              const PopupMenuDivider(),
              // Reduced effects lives here, not in Settings & Preferences.
              //
              // That dialog is gated on `config.write` because it also holds
              // Clear Data and Factory Reset — so a staff member never opens it,
              // and could never turn this on. But whether the machine in front
              // of someone can draw shadows at speed is a fact about *their*
              // machine: it is stored locally, changes no data and no business
              // rule, and every person on a slow PC needs it whatever their
              // role. So it sits in the account menu, which everyone has.
              PopupMenuItem<String>(
                value: 'reduced_effects',
                child: ValueListenableBuilder<bool>(
                  valueListenable: AppPerformance.reducedEffects,
                  builder: (context, reduced, _) => ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.speed_rounded),
                    title: const Text('Reduced effects'),
                    subtitle: const Text('Faster on a PC with no graphics card'),
                    trailing: Switch.adaptive(
                      value: reduced,
                      onChanged: (value) {
                        AppPerformance.setReducedEffects(value);
                        Navigator.of(context).pop();
                      },
                    ),
                  ),
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem<String>(
                value: 'company_profile',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.storefront_outlined),
                  title: Text('Company profile'),
                  subtitle: Text('Challan letterhead'),
                ),
              ),
              const PopupMenuItem<String>(
                value: 'clear_mine',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.cleaning_services_outlined),
                  title: Text('Clear my data'),
                ),
              ),
              const PopupMenuItem<String>(
                value: 'sign_out',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.logout),
                  title: Text('Sign out'),
                ),
              ),
            ],
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 8 : 10,
                vertical: compact ? 5 : 6,
              ),
              decoration: BoxDecoration(
                color: SoftErpTheme.glassChip,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: SoftErpTheme.glassBorder),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircleAvatar(
                    radius: compact ? 14 : 16,
                    backgroundColor: SoftErpTheme.avatarSurface,
                    child: Text(
                      initials.isEmpty ? 'U' : initials,
                      style: TextStyle(
                        color: SoftErpTheme.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: compact ? 11 : 12,
                      ),
                    ),
                  ),
                  if (!compact) ...[
                    const SizedBox(width: 10),
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: SoftErpTheme.textPrimary,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            role,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: SoftErpTheme.textSecondary,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _onAccountAction(BuildContext context, String value) async {
    if (value == 'reduced_effects') {
      // Tapping the row, rather than the switch on it, means the same thing.
      await AppPerformance.setReducedEffects(
        !AppPerformance.reducedEffects.value,
      );
      return;
    }
    if (value == 'company_profile') {
      await CompanyProfileDialog.open(context);
      return;
    }
    if (value == 'account_access') {
      await MyAccountDialog.open(context);
      return;
    }
    final auth = context.read<AuthProvider>();
    if (value == 'sign_out') {
      await auth.logoutRemote();
      return;
    }
    if (value == 'clear_mine') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Clear my data?'),
          content: const Text(
            'This removes only your personal data on this account — your saved '
            'favorites and search history. Shared business records are not affected.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Clear my data'),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
      final ok = await auth.clearMyData();
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? 'Your data was cleared.'
                : (auth.errorMessage ?? 'Could not clear your data.'),
          ),
        ),
      );
    }
  }

  String _roleLabel(String role) {
    if (role.trim().isEmpty) {
      return 'Senior Manager';
    }
    final normalized = role.trim().toLowerCase();
    if (normalized == 'super_admin' || normalized == 'admin') {
      return 'Senior Manager';
    }
    return role
        .split('_')
        .where((segment) => segment.isNotEmpty)
        .map(
          (segment) =>
              '${segment[0].toUpperCase()}${segment.substring(1).toLowerCase()}',
        )
        .join(' ');
  }
}
