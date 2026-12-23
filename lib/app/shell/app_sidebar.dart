import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:core_erp/core/screen_keys.dart';
import 'package:core_erp/core/services/config_service.dart';
import 'package:core_erp/core/widgets/app_toast.dart';
import 'package:core_erp/core/widgets/sync_status_pill.dart';
import 'package:core_erp/features/action_center/presentation/screens/action_center_screen.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:showcaseview/showcaseview.dart';

import 'package:core_erp/core/theme/soft_erp_theme.dart';
import 'package:core_erp/core/theme/paper_theme_mode.dart';
import 'package:core_erp/core/widgets/confirm_dialog.dart';
import 'package:core_erp/features/auth/data/auth_api.dart';
import 'package:core_erp/features/auth/presentation/providers/auth_provider.dart';
import 'package:core_erp/features/items/presentation/screens/item_master_sheet_screen.dart';
import 'package:core_erp/features/items/presentation/widgets/item_form_sections_dialog.dart';
import 'package:core_erp/core/sync/sync_health.dart';
import 'package:core_erp/core/workspace/workspace_profile.dart';
import 'package:core_erp/core/workspace/workspace_store.dart';
import '../../core/services/mac_updates.dart';
import 'package:core_erp/features/storage/storage_settings.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/incoming_folder_setting.dart';
import 'package:core_erp/features/marketplace/data/marketplace_store.dart';
import 'package:core_erp/features/sync_health/sync_health_screen.dart';
import 'navigation_provider.dart';
import 'workspace_refresh.dart';

class AppSidebar extends StatefulWidget {
  const AppSidebar({
    super.key,
    this.compact = false,
    this.onItemSelected,
    this.transparentBackground = false,
    this.ordersShowcaseKey,
  });

  final bool compact;
  final ValueChanged<String>? onItemSelected;
  final bool transparentBackground;
  final GlobalKey? ordersShowcaseKey;

  @override
  State<AppSidebar> createState() => _AppSidebarState();
}

class _AppSidebarState extends State<AppSidebar> {
  bool _isConfiguratorExpanded = true;

  /// Nested entries that are open. Open to begin with: these two masters were
  /// unreachable from the sidebar until now, and a closed drawer would leave
  /// them exactly as hard to find as they were.
  final Set<String> _expandedParents = <String>{'configurator_items'};

  /// Rearranging (owner, 2026-12-01: "give a drag icon to rearrange the
  /// buttons on navigation sidebar too"): on, every button shows a handle and
  /// a button dropped on another of its section takes that place. Off, the
  /// handles go. The order is the signed-in person's own, kept on this
  /// computer; an entry it does not name goes in at its usual place.
  bool _arranging = false;

  /// Each section's order as its person left it: 'modules', 'masters'.
  final Map<String, List<String>> _order = <String, List<String>>{};

  @override
  void initState() {
    super.initState();
    WorkspaceStore.instance.addListener(_onWorkspaceChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadOrder());
    ScreenKeys.backToSidebar = _backToSidebar;
  }

  /// ← or Esc at a screen's edge: the keys come back to its sidebar item.
  void _backToSidebar() {
    if (!mounted) return;
    _requestFocus(context.read<NavigationProvider>().selectedKey);
  }

  /// The workspace type changed while this is open: its buttons are a
  /// different set, kept in an order of their own.
  void _onWorkspaceChanged() {
    if (!mounted) return;
    setState(_order.clear);
    unawaited(_loadOrder());
  }

  String _orderPrefKey(String section) {
    var who = 'local';
    try {
      final id = context.read<AuthProvider>().user?.id;
      if (id != null) who = 'u$id';
    } catch (_) {
      // Nobody signed in here (a test): one order for the computer.
    }
    // Each workspace type keeps its own order (doc 19): saved while some
    // buttons are hidden, one order would lose their places for the type that
    // shows them. Manufacturing keeps the key it always had.
    final mode = ConfigService.instance.workspace?.mode;
    final type = mode == null || mode == WorkspaceProfile.manufacturing.mode
        ? ''
        : '$mode.';
    return 'sidebar_order.$section.$type$who';
  }

  Future<void> _loadOrder() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final loaded = <String, List<String>>{};
      for (final section in const ['modules', 'masters']) {
        final kept = prefs.getStringList(_orderPrefKey(section));
        if (kept != null) loaded[section] = kept;
      }
      if (loaded.isNotEmpty) setState(() => _order.addAll(loaded));
    } catch (_) {
      // Nothing kept: the usual order.
    }
  }

  /// [items] in [section]'s kept order; any it does not name keep their
  /// usual place.
  List<_SidebarItemData> _ordered(
    String section,
    List<_SidebarItemData> items,
  ) {
    final kept = _order[section];
    if (kept == null) return items;
    final byKey = {for (final item in items) item.key: item};
    final keys = [
      for (final key in kept)
        if (byKey.containsKey(key)) key,
    ];
    for (final (i, item) in items.indexed) {
      if (!keys.contains(item.key)) {
        keys.insert(i.clamp(0, keys.length), item.key);
      }
    }
    return [for (final key in keys) byKey[key]!];
  }

  /// [moved] dropped on [onto] in [section]: it takes that place.
  void _moveEntry(
    String section,
    List<_SidebarItemData> shown,
    String moved,
    String onto,
  ) {
    if (moved == onto) return;
    final keys = [for (final item in shown) item.key];
    final from = keys.indexOf(moved);
    final to = keys.indexOf(onto);
    if (from < 0 || to < 0) return;
    keys.remove(moved);
    final at = keys.indexOf(onto);
    // Moving down lands after the one dropped on; up, before it.
    keys.insert(from < to ? at + 1 : at, moved);
    setState(() => _order[section] = keys);
    unawaited(_saveOrder(section));
  }

  Future<void> _saveOrder(String section) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final keys = _order[section];
      if (keys == null) {
        await prefs.remove(_orderPrefKey(section));
      } else {
        await prefs.setStringList(_orderPrefKey(section), keys);
      }
    } catch (_) {
      // Kept for this session only.
    }
  }

  void _resetOrder() {
    setState(_order.clear);
    unawaited(_saveOrder('modules'));
    unawaited(_saveOrder('masters'));
  }

  // By destination, not by module: a workspace type can put a screen out of
  // sight while its module stays on (doc 19).
  List<_SidebarItemData> get _shownModules => _ordered('modules', [
    for (final item in _moduleItems)
      if (ConfigService.instance.isNavKeyAllowed(item.key))
        // Where the workspace has one, PM is the Marketplace (owner,
        // 2026-12-16: "instead of PM, call it marketplace").
        item.key == 'pm' && ConfigService.instance.marketplace
            ? _marketplaceItem
            : item,
  ]);

  static const _SidebarItemData _marketplaceItem = _SidebarItemData(
    'pm',
    'Marketplace',
    Icons.storefront_outlined,
  );

  List<_SidebarItemData> _shownMasters({required bool canOpenSheet}) =>
      _ordered('masters', [
        ..._visibleConfiguratorItems,
        // Onboarding (the item sheet), right under Pipelines (owner,
        // 2026-12-01: "move sheet to below pipeline and change its name to
        // Onboarding"), greyed when it can't open.
        _SidebarItemData(
          _onboardingKey,
          'Onboarding',
          Icons.table_chart_outlined,
          disabledReason: canOpenSheet
              ? null
              : 'You do not have permission to create records '
                    '(config.write).',
        ),
      ]);

  /// What was selected when this was last built, so an arrival can be told
  /// apart from a rebuild.
  String? _lastSelectedKey;
  final FocusScopeNode _focusScopeNode = FocusScopeNode(
    debugLabel: 'app_sidebar_scope',
  );
  final Map<String, FocusNode> _focusNodes = <String, FocusNode>{};
  final ValueNotifier<bool> _hovered = ValueNotifier<bool>(false);

  static const List<_SidebarItemData> _moduleItems = <_SidebarItemData>[
    _SidebarItemData('dashboard', 'Dashboard', Icons.dashboard_outlined),
    _SidebarItemData('quotes', 'Quotes', Icons.request_quote_outlined),
    _SidebarItemData('orders', 'Orders', Icons.receipt_long_outlined),
    _SidebarItemData('work_orders', 'Production', Icons.engineering_outlined),
    _SidebarItemData(
      'delivery_challans',
      'Challans',
      Icons.description_outlined,
    ),
    _SidebarItemData('inventory', 'Inventory', Icons.inventory_2_outlined),
    _SidebarItemData(
      'production',
      'Production',
      Icons.precision_manufacturing_outlined,
    ),
    _SidebarItemData('insights', 'Insights', Icons.insights_outlined),
    _SidebarItemData('jobs', 'Jobs', Icons.engineering_outlined),
    _SidebarItemData('pm', 'PM', Icons.widgets_outlined),
    _SidebarItemData(
      'action_center',
      'Action Center',
      Icons.restore_from_trash_outlined,
    ),
  ];

  static const List<_SidebarItemData> _configuratorItems = <_SidebarItemData>[
    // "WorkForce", as the screen it opens is titled (owner, 2026-12-08;
    // was "Employees").
    _SidebarItemData('configurator_employees', 'WorkForce', Icons.badge_outlined),
    _SidebarItemData('configurator_clients', 'Clients', Icons.groups_outlined),
    _SidebarItemData(
      'configurator_vendors',
      'Vendors',
      Icons.storefront_outlined,
    ),
    // Suppliers = the vendors ticked "Raw material vendor" (same companies).
    _SidebarItemData(
      'configurator_suppliers',
      'Suppliers',
      Icons.local_shipping_outlined,
    ),
    _SidebarItemData(
      'configurator_items',
      'Items',
      Icons.inventory_outlined,
      children: <_SidebarItemData>[
        _SidebarItemData(
          'configurator_groups',
          'Item Groups',
          Icons.folder_outlined,
        ),
        _SidebarItemData(
          'configurator_sets',
          'Item Sets',
          Icons.inventory_2_outlined,
        ),
      ],
    ),
    _SidebarItemData('configurator_units', 'Units', Icons.straighten_outlined),
    _SidebarItemData(
      'configurator_materials',
      // Named Alloys (owner, 2026-12-01); the key stays as it was.
      'Alloys',
      Icons.layers_outlined,
      // Rivets and Springs nest under Alloys as Item Groups and Item Sets do
      // under Items (owner, 2026-12-02).
      children: <_SidebarItemData>[
        _SidebarItemData(
          'configurator_rivets',
          'Rivets',
          Icons.hardware_outlined,
        ),
        _SidebarItemData(
          'configurator_springs',
          'Springs',
          Icons.waves_outlined,
        ),
      ],
    ),
    _SidebarItemData(
      'configurator_machines',
      'Machines',
      Icons.precision_manufacturing_outlined,
    ),
    _SidebarItemData('configurator_dies', 'Dies', Icons.build_circle_outlined),
    _SidebarItemData(
      'production_pipelines',
      'Pipelines',
      Icons.account_tree_outlined,
    ),
    // The stages an order goes through, where a workspace has those.
    _SidebarItemData(
      'configurator_pipelines',
      'Pipelines',
      Icons.account_tree_outlined,
    ),
  ];

  @override
  void dispose() {
    WorkspaceStore.instance.removeListener(_onWorkspaceChanged);
    if (ScreenKeys.backToSidebar == _backToSidebar) {
      ScreenKeys.backToSidebar = null;
    }
    for (final focusNode in _focusNodes.values) {
      focusNode.dispose();
    }
    _focusScopeNode.dispose();
    _hovered.dispose();
    super.dispose();
  }

  FocusNode _focusNodeFor(String key) {
    return _focusNodes.putIfAbsent(
      key,
      () => FocusNode(debugLabel: 'sidebar_$key'),
    );
  }

  /// The Masters entries this workspace can reach. Pipelines belongs to
  /// Production, so with Production off its tile highlighted while the content
  /// showed the Dashboard.
  static List<_SidebarItemData> get _visibleConfiguratorItems => [
    for (final item in _inWorkspaceOrder(_configuratorItems))
      if (ConfigService.instance.isNavKeyAllowed(item.key))
        // An entry's children are destinations too (Item Sets under Items).
        item.keepingChildren(
          (child) => ConfigService.instance.isNavKeyAllowed(child.key),
        ),
  ];

  static List<_SidebarItemData> _inWorkspaceOrder(
    List<_SidebarItemData> items,
  ) {
    final order =
        ConfigService.instance.workspace?.mastersOrder ?? const <String>[];
    return [
      for (final key in order) ...items.where((item) => item.key == key),
      ...items.where((item) => !order.contains(item.key)),
    ];
  }

  List<String> _visibleSidebarKeys({required bool isConfiguratorExpanded}) {
    final mastersOn = ConfigService.instance.isModuleEnabled('masters');
    return <String>[
      ..._shownModules.map((item) => item.key),
      if (mastersOn) 'configurator',
      if (mastersOn && isConfiguratorExpanded)
        ..._shownMasters(canOpenSheet: false)
            .where((item) => item.key != _onboardingKey)
            .expand(
          (item) => <String>[
            item.key,
            if (_expandedParents.contains(item.key))
              ...item.children.map((child) => child.key),
          ],
        ),
    ];
  }

  void _selectKey(String key, {bool skipTransition = false}) {
    // Onboarding opens the item sheet over everything; it is not a screen
    // the shell switches to.
    if (key == _onboardingKey) {
      unawaited(_openItemSheet());
      return;
    }
    widget.onItemSelected?.call(key);
    if (widget.onItemSelected == null) {
      context.read<NavigationProvider>().select(
        key,
        skipTransition: skipTransition,
      );
    }
    if (kConfiguratorNavigationKeys.contains(key) && !_isConfiguratorExpanded) {
      setState(() {
        _isConfiguratorExpanded = true;
      });
    }
  }

  /// The entry [key] is drawn under, if any.
  String? _parentKeyOf(String key) {
    for (final item in _configuratorItems) {
      if (item.children.any((child) => child.key == key)) return item.key;
    }
    return null;
  }

  /// Opens the entry a newly selected destination lives under.
  ///
  /// Watched on the selected key rather than done in [_selectKey], because a
  /// tap on the sidebar is not the only way to get there: the Items toolbar,
  /// the Action Center and an item reveal all call `AppNavigation.select`
  /// directly, and those are exactly the arrivals that would otherwise light a
  /// row inside a folded entry where nobody can see it.
  ///
  /// Only on a *change*, so folding an entry you are standing in still works —
  /// a chevron that sprang back open would be a control that does nothing.
  void _openParentOfNewSelection(String selectedKey) {
    if (selectedKey == _lastSelectedKey) return;
    _lastSelectedKey = selectedKey;
    final parent = _parentKeyOf(selectedKey);
    // The Masters drawer too, not just Items: arriving at Item Sets from the
    // Items toolbar with Masters folded lit a row nobody could see.
    final openMasters =
        kConfiguratorNavigationKeys.contains(selectedKey) &&
        !_isConfiguratorExpanded;
    final openParent = parent != null && !_expandedParents.contains(parent);
    if (!openMasters && !openParent) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        if (openMasters) _isConfiguratorExpanded = true;
        if (openParent) _expandedParents.add(parent);
      });
    });
  }

  bool _openingItemSheet = false;

  /// The Masters header's door to the item sheet. Guarded: a double-click
  /// during the route animation pushed two sheets, each its own sitting.
  Future<void> _openItemSheet() async {
    if (_openingItemSheet) return;
    _openingItemSheet = true;
    try {
      await ItemMasterSheetScreen.open(context);
    } finally {
      _openingItemSheet = false;
    }
  }

  void _toggleParent(String key) {
    setState(() {
      if (!_expandedParents.remove(key)) _expandedParents.add(key);
    });
  }

  void _requestFocus(String key) {
    if (!mounted) {
      return;
    }
    _focusNodeFor(key).requestFocus();
  }

  void _selectRelativeSidebarItem({
    required List<String> visibleKeys,
    required String selectedKey,
    required bool reverse,
  }) {
    if (visibleKeys.isEmpty) {
      return;
    }

    final selectedIndex = visibleKeys.indexOf(selectedKey);
    final currentIndex = selectedIndex == -1
        ? visibleKeys.indexWhere(_isKeyFocused)
        : selectedIndex;
    final safeCurrentIndex = currentIndex == -1 ? 0 : currentIndex;
    final delta = reverse ? -1 : 1;
    final nextIndex =
        (safeCurrentIndex + delta + visibleKeys.length) % visibleKeys.length;
    final nextKey = visibleKeys[nextIndex];

    _selectKey(nextKey, skipTransition: true);
    _requestFocus(nextKey);
  }

  bool _isKeyFocused(String key) => _focusNodeFor(key).hasFocus;

  KeyEventResult _handleSidebarKeyEvent({
    required KeyEvent event,
    required String selectedKey,
    required bool isConfiguratorExpanded,
  }) {
    // → or Enter goes into a screen that can take the keys (doc 22,
    // "Keyboard path"); every other screen keeps these keys as they were.
    final keyboard = HardwareKeyboard.instance;
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.arrowRight ||
            event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter) &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isShiftPressed) {
      return ScreenKeys.enter?.call() ?? false
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.tab) {
      return KeyEventResult.ignored;
    }
    ScreenKeys.walked();

    final visibleKeys = _visibleSidebarKeys(
      isConfiguratorExpanded: isConfiguratorExpanded,
    );
    final isReverse = HardwareKeyboard.instance.isShiftPressed;
    if (HardwareKeyboard.instance.isControlPressed) {
      // The same walk as from anywhere else in the shell.
      final navigation = context.read<NavigationProvider>()
        ..selectRelativeSidebarItem(reverse: isReverse);
      _requestFocus(navigation.selectedKey);
      return KeyEventResult.handled;
    }

    _selectRelativeSidebarItem(
      visibleKeys: visibleKeys,
      selectedKey: selectedKey,
      reverse: isReverse,
    );
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final selectedKey = context.select<NavigationProvider, String>(
      (navigation) => navigation.selectedKey,
    );
    // Settings & Preferences exposes destructive Workspace Data Controls
    // (Clear Data / Reset + Reseed), so keep it out of a staff member's sidebar.
    final canOpenSettings = context.select<AuthProvider, bool>(
      (auth) => auth.can('config.write'),
    );
    _openParentOfNewSelection(selectedKey);
    final mastersOn = ConfigService.instance.isModuleEnabled('masters');
    final isConfiguratorExpanded = _isConfiguratorExpanded;
    // Ctrl+Tab from any screen walks these. Entries folded away are walked
    // too: arriving at one opens what it is under.
    context.read<NavigationProvider>().sidebarOrder = <String>[
      for (final item in _shownModules) item.key,
      if (mastersOn)
        for (final item in _shownMasters(canOpenSheet: false))
          if (item.key != _onboardingKey) ...[
            item.key,
            for (final child in item.children) child.key,
          ],
    ];

    return FocusScope(
      node: _focusScopeNode,
      onKeyEvent: (node, event) => _handleSidebarKeyEvent(
        event: event,
        selectedKey: selectedKey,
        isConfiguratorExpanded: isConfiguratorExpanded,
      ),
      child: MouseRegion(
        // Only the panel's background reacts to hover. setState here rebuilt
        // every tile in the sidebar on each enter and exit.
        onEnter: (_) => _hovered.value = true,
        onExit: (_) => _hovered.value = false,
        child: ValueListenableBuilder<bool>(
          valueListenable: _hovered,
          builder: (context, isHovered, child) => AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: double.infinity,
            decoration: BoxDecoration(
              color: widget.transparentBackground
                  ? Colors.transparent
                  : (isHovered
                        ? SoftErpTheme.cardSurface
                        : SoftErpTheme.cardSurface.withValues(alpha: 0.8)),
              borderRadius: BorderRadius.circular(widget.compact ? 18 : 34),
              boxShadow: widget.transparentBackground
                  ? const <BoxShadow>[]
                  : SoftErpTheme.subtleShadow,
            ),
            child: child,
          ),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              widget.compact ? 10 : 14,
              widget.compact ? 12 : 16,
              widget.compact ? 10 : 14,
              widget.compact ? 12 : 14,
            ),
            child: Column(
              children: [
                Expanded(
                  child: Column(
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          child: Column(
                            children: [
                              _SidebarSection(
                                title: 'Modules',
                                compact: widget.compact,
                                children: _shownModules,
                                selectedKey: selectedKey,
                                onSelected: _selectKey,
                                focusNodeForKey: _focusNodeFor,
                                ordersShowcaseKey: widget.ordersShowcaseKey,
                                section: 'modules',
                                arranging: _arranging && !widget.compact,
                                onMove: (moved, onto) => _moveEntry(
                                  'modules',
                                  _shownModules,
                                  moved,
                                  onto,
                                ),
                              ),
                              if (mastersOn) ...[
                                const SizedBox(height: 10),
                                _SidebarSection(
                                  title: 'Configurator',
                                  compact: widget.compact,
                                  children: _shownMasters(
                                    canOpenSheet: canOpenSettings,
                                  ),
                                  section: 'masters',
                                  arranging: _arranging && !widget.compact,
                                  onMove: (moved, onto) => _moveEntry(
                                    'masters',
                                    _shownMasters(
                                      canOpenSheet: canOpenSettings,
                                    ),
                                    moved,
                                    onto,
                                  ),
                                  selectedKey: selectedKey,
                                  isExpandable: true,
                                  isExpanded: isConfiguratorExpanded,
                                  isParentSelected: false,
                                  onExpansionToggle: () {
                                    setState(() {
                                      _isConfiguratorExpanded =
                                          !_isConfiguratorExpanded;
                                    });
                                  },
                                  onSelected: _selectKey,
                                  focusNodeForKey: _focusNodeFor,
                                  expandedParents: _expandedParents,
                                  onToggleParent: _toggleParent,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      if (!widget.compact)
                        _ArrangeSidebarBar(
                          arranging: _arranging,
                          customised: _order.isNotEmpty,
                          onToggle: () =>
                              setState(() => _arranging = !_arranging),
                          onReset: _resetOrder,
                        ),
                      // How this computer's saves stand with the server:
                      // every Save finishes here and the queue sends it
                      // (Docs/architecture/18-local-first-writes.md).
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: SyncStatusPill(
                          compact: widget.compact,
                          onOpenRefused: () {
                            ActionCenterScreen.openTab.value = 'not_saved';
                            _selectKey('action_center');
                          },
                          onOpenDetails: () => showDialog<void>(
                            context: context,
                            builder: (dialogContext) => Dialog(
                              child: SizedBox(
                                width: 640,
                                height: 720,
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(28),
                                  child: SyncHealthScreen(
                                    probe: context.read<SyncHealthProbe>(),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      // A new build from this server is ready (Sparkle,
                      // MacUpdates). For whoever is at the computer, not only
                      // admins: the button opens Sparkle's own window, whose
                      // Install and Relaunch quits through the quit guard.
                      ValueListenableBuilder<String?>(
                        valueListenable: MacUpdates.instance.updateReady,
                        builder: (context, version, _) {
                          if (version == null) return const SizedBox.shrink();
                          const tooltip = 'A new version of Paper is ready. '
                              'Unsaved work is asked about before it restarts.';
                          if (widget.compact) {
                            return Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Tooltip(
                                message: 'Update ready ($version) — restart to update',
                                child: IconButton.filled(
                                  key: const Key('sidebar_update_ready'),
                                  onPressed: MacUpdates.instance.installNow,
                                  icon: const Icon(Icons.system_update_alt),
                                ),
                              ),
                            );
                          }
                          return Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Tooltip(
                              message: tooltip,
                              child: FilledButton.icon(
                                key: const Key('sidebar_update_ready'),
                                onPressed: MacUpdates.instance.installNow,
                                icon: const Icon(Icons.system_update_alt),
                                label: Text(
                                  'Update ready ($version)\nRestart to update',
                                  style: const TextStyle(fontSize: 14, height: 1.25),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                      if (!widget.compact && !canOpenSettings) ...[
                        // Settings holds destructive data controls and stays
                        // admin-only; Sync Health is for whoever is at the
                        // terminal, so it gets its own way in.
                        const SizedBox(height: 8),
                        TextButton.icon(
                          key: const Key('sidebar_sync_health'),
                          onPressed: () => showDialog<void>(
                            context: context,
                            builder: (dialogContext) => Dialog(
                              child: SizedBox(
                                width: 640,
                                height: 720,
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(28),
                                  child: SyncHealthScreen(
                                    probe: context.read<SyncHealthProbe>(),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          icon: const Icon(Icons.monitor_heart_outlined),
                          label: const Text(
                            'Sync Health',
                            style: TextStyle(fontSize: 14),
                          ),
                        ),
                      ],
                      if (!widget.compact && canOpenSettings) ...[
                        const SizedBox(height: 8),
                        InkWell(
                          borderRadius: BorderRadius.circular(30),
                          onTap: () async {
                            await showDialog<void>(
                              context: context,
                              builder: (dialogContext) =>
                                  const _SettingsPreferencesDialog(),
                            );
                          },
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 18,
                              vertical: 16,
                            ),
                            decoration: BoxDecoration(
                              color: SoftErpTheme.cardSurface,
                              borderRadius: BorderRadius.circular(30),
                            ),
                            child: Text(
                              'Settings &\nPreferences',
                              style: Theme.of(context).textTheme.titleLarge
                                  ?.copyWith(
                                    color: SoftErpTheme.textPrimary,
                                    fontWeight: FontWeight.w500,
                                    fontSize: 13.5,
                                    height: 1.2,
                                  ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarSection extends StatelessWidget {
  const _SidebarSection({
    required this.title,
    required this.children,
    required this.selectedKey,
    required this.onSelected,
    required this.compact,
    this.isExpandable = false,
    this.isExpanded = true,
    this.isParentSelected = false,
    this.onExpansionToggle,
    required this.focusNodeForKey,
    this.ordersShowcaseKey,
    this.expandedParents = const <String>{},
    this.onToggleParent,
    this.headerAction,
    this.section = '',
    this.arranging = false,
    this.onMove,
  });

  /// Which order this section keeps ('modules', 'masters').
  final String section;

  /// Handles drawn beside every button; one dropped on another moves.
  final bool arranging;
  final void Function(String moved, String onto)? onMove;

  final String title;
  final List<_SidebarItemData> children;
  final String selectedKey;
  final ValueChanged<String> onSelected;
  final bool compact;
  final bool isExpandable;
  final bool isExpanded;
  final bool isParentSelected;
  final VoidCallback? onExpansionToggle;
  final FocusNode Function(String key) focusNodeForKey;
  final GlobalKey? ordersShowcaseKey;

  /// Which entries with children are open.
  final Set<String> expandedParents;

  /// Opens or closes one entry's children. Null leaves them closed.
  final ValueChanged<String>? onToggleParent;

  /// Drawn in an expandable section's header, before the chevron. Only the
  /// Masters drawer has one; the generic section knows nothing about it.
  final Widget? headerAction;

  static Color get _drawerColor => SoftErpTheme.navTile;
  static Color get _drawerTabColor => SoftErpTheme.navTileRaised;

  bool _matchesSelectedKey(String itemKey) {
    return itemKey == selectedKey;
  }

  /// [tile] with a drag handle at its left while [arranging]: dragged onto
  /// another button of this section, it takes that place (its children go
  /// with it). Not arranging, the tile alone.
  Widget _arrangeable(_SidebarItemData item, Widget tile) {
    if (!arranging || onMove == null) return tile;
    final move = _SidebarMove(section, item.key);
    return DragTarget<_SidebarMove>(
      key: ValueKey<String>('sidebar_arrange_${item.key}'),
      onWillAcceptWithDetails: (d) =>
          d.data.section == section && d.data.key != item.key,
      onAcceptWithDetails: (d) => onMove!(d.data.key, item.key),
      builder: (context, candidates, _) => Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(34),
          border: Border.all(
            color: candidates.isEmpty
                ? Colors.transparent
                : SoftErpTheme.accent,
            width: 2,
          ),
        ),
        child: Row(
          children: [
            Draggable<_SidebarMove>(
              data: move,
              axis: Axis.vertical,
              feedback: Material(
                elevation: 6,
                borderRadius: BorderRadius.circular(20),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  child: Text(
                    item.label,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              childWhenDragging: const SizedBox(width: 26),
              child: Tooltip(
                message: 'Drag onto another button to move ${item.label} there',
                child: MouseRegion(
                  cursor: SystemMouseCursors.grab,
                  child: SizedBox(
                    width: 26,
                    child: Icon(
                      Icons.drag_indicator_rounded,
                      key: ValueKey<String>('sidebar_handle_${item.key}'),
                      size: 20,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
            Expanded(child: tile),
          ],
        ),
      ),
    );
  }

  /// One entry and, under it, the destinations that belong to it.
  ///
  /// The compact rail draws icons with no labels, so an indented tree would be
  /// a column of anonymous glyphs — children are left out there and the parent
  /// behaves exactly as it did before it had any.
  List<Widget> _tilesFor(
    _SidebarItemData item, {
    required double tileSpacing,
    required Color inactiveColor,
  }) {
    final hasChildren = item.children.isNotEmpty && !compact;
    final expanded = hasChildren && expandedParents.contains(item.key);

    return <Widget>[
      Padding(
        padding: EdgeInsets.only(bottom: tileSpacing),
        child: _arrangeable(item, _SidebarTile(
          item: item,
          compact: compact,
          isSelected: _matchesSelectedKey(item.key),
          inactiveColor: inactiveColor,
          focusNode: focusNodeForKey(item.key),
          onTap: () => onSelected(item.key),
          // Tapping the entry goes there AND opens it: the chevron alone is a
          // small target, and a parent that only toggled would make Items a
          // click further away than it is today.
          isExpanded: hasChildren ? expanded : null,
          onChevronTap: hasChildren && onToggleParent != null
              ? () => onToggleParent!(item.key)
              : null,
          onTapAlsoExpands: hasChildren,
        )),
      ),
      // The children's bubbles sit in from their parent's, on a guide line,
      // so they read as part of it (owner, 2026-12-01: "indent item groups
      // and item sets bubble under items to denote they are inherited under
      // item screen").
      // They come in smoothly (owner, 2026-12-01: "give a lil smooth
      // animation when that indent comes"): the group opens downward, fades
      // in and slides from under its parent into the indent; folding runs it
      // back.
      if (hasChildren)
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 260),
          reverseDuration: const Duration(milliseconds: 200),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          layoutBuilder: (current, previous) => Stack(
            alignment: Alignment.topLeft,
            children: [...previous, ?current],
          ),
          transitionBuilder: (child, animation) => SizeTransition(
            sizeFactor: animation,
            axisAlignment: -1,
            child: FadeTransition(
              opacity: animation,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(-0.08, 0),
                  end: Offset.zero,
                ).animate(animation),
                child: child,
              ),
            ),
          ),
          child: !expanded
              ? SizedBox(
                  key: ValueKey<String>('sidebar_children_${item.key}_folded'),
                  width: double.infinity,
                )
              : Container(
          key: ValueKey<String>('sidebar_children_${item.key}'),
          margin: EdgeInsets.only(left: 22, bottom: tileSpacing),
          padding: const EdgeInsets.only(left: 10),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(color: SoftErpTheme.border, width: 2),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, child) in item.children.indexed)
                Padding(
                  padding: EdgeInsets.only(
                    bottom: i == item.children.length - 1 ? 0 : tileSpacing,
                  ),
                  child: _SidebarTile(
                    item: child,
                    compact: compact,
                    isSelected: _matchesSelectedKey(child.key),
                    inactiveColor: inactiveColor,
                    focusNode: focusNodeForKey(child.key),
                    onTap: () => onSelected(child.key),
                    indented: true,
                  ),
                ),
            ],
          ),
        ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final tileSpacing = compact ? 7.0 : 11.0;
    if (isExpandable) {
      final drawerRadius = BorderRadius.circular(compact ? 18 : 29);

      return AnimatedContainer(
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
        padding: EdgeInsets.all(isExpanded ? (compact ? 6 : 8) : 0),
        decoration: BoxDecoration(
          color: isExpanded ? _drawerColor : Colors.transparent,
          borderRadius: drawerRadius,
          boxShadow: isExpanded
              ? const [
                  BoxShadow(
                    color: Color(0x10201C32),
                    blurRadius: 18,
                    offset: Offset(0, 8),
                  ),
                ]
              : const [],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SidebarExpandableHeader(
              title: title,
              compact: compact,
              isExpanded: isExpanded,
              isSelected: isParentSelected,
              focusNode: focusNodeForKey('configurator'),
              onTap: onExpansionToggle ?? () {},
              onChevronTap: onExpansionToggle ?? () {},
              action: headerAction,
            ),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 320),
              reverseDuration: const Duration(milliseconds: 240),
              transitionBuilder: (child, animation) {
                final heightAnimation = animation.drive(
                  CurveTween(curve: Curves.easeInOutCubic),
                );
                final fadeAnimation = animation.drive(
                  CurveTween(
                    curve: const Interval(
                      0.18,
                      1.0,
                      curve: Curves.easeOutCubic,
                    ),
                  ),
                );
                final slideAnimation = animation.drive(
                  Tween<Offset>(
                    begin: const Offset(0, -0.035),
                    end: Offset.zero,
                  ).chain(CurveTween(curve: Curves.easeOutCubic)),
                );

                return ClipRect(
                  child: SizeTransition(
                    sizeFactor: heightAnimation,
                    axisAlignment: -1,
                    child: FadeTransition(
                      opacity: fadeAnimation,
                      child: SlideTransition(
                        position: slideAnimation,
                        child: child,
                      ),
                    ),
                  ),
                );
              },
              child: isExpanded
                  ? Padding(
                      key: ValueKey<String>('sidebar_${title}_expanded'),
                      padding: EdgeInsets.only(top: compact ? 6 : 8),
                      child: Column(
                        children: [
                          for (final item in children)
                            ..._tilesFor(
                              item,
                              tileSpacing: tileSpacing,
                              inactiveColor: _drawerTabColor,
                            ),
                        ],
                      ),
                    )
                  : const SizedBox(
                      key: ValueKey<String>('sidebar_expandable_collapsed'),
                      width: double.infinity,
                    ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!compact && !isExpandable && title == 'Admin')
          Padding(
            padding: const EdgeInsets.only(left: 8, bottom: 8, top: 8),
            child: Text(
              title,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: SoftErpTheme.textSecondary,
                fontWeight: FontWeight.w700,
                fontSize: compact ? 10.5 : 11.5,
              ),
            ),
          ),
        ...children.expand((item) {
          final tiles = _tilesFor(
            item,
            tileSpacing: tileSpacing,
            inactiveColor: SoftErpTheme.navTile,
          );
          if (item.key == 'orders' && ordersShowcaseKey != null) {
            tiles[0] = Showcase(
              key: ordersShowcaseKey!,
              description:
                  'Manage and update client order statuses dynamically from the orders menu!',
              child: tiles[0],
            );
          }
          return tiles;
        }),
      ],
    );
  }
}

class _SidebarExpandableHeader extends StatelessWidget {
  const _SidebarExpandableHeader({
    required this.title,
    required this.compact,
    required this.isExpanded,
    required this.isSelected,
    required this.focusNode,
    required this.onTap,
    required this.onChevronTap,
    this.action,
  });

  final String title;
  final bool compact;
  final bool isExpanded;
  final bool isSelected;
  final FocusNode focusNode;
  final VoidCallback onTap;
  final VoidCallback onChevronTap;

  /// Drawn between the title and the chevron. Never in the compact rail,
  /// which has room for one icon and no label to sit beside.
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: focusNode,
      builder: (context, child) {
        final viewportWidth = MediaQuery.sizeOf(context).width;
        final labelSize = compact
            ? 12.5
            : viewportWidth < 1240
            ? 14.5
            : 16.0;
        final foreground = isSelected ? Colors.white : SoftErpTheme.textPrimary;

        return Material(
          color: Colors.transparent,
          child: InkWell(
            key: const ValueKey<String>('sidebar_tile_configurator'),
            focusNode: focusNode,
            canRequestFocus: true,
            borderRadius: BorderRadius.circular(compact ? 16 : 34),
            onTap: () {
              focusNode.requestFocus();
              onChevronTap();
            },
            child: Container(
              height: compact ? 42 : 56,
              padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 20),
              decoration: BoxDecoration(
                color: isSelected ? null : SoftErpTheme.navTile,
                gradient: isSelected ? SoftErpTheme.accentGradient : null,
                borderRadius: BorderRadius.circular(compact ? 16 : 34),
                boxShadow: isSelected ? SoftErpTheme.subtleShadow : const [],
              ),
              child: Row(
                children: [
                  if (compact)
                    Icon(Icons.tune_outlined, color: foreground, size: 18),
                  if (!compact) ...[
                    Expanded(
                      child: Text(
                        title == 'Configurator' ? 'Masters' : title,
                        // Ellipsis because the title no longer has the row to
                        // itself: with an action beside it, a narrow sidebar
                        // would otherwise paint the word past its own edge.
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: foreground,
                          fontWeight: FontWeight.w500,
                          fontSize: labelSize,
                        ),
                      ),
                    ),
                    if (action != null) ...[action!, const SizedBox(width: 10)],
                    GestureDetector(
                      key: const ValueKey<String>(
                        'sidebar_configurator_chevron',
                      ),
                      behavior: HitTestBehavior.opaque,
                      onTap: onChevronTap,
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: isSelected
                              ? const Color(0x33FFFFFF)
                              : SoftErpTheme.navTileChip,
                          shape: BoxShape.circle,
                        ),
                        child: AnimatedRotation(
                          turns: isExpanded ? 0.5 : 0.0,
                          duration: const Duration(milliseconds: 180),
                          curve: Curves.easeOutCubic,
                          child: Icon(
                            Icons.keyboard_arrow_down_rounded,
                            color: foreground,
                            size: 17,
                          ),
                        ),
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
}

class _SettingsPreferencesDialog extends StatefulWidget {
  const _SettingsPreferencesDialog();

  @override
  State<_SettingsPreferencesDialog> createState() =>
      _SettingsPreferencesDialogState();
}

/// Panes listed in the settings sidebar, in display order.
enum _SettingsPane {
  appearance,
  itemCreation,
  modules,
  storage,
  incomingFiles,
  workspaceData,
  syncHealth,
}

class _SettingsNavItem {
  const _SettingsNavItem({
    required this.pane,
    required this.label,
    required this.icon,
    required this.tint,
    this.keywords = const <String>[],
  });

  final _SettingsPane pane;
  final String label;
  final IconData icon;
  final Color tint;

  /// Extra terms the sidebar search matches on, so "stock" finds Modules and
  /// "reset" finds Workspace Data even though neither word is in the label.
  final List<String> keywords;

  bool matches(String query) {
    if (query.isEmpty) {
      return true;
    }
    return label.toLowerCase().contains(query) ||
        keywords.any((keyword) => keyword.contains(query));
  }
}

class _SettingsPreferencesDialogState
    extends State<_SettingsPreferencesDialog> {
  bool _isResetting = false;
  _SettingsPane _selectedPane = _SettingsPane.appearance;
  final TextEditingController _searchController = TextEditingController();

  /// Grouped exactly like macOS System Settings: separated blocks of rows
  /// rather than one long list.
  // A getter, not a static final: the tints are palette colours and must be
  // read in the mode that is showing.
  static List<List<_SettingsNavItem>> get _navGroups =>
      <List<_SettingsNavItem>>[
        <_SettingsNavItem>[
          _SettingsNavItem(
            pane: _SettingsPane.appearance,
            label: 'Appearance',
            icon: Icons.contrast_rounded,
            tint: SoftErpTheme.adaptFill(const Color(0xFF64748B)),
            keywords: <String>[
              'dark',
              'light',
              'theme',
              'mode',
              'colour',
              'color',
              'night',
              'system',
            ],
          ),
        ],
        <_SettingsNavItem>[
          _SettingsNavItem(
            pane: _SettingsPane.itemCreation,
            label: 'Item Creation',
            icon: Icons.inventory_2_outlined,
            tint: SoftErpTheme.adaptFill(const Color(0xFF3B82F6)),
            keywords: <String>[
              'item',
              'sections',
              'form',
              'image',
              'cad',
              'files',
              'variation',
              'machine',
              'die',
              'pipeline',
            ],
          ),
        ],
        <_SettingsNavItem>[
          _SettingsNavItem(
            pane: _SettingsPane.modules,
            label: 'Modules',
            icon: Icons.tune_rounded,
            tint: SoftErpTheme.adaptFill(const Color(0xFF8B5CF6)),
            keywords: <String>[
              'stock',
              'trading',
              'manufacturing',
              'service',
              'job work',
              'preferences',
              'workspace',
              'type',
              'layout',
              'cnc',
            ],
          ),
        ],
        <_SettingsNavItem>[
          _SettingsNavItem(
            pane: _SettingsPane.storage,
            label: 'Storage',
            icon: CupertinoIcons.floppy_disk,
            tint: SoftErpTheme.adaptFill(const Color(0xFF0EA5E9)),
            keywords: <String>[
              'disk',
              'space',
              'files',
              'folder',
              'location',
              'limit',
              'encrypted',
              'recovery',
            ],
          ),
        ],
        <_SettingsNavItem>[
          _SettingsNavItem(
            pane: _SettingsPane.incomingFiles,
            label: 'Incoming Files',
            icon: CupertinoIcons.tray_arrow_down,
            tint: SoftErpTheme.adaptFill(const Color(0xFF10B981)),
            keywords: <String>[
              'downloads',
              'folder',
              'watch',
              'upload',
              'whatsapp',
              'files',
            ],
          ),
        ],
        <_SettingsNavItem>[
          _SettingsNavItem(
            pane: _SettingsPane.workspaceData,
            label: 'Workspace Data',
            icon: Icons.dataset_outlined,
            tint: SoftErpTheme.adaptFill(const Color(0xFF7C3AED)),
            keywords: <String>[
              'reset',
              'clear',
              'wipe',
              'factory reset',
              'nuke',
            ],
          ),
        ],
        <_SettingsNavItem>[
          _SettingsNavItem(
            pane: _SettingsPane.syncHealth,
            label: 'Sync Health',
            icon: Icons.monitor_heart_outlined,
            tint: SoftErpTheme.successText,
            keywords: <String>[
              'sync',
              'health',
              'offline',
              'outbox',
              'ping',
              'latency',
              'replica',
              'version',
              'connection',
            ],
          ),
        ],
      ];

  @override
  void initState() {
    super.initState();
    // What the Marketplace has on decides some of the panes shown.
    MarketplaceStore.instance.addListener(_marketChanged);
    unawaited(MarketplaceStore.instance.load());
  }

  void _marketChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    MarketplaceStore.instance.removeListener(_marketChanged);
    _searchController.dispose();
    super.dispose();
  }

  /// A pane with no nav entry is invisible — it renders correctly and can
  /// never be opened. Workspace Data shipped that way once; this makes the next
  /// one fail loudly in debug instead of quietly going missing.
  static bool _everyPaneIsReachable() {
    final reachable = <_SettingsPane>{
      for (final group in _navGroups)
        for (final item in group) item.pane,
    };
    return reachable.length == _SettingsPane.values.length;
  }

  /// The panes this workspace has: one whose parts come from its orders has
  /// no Item Creation (owner, 2026-12-16); only a server kept on its own PC
  /// has Storage.
  static List<List<_SettingsNavItem>> get _shownNavGroups {
    final profile = ConfigService.instance.workspace;
    final itemForm = profile?.itemFormSettings ?? true;
    final storage = profile?.storageSettings ?? false;
    // The folder customers' files arrive in: where orders come from files
    // and the Marketplace's Watched Folder is on (owner, 2026-12-16).
    final incoming =
        (profile?.ordersFromFile ?? false) &&
        MarketplaceStore.instance.isOn(MarketplaceFeature.watchedFolder);
    bool shown(_SettingsNavItem item) => switch (item.pane) {
      _SettingsPane.itemCreation => itemForm,
      _SettingsPane.storage => storage,
      _SettingsPane.incomingFiles => incoming,
      _ => true,
    };
    return [
      for (final group in _navGroups)
        if (group.every(shown)) group,
    ];
  }

  List<List<_SettingsNavItem>> get _visibleNavGroups {
    assert(
      _everyPaneIsReachable(),
      'Every _SettingsPane needs a _SettingsNavItem, or it cannot be opened.',
    );
    final query = _searchController.text.trim().toLowerCase();
    if (query.isEmpty) {
      return _shownNavGroups;
    }
    return _shownNavGroups
        .map(
          (group) => group
              .where((item) => item.matches(query))
              .toList(growable: false),
        )
        .where((group) => group.isNotEmpty)
        .toList(growable: false);
  }

  /// Both Danger Zone actions used to fire on a single click. Clearing asks a
  /// plain yes/no; the factory reset makes you type the phrase, because it also
  /// destroys the accounts and there is no undo.
  Future<void> _confirmThenClear() async {
    final ok = await showConfirmDialog(
      context,
      title: 'Clear all business data?',
      message:
          'Every item, order, challan, inventory movement and log will be '
          'deleted. User accounts, roles and permissions are kept. This '
          'cannot be undone.',
      confirmLabel: 'Clear data',
    );
    if (!ok || !mounted) {
      return;
    }
    await _handleClear();
  }

  Future<void> _confirmThenFactoryReset() async {
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => const _FactoryResetConfirmDialog(),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await _handleFactoryReset();
  }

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

    // The replica first (the wipe left a hole in the changelog, so this takes
    // a fresh copy), then every provider the forms' dropdowns read.
    await refreshWorkspace(context);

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

  Future<void> _handleFactoryReset() async {
    setState(() {
      _isResetting = true;
    });
    final auth = context.read<AuthProvider>();
    final success = await auth.factoryResetDatabase();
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
            auth.errorMessage ?? 'Failed to factory reset database.',
          ),
        ),
      );
      return;
    }

    // Force logout since the user account was likely deleted.
    auth.logout();

    if (!mounted) return;

    showAppSnack(
      const SnackBar(
        content: Text('Factory reset complete. Please log in again.'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    final dialogWidth = math.min(920.0, math.max(360.0, screenSize.width - 64));
    final dialogHeight = math.min(
      624.0,
      math.max(420.0, screenSize.height - 96),
    );
    final isNarrow = dialogWidth < 640;

    return Dialog(
      backgroundColor: SoftErpTheme.cardSurface,
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.all(24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: isNarrow ? 208 : 244, child: _buildSidebar()),
            VerticalDivider(width: 1, color: SoftErpTheme.border),
            Expanded(child: _buildDetailPane()),
          ],
        ),
      ),
    );
  }

  Widget _buildSidebar() {
    final groups = _visibleNavGroups;
    return Container(
      color: SoftErpTheme.sectionSurface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 16, 12, 10),
            child: TextField(
              controller: _searchController,
              onChanged: (_) => setState(() {}),
              style: TextStyle(
                fontSize: 13,
                color: SoftErpTheme.textPrimary,
              ),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Search',
                hintStyle: TextStyle(
                  fontSize: 13,
                  color: SoftErpTheme.textSecondary,
                ),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  size: 17,
                  color: SoftErpTheme.textSecondary,
                ),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 34,
                  minHeight: 34,
                ),
                filled: true,
                fillColor: SoftErpTheme.cardSurface,
                contentPadding: const EdgeInsets.symmetric(vertical: 9),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide(color: SoftErpTheme.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide(color: SoftErpTheme.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide(color: SoftErpTheme.accent),
                ),
              ),
            ),
          ),
          Expanded(
            child: groups.isEmpty
                ? Center(
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        'No settings match your search.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          color: SoftErpTheme.textSecondary,
                        ),
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(10, 2, 10, 16),
                    itemCount: groups.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 14),
                    itemBuilder: (context, groupIndex) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final item in groups[groupIndex])
                            _SettingsNavRow(
                              item: item,
                              isSelected: _selectedPane == item.pane,
                              onTap: () =>
                                  setState(() => _selectedPane = item.pane),
                            ),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildDetailPane() {
    final activeItem = _navGroups
        .expand((group) => group)
        .firstWhere((item) => item.pane == _selectedPane);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 12, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  activeItem.label,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Close',
                onPressed: _isResetting
                    ? null
                    : () => Navigator.of(context).pop(),
                icon: Icon(
                  Icons.close_rounded,
                  size: 19,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _SettingsPaneHeader(
                  icon: activeItem.icon,
                  tint: activeItem.tint,
                  title: activeItem.label,
                  description: _paneDescription(_selectedPane),
                ),
                const SizedBox(height: 18),
                ..._paneContent(_selectedPane),
              ],
            ),
          ),
        ),
      ],
    );
  }

  String _paneDescription(_SettingsPane pane) {
    switch (pane) {
      case _SettingsPane.appearance:
        return 'Light or dark colours for Paper on this computer. Your '
            'choice is kept here and does not change anyone else\'s screen.';
      case _SettingsPane.itemCreation:
        return 'Choose which sections the item form shows when you create or '
            'edit an item.';
      case _SettingsPane.modules:
        return 'What kind of factory this server is for. It decides which '
            'screens everyone who signs in here sees.';
      case _SettingsPane.storage:
        return 'Where files are kept on this computer, and how much space '
            'they may take.';
      case _SettingsPane.incomingFiles:
        return 'The folder on this computer that customers\' files arrive '
            'in.';
      case _SettingsPane.workspaceData:
        return 'Wipe operational data. Users, sessions, permissions and '
            'audit data stay intact.';
      case _SettingsPane.syncHealth:
        return 'Whether this computer reaches the server, how far behind its '
            'copy is, what it is still waiting to send, and whether the app '
            'and server versions work together.';
    }
  }

  List<Widget> _paneContent(_SettingsPane pane) {
    switch (pane) {
      case _SettingsPane.appearance:
        return _buildAppearancePane();
      case _SettingsPane.itemCreation:
        return _buildItemCreationPane();
      case _SettingsPane.modules:
        return _buildModulesPane();
      case _SettingsPane.storage:
        final auth = context.read<AuthProvider>();
        return <Widget>[
          StoragePane(
            service: HttpStorageService(
              baseUrl: auth.baseUrl,
              token: () => auth.token,
            ),
          ),
        ];
      case _SettingsPane.incomingFiles:
        return const <Widget>[IncomingFolderSetting()];
      case _SettingsPane.workspaceData:
        return _buildWorkspaceDataPane();
      case _SettingsPane.syncHealth:
        return <Widget>[
          SyncHealthScreen(
            probe: context.read<SyncHealthProbe>(),
            embedded: true,
          ),
        ];
    }
  }

  List<Widget> _buildAppearancePane() {
    Widget choice(
      PaperThemeMode themeMode, {
      required ThemeMode value,
      required IconData icon,
      required String title,
      required String subtitle,
    }) {
      final picked = themeMode.mode == value;
      return Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey<String>('appearance_${PaperThemeMode.nameOf(value)}'),
          onTap: () => themeMode.mode = value,
          child: _SettingsRow(
            icon: icon,
            iconTint: SoftErpTheme.accentInk,
            title: title,
            subtitle: subtitle,
            trailing: Icon(
              picked
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 22,
              color: picked ? SoftErpTheme.accentInk : SoftErpTheme.textMuted,
            ),
          ),
        ),
      );
    }

    return <Widget>[
      Consumer<PaperThemeMode>(
        builder: (context, themeMode, _) => _SettingsGroup(
          title: 'Colours',
          children: <Widget>[
            choice(
              themeMode,
              value: ThemeMode.light,
              icon: Icons.light_mode_outlined,
              title: 'Light',
              subtitle: 'Dark text on light backgrounds.',
            ),
            choice(
              themeMode,
              value: ThemeMode.dark,
              icon: Icons.dark_mode_outlined,
              title: 'Dark',
              subtitle: 'Light text on dark backgrounds, easier at night.',
            ),
            choice(
              themeMode,
              value: ThemeMode.system,
              icon: Icons.brightness_auto_outlined,
              title: 'Same as this Mac',
              subtitle:
                  'Follows the computer\'s own light or dark setting, and '
                  'changes when it does.',
            ),
          ],
        ),
      ),
    ];
  }

  List<Widget> _buildItemCreationPane() {
    return <Widget>[
      Padding(
        padding: EdgeInsets.only(left: 4, bottom: 8),
        child: Text(
          'FORM SECTIONS',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.8,
            color: SoftErpTheme.textSecondary,
          ),
        ),
      ),
      Padding(
        padding: EdgeInsets.only(left: 4, bottom: 12),
        child: Text(
          'Choose what the item form asks for. Applies to every new item you '
          'create, on every screen, for your account only.',
          style: TextStyle(
            fontSize: 12,
            height: 1.4,
            color: SoftErpTheme.textSecondary,
          ),
        ),
      ),
      ItemFormSectionsEditor(),
    ];
  }

  List<Widget> _buildModulesPane() {
    return <Widget>[
      ListenableBuilder(
        listenable: WorkspaceStore.instance,
        builder: (context, _) => _buildWorkspaceTypeGroup(),
      ),
    ];
  }

  /// Read-only view of the workspace profile assigned to this database when it
  /// was provisioned (`WORKSPACE_MODE` / `set-workspace-mode.js`). Never toggled
  /// inside the client app.
  Widget _buildWorkspaceTypeGroup() {
    final store = WorkspaceStore.instance;
    final setting = store.setting;
    final profile = store.profile;
    final dbId = setting?.dbId;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingsGroup(
          title: 'Workspace type',
          children: <Widget>[
            _SettingsRow(
              key: ValueKey<String>('workspace_type_${profile.mode}'),
              roomy: true,
              icon: profile.mode == WorkspaceProfile.cnc.mode
                  ? Icons.view_in_ar_outlined
                  : Icons.factory_outlined,
              iconTint: SoftErpTheme.accentInk,
              title: profile.label,
              subtitle: dbId == null
                  ? profile.summary
                  : '${profile.summary}\nDatabase: $dbId',
              trailing: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: SoftErpTheme.accentSurface,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  'Active',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: SoftErpTheme.accentInk,
                  ),
                ),
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(left: 4, top: 10, right: 4),
          child: Text(
            store.typeIsUnknownHere
                ? 'This database is set to a workspace type this version of '
                      'the app does not know (“${setting!.mode}”). Every '
                      'screen is shown until the app is updated.'
                : setting == null
                ? 'This database did not report a workspace type. Showing the '
                      'default Manufacturing layout.'
                : 'Set for this database on the server. Each client database '
                      'keeps its own workspace type and data.',
            key: const ValueKey<String>('workspace_type_note'),
            style: TextStyle(
              fontSize: 14,
              height: 1.4,
              color: SoftErpTheme.textSecondary,
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _buildWorkspaceDataPane() {
    final isSuperAdmin =
        context.watch<AuthProvider>().user?.isSuperAdmin ?? false;

    return <Widget>[
      _SettingsGroup(
        title: 'Danger Zone',
        children: <Widget>[
          _SettingsRow(
            icon: Icons.cleaning_services_outlined,
            iconTint: SoftErpTheme.adaptInk(const Color(0xFFEF4444)),
            title: 'Clear Data',
            subtitle:
                'Wipes business records but keeps user accounts and '
                'permissions. Leaves only the minimum app baseline in place.',
            trailing: FilledButton(
              onPressed: _isResetting ? null : _confirmThenClear,
              style: FilledButton.styleFrom(
                backgroundColor: SoftErpTheme.accent,
                foregroundColor: Colors.white,
                minimumSize: const Size(88, 34),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9),
                ),
              ),
              child: Text(_isResetting ? 'Working…' : 'Clear'),
            ),
          ),
          // Factory reset deletes every row in every table, user accounts
          // included — only the material master (reference data, not
          // workspace data) survives. The backend already refuses anyone
          // below super_admin;
          // this keeps the control itself out of an admin's Settings rather
          // than offering a button that can only 403.
          if (isSuperAdmin)
            _SettingsRow(
              icon: Icons.restart_alt_rounded,
              iconTint: SoftErpTheme.adaptInk(const Color(0xFFB91C1C)),
              title: 'Factory Reset',
              subtitle:
                  'Deletes every record in the database, user accounts '
                  'included, and signs you out. Super admin only. This cannot '
                  'be undone.',
              trailing: FilledButton(
                onPressed: _isResetting ? null : _confirmThenFactoryReset,
                style: FilledButton.styleFrom(
                  backgroundColor: SoftErpTheme.adaptFill(Colors.red.shade700),
                  foregroundColor: Colors.white,
                  minimumSize: const Size(88, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9),
                  ),
                ),
                child: Text(_isResetting ? 'Working…' : 'Reset'),
              ),
            ),
        ],
      ),
    ];
  }
}

/// One row in the settings sidebar: macOS-style colored icon tile + label.
class _SettingsNavRow extends StatelessWidget {
  const _SettingsNavRow({
    required this.item,
    required this.isSelected,
    required this.onTap,
  });

  final _SettingsNavItem item;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: isSelected ? SoftErpTheme.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            child: Row(
              children: [
                _SettingsIconTile(icon: item.icon, tint: item.tint, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: isSelected
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: isSelected
                          ? SoftErpTheme.accentInk
                          : SoftErpTheme.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Rounded square icon chip used by both the sidebar and the detail rows.
class _SettingsIconTile extends StatelessWidget {
  const _SettingsIconTile({
    required this.icon,
    required this.tint,
    this.size = 28,
  });

  final IconData icon;
  final Color tint;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: tint,
        borderRadius: BorderRadius.circular(size * 0.26),
      ),
      child: Icon(icon, size: size * 0.62, color: Colors.white),
    );
  }
}

/// The big icon + title + blurb block at the top of a detail pane.
class _SettingsPaneHeader extends StatelessWidget {
  const _SettingsPaneHeader({
    required this.icon,
    required this.tint,
    required this.title,
    required this.description,
  });

  final IconData icon;
  final Color tint;
  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
      decoration: BoxDecoration(
        color: SoftErpTheme.sectionSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Column(
        children: [
          _SettingsIconTile(icon: icon, tint: tint, size: 46),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w800,
              color: SoftErpTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            description,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.45,
              color: SoftErpTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

/// A macOS-style grouped card: rows stacked inside one rounded surface with
/// hairline dividers between them, under an optional uppercase caption.
class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({required this.children, this.title});

  final List<Widget> children;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var index = 0; index < children.length; index++) {
      if (index > 0) {
        rows.add(
          Divider(
            height: 1,
            thickness: 1,
            indent: 54,
            color: SoftErpTheme.border,
          ),
        );
      }
      rows.add(children[index]);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title != null) ...[
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Text(
              title!.toUpperCase(),
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.8,
                color: SoftErpTheme.textSecondary,
              ),
            ),
          ),
        ],
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: SoftErpTheme.cardSurface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: SoftErpTheme.border),
          ),
          child: Column(children: rows),
        ),
      ],
    );
  }
}

/// One row inside a [_SettingsGroup]: icon, title, blurb, and the control that
/// acts on it (a switch or a button).
class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    super.key,
    required this.icon,
    required this.iconTint,
    required this.title,
    this.subtitle,
    this.trailing,
    this.roomy = false,
  });

  final IconData icon;
  final Color iconTint;
  final String title;
  final String? subtitle;
  final Widget? trailing;

  /// Larger type, for rows people read rather than glance at.
  final bool roomy;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          _SettingsIconTile(icon: icon, tint: iconTint),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: roomy ? 15 : 13.5,
                    fontWeight: FontWeight.w700,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    subtitle!,
                    style: TextStyle(
                      fontSize: roomy ? 14 : 12,
                      height: 1.4,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 12), trailing!],
        ],
      ),
    );
  }
}

class _SidebarTile extends StatelessWidget {
  const _SidebarTile({
    required this.item,
    required this.isSelected,
    required this.focusNode,
    required this.onTap,
    required this.compact,
    Color? inactiveColor,
    this.isExpanded,
    this.onChevronTap,
    this.onTapAlsoExpands = false,
    this.indented = false,
  }) : _inactiveColor = inactiveColor;

  final _SidebarItemData item;
  final bool isSelected;
  final FocusNode focusNode;
  final VoidCallback onTap;
  final bool compact;
  // Null = the palette's navTile, read at build so it follows dark mode.
  final Color? _inactiveColor;
  Color get inactiveColor => _inactiveColor ?? SoftErpTheme.navTile;

  /// Whether this entry's children are showing. Null when it has none, which
  /// is also what decides whether a chevron is drawn at all.
  final bool? isExpanded;

  /// Opens or closes the children without going anywhere.
  final VoidCallback? onChevronTap;

  /// Whether tapping the row should open the children as well as navigate.
  final bool onTapAlsoExpands;

  /// Drawn as one of another entry's children.
  final bool indented;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: focusNode,
      builder: (context, child) {
        final viewportWidth = MediaQuery.sizeOf(context).width;
        final labelSize = compact
            ? 12.5
            : viewportWidth < 1240
            ? 14.5
            : 16.0;
        final reason = item.disabledReason;
        final foreground = reason != null
            ? SoftErpTheme.textSecondary
            : isSelected
            ? Colors.white
            : SoftErpTheme.textPrimary;

        final tile = Material(
          color: Colors.transparent,
          child: InkWell(
            key: ValueKey<String>('sidebar_tile_${item.key}'),
            focusNode: focusNode,
            canRequestFocus: true,
            borderRadius: BorderRadius.circular(compact ? 16 : 34),
            onTap: reason != null ? null : () {
              focusNode.requestFocus();
              onTap();
              if (onTapAlsoExpands && isExpanded == false) {
                onChevronTap?.call();
              }
            },
            child: Container(
              // A child row is shorter and set in from its parent. The label
              // keeps the parent's size — the user reads these, and small type
              // is the first thing they complain about.
              height: compact
                  ? 42
                  : indented
                  ? 46
                  : 56,
              padding: EdgeInsets.only(
                // A child's bubble is itself set in (see _tilesFor), so its
                // text needs no extra inset.
                left: compact
                    ? 12
                    : indented
                    ? 16
                    : 20,
                right: compact ? 12 : 20,
              ),
              decoration: BoxDecoration(
                color: isSelected ? null : inactiveColor,
                gradient: isSelected ? SoftErpTheme.accentGradient : null,
                borderRadius: BorderRadius.circular(compact ? 16 : 34),
                boxShadow: isSelected ? SoftErpTheme.subtleShadow : const [],
              ),
              child: Row(
                mainAxisAlignment: compact
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                children: [
                  if (compact) ...[
                    if (item.key == 'insights')
                      Image.asset('assets/sparkle.png', width: 20, height: 20)
                    else
                      Icon(item.icon, color: foreground, size: 18),
                  ] else ...[
                    if (indented)
                      Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: Icon(item.icon, color: foreground, size: 16),
                      ),
                    Expanded(
                      child: Text(
                        item.label,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: foreground,
                          fontWeight: FontWeight.w500,
                          fontSize: labelSize,
                        ),
                      ),
                    ),
                    if (isExpanded != null)
                      InkWell(
                        key: ValueKey<String>('sidebar_chevron_${item.key}'),
                        onTap: onChevronTap,
                        borderRadius: BorderRadius.circular(999),
                        child: Tooltip(
                          message: isExpanded!
                              ? 'Hide what is under ${item.label}'
                              : 'Show what is under ${item.label}',
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: AnimatedRotation(
                              turns: isExpanded! ? 0.5 : 0,
                              duration: const Duration(milliseconds: 180),
                              child: Icon(
                                Icons.keyboard_arrow_down_rounded,
                                color: foreground,
                                size: 20,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        );
        return reason == null
            ? tile
            : Tooltip(message: reason, child: tile);
      },
    );
  }
}

/// A sidebar button being dragged: its section, so another section's
/// buttons do not take it.
class _SidebarMove {
  const _SidebarMove(this.section, this.key);
  final String section;
  final String key;
}

/// The sidebar's "Rearrange" button, and "Reset order" once someone has.
class _ArrangeSidebarBar extends StatelessWidget {
  const _ArrangeSidebarBar({
    required this.arranging,
    required this.customised,
    required this.onToggle,
    required this.onReset,
  });

  final bool arranging;
  final bool customised;
  final VoidCallback onToggle;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final style = TextButton.styleFrom(
      foregroundColor: arranging
          ? SoftErpTheme.accent
          : SoftErpTheme.textSecondary,
      textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.only(top: 6),
      // Wraps rather than overflows: at the sidebar's narrowest the two
      // buttons do not fit on one line.
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: 4,
        children: [
          if (arranging && customised)
            TextButton.icon(
              key: const ValueKey<String>('sidebar_arrange_reset'),
              style: style,
              onPressed: onReset,
              icon: const Icon(Icons.restart_alt_rounded, size: 18),
              label: const Text('Reset order'),
            ),
          Tooltip(
            message: arranging
                ? 'Done moving the sidebar buttons'
                : 'Move the sidebar buttons into your own order',
            child: TextButton.icon(
              key: const ValueKey<String>('sidebar_arrange_toggle'),
              style: style,
              onPressed: onToggle,
              icon: Icon(
                arranging ? Icons.check_rounded : Icons.drag_indicator_rounded,
                size: 18,
              ),
              label: Text(arranging ? 'Done' : 'Rearrange'),
            ),
          ),
        ],
      ),
    );
  }
}

/// The Onboarding entry: opens the item sheet (ItemMasterSheetScreen).
const String _onboardingKey = 'item_sheet';

class _SidebarItemData {
  const _SidebarItemData(
    this.key,
    this.label,
    this.icon, {
    this.children = const <_SidebarItemData>[],
    this.disabledReason,
  });

  final String key;
  final String label;
  final IconData icon;

  /// Why it can't be used now: drawn greyed with this as its tooltip, not
  /// hidden — a control that disappears reads as a missing feature.
  final String? disabledReason;

  /// Destinations that belong under this one, drawn indented beneath it.
  ///
  /// One level deep on purpose. Items, Item Groups and Item Sets are three
  /// masters over one catalogue and reading them as a family is the point; a
  /// general tree here would just invite a sidebar nobody can scan.
  final List<_SidebarItemData> children;

  /// This entry with only the children [keep] passes; itself when all do.
  _SidebarItemData keepingChildren(bool Function(_SidebarItemData) keep) {
    if (children.every(keep)) return this;
    return _SidebarItemData(
      key,
      label,
      icon,
      children: [
        for (final child in children)
          if (keep(child)) child,
      ],
      disabledReason: disabledReason,
    );
  }
}

/// Factory reset is the one irreversible control in the app: it deletes every
/// row in every table, accounts included; only the material master is kept.
/// A yes/no is too easy to click through, so the phrase has to be typed
/// exactly.
class _FactoryResetConfirmDialog extends StatefulWidget {
  const _FactoryResetConfirmDialog();

  @override
  State<_FactoryResetConfirmDialog> createState() =>
      _FactoryResetConfirmDialogState();
}

class _FactoryResetConfirmDialogState
    extends State<_FactoryResetConfirmDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void initState() {
    super.initState();
    _controller.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool get _matches =>
      _controller.text.trim() == AuthApi.factoryResetConfirmation;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      icon: Icon(Icons.warning_amber_rounded, color: SoftErpTheme.adaptInk(Colors.red.shade700)),
      title: const Text('Factory reset this workspace?'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'This deletes every record in the database — items, orders, '
              'challans, inventory, logs and every user account except the '
              'bootstrapped super admin. Registered materials (the material '
              'master) are kept. You will be signed out.',
              style: TextStyle(height: 1.45),
            ),
            const SizedBox(height: 10),
            const Text(
              'There is no undo and no backup is taken.',
              style: TextStyle(fontWeight: FontWeight.w700, height: 1.45),
            ),
            const SizedBox(height: 16),
            Text(
              'Type ${AuthApi.factoryResetConfirmation} to confirm:',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _controller,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(
                isDense: true,
                hintText: AuthApi.factoryResetConfirmation,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onSubmitted: (_) {
                if (_matches) Navigator.of(context).pop(true);
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: SoftErpTheme.adaptFill(Colors.red.shade700),
            foregroundColor: Colors.white,
          ),
          onPressed: _matches ? () => Navigator.of(context).pop(true) : null,
          child: const Text('Erase everything'),
        ),
      ],
    );
  }
}
