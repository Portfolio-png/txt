import 'package:flutter/material.dart';
import 'package:core_erp/core/navigation/app_navigation.dart';
import 'package:core_erp/core/services/config_service.dart';
import 'package:core_erp/core/workspace/workspace_store.dart';

/// Ctrl+Tab's walk, in the sidebar's own order. Every key here has a tile:
/// this used to list Telemetry and Machine Groups (no tile, so Ctrl+Tab landed
/// on screens the sidebar cannot show) and leave out People entirely.
const List<String> kSidebarNavigationOrder = <String>[
  'dashboard',
  'quotes',
  'orders',
  'work_orders',
  'delivery_challans',
  'inventory',
  'production',
  'insights',
  'jobs',
  'pm',
  'action_center',
  'configurator_employees',
  'configurator_clients',
  'configurator_vendors',
  'configurator_suppliers',
  'configurator_items',
  'configurator_groups',
  'configurator_sets',
  'configurator_units',
  'configurator_materials',
  'configurator_rivets',
  'configurator_springs',
  'configurator_machines',
  'configurator_dies',
  'production_pipelines',
  'configurator_pipelines',
];

const Set<String> kConfiguratorNavigationKeys = <String>{
  'configurator',
  'configurator_employees',
  'configurator_clients',
  'configurator_vendors',
  'configurator_suppliers',
  'configurator_items',
  'configurator_groups',
  'configurator_sets',
  'configurator_units',
  'configurator_materials',
  'configurator_rivets',
  'configurator_springs',
  'configurator_machines',
  'configurator_machine_groups',
  'configurator_dies',
  'production_pipelines',
  'configurator_pipelines',
};

const List<String> kPrimaryTabNavigationKeys = <String>[
  'dashboard',
  'orders',
  'delivery_challans',
  'inventory',
  'production',
  'insights',
  'jobs',
  'telemetry',
  'pm',
  'configurator',
];

int primaryTabIndexForKey(String key) {
  return switch (key) {
    'dashboard' => 0,
    'orders' => 1,
    'delivery_challans' || 'challan_invoice_report' => 2,
    'inventory' || 'inventory_scan' => 3,
    'production' => 4,
    'insights' => 5,
    'jobs' => 6,
    'telemetry' => 7,
    'pm' => 8,
    _ when kConfiguratorNavigationKeys.contains(key) => 9,
    _ => -1,
  };
}

String? primaryTabKeyForIndex(int index) {
  return switch (index) {
    0 => 'dashboard',
    1 => 'orders',
    2 => 'delivery_challans',
    3 => 'inventory',
    4 => 'production',
    5 => 'insights',
    6 => 'jobs',
    7 => 'telemetry',
    8 => 'pm',
    9 => 'configurator',
    _ => null,
  };
}

class NavigationProvider extends ChangeNotifier implements AppNavigation {
  /// Opens on [initialKey], or on the screen this workspace lands on
  /// (Inventory, unless its type says another: doc 19).
  NavigationProvider({String? initialKey, Listenable? workspace})
    : _selectedKey = initialKey ?? ConfigService.instance.landingKey,
      _workspace = workspace ?? WorkspaceStore.instance {
    _workspace.addListener(_onWorkspaceChanged);
  }

  final Listenable _workspace;

  /// The workspace type arrived or was changed: every screen it shows may be
  /// different now. Someone standing on a screen it no longer has is moved to
  /// the one it lands on, and the sidebar and shell redraw either way.
  void _onWorkspaceChanged() {
    final config = ConfigService.instance;
    if (!config.isNavKeyAllowed(_selectedKey)) {
      _selectedKey = _landingKey(config);
      _skipNextContentTransition = true;
    }
    notifyListeners();
  }

  static String _landingKey(ConfigService config) {
    if (config.isNavKeyAllowed(config.landingKey)) return config.landingKey;
    for (final key in kSidebarNavigationOrder) {
      if (config.isNavKeyAllowed(key)) return key;
    }
    return 'dashboard';
  }

  String _selectedKey;
  int _topStripSearchTextRevision = 0;
  String _pendingTopStripSearchText = '';
  final FocusNode topStripSearchFocusNode = FocusNode(
    debugLabel: 'top_strip_search',
  );

  String get selectedKey => _selectedKey;
  int get currentTabIndex => primaryTabIndexForKey(_selectedKey);
  int get topStripSearchTextRevision => _topStripSearchTextRevision;
  bool _skipNextContentTransition = false;
  bool _isSidebarVisible = true;
  bool get isSidebarVisible => _isSidebarVisible;

  void toggleSidebar() {
    _isSidebarVisible = !_isSidebarVisible;
    notifyListeners();
  }

  /// The one way to another screen: sidebar tiles, tab shortcuts, Action
  /// Center links and every screen-to-screen jump end here. So this is where
  /// a screen the workspace does not have is refused — hiding its tile alone
  /// left it one shortcut away.
  @override
  void select(String key, {bool skipTransition = false}) {
    if (_selectedKey == key) {
      return;
    }
    if (!ConfigService.instance.isNavKeyAllowed(key)) {
      return;
    }
    if (skipTransition) {
      _skipNextContentTransition = true;
    }
    _selectedKey = key;
    notifyListeners();
  }

  /// The sidebar's buttons top to bottom, as this person arranged them; set
  /// by the sidebar as it draws. Kept while the sidebar is hidden.
  List<String> sidebarOrder = kSidebarNavigationOrder;

  /// Ctrl+Tab: the button below the one selected, Ctrl+Shift+Tab the one
  /// above, round again at the ends.
  void selectRelativeSidebarItem({bool reverse = false}) {
    // Skips what this workspace has switched off, the way the sidebar hides
    // it — landing there showed the Dashboard under a tile nobody could see.
    final order = [
      for (final key in sidebarOrder)
        if (ConfigService.instance.isNavKeyAllowed(key)) key,
    ];
    if (order.isEmpty) return;
    final at = order.indexOf(_selectedKey);
    // A screen with no button of its own: from the end being walked away from.
    final next = at < 0
        ? (reverse ? order.length - 1 : 0)
        : (at + (reverse ? -1 : 1)) % order.length;
    select(order[next], skipTransition: true);
  }

  void setTab(int index, {bool skipTransition = false}) {
    final key = primaryTabKeyForIndex(index);
    if (key == null) {
      return;
    }
    select(key, skipTransition: skipTransition);
  }

  bool consumeSkipNextContentTransition() {
    final shouldSkip = _skipNextContentTransition;
    _skipNextContentTransition = false;
    return shouldSkip;
  }

  void focusTopStripSearch() {
    topStripSearchFocusNode.requestFocus();
  }

  void typeIntoTopStripSearch(String text) {
    if (text.isEmpty) {
      focusTopStripSearch();
      return;
    }
    _pendingTopStripSearchText += text;
    _topStripSearchTextRevision += 1;
    focusTopStripSearch();
    notifyListeners();
  }

  String consumePendingTopStripSearchText() {
    final text = _pendingTopStripSearchText;
    _pendingTopStripSearchText = '';
    return text;
  }

  @override
  void dispose() {
    _workspace.removeListener(_onWorkspaceChanged);
    topStripSearchFocusNode.dispose();
    super.dispose();
  }
}
