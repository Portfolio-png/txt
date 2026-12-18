import 'dart:convert';

import 'package:core_erp/app/preferences/preferences_provider.dart';
import 'package:core_erp/core/navigation/app_navigation.dart';
import 'package:core_erp/core/services/config_service.dart';
import 'package:core_erp/core/sync/sync_health.dart';
import 'package:core_erp/core/theme/paper_theme_mode.dart';
import 'package:core_erp/core/workspace/workspace_profile.dart';
import 'package:core_erp/core/workspace/workspace_store.dart';
import 'package:core_erp/features/auth/domain/auth_user.dart';
import 'package:core_erp/features/auth/presentation/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:paper/app/shell/app_sidebar.dart';
import 'package:paper/app/shell/navigation_provider.dart';
import 'package:provider/provider.dart';
import 'package:core_erp/features/marketplace/data/marketplace_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The workspace type on the desktop (doc 19): one build, and the server says
/// which kind of factory it is for.
///
/// Two promises are held here. To the first client: on a manufacturing server
/// every screen, tile and shortcut is where it was. To the next: a screen the
/// type does not have cannot be reached at all — not by its tile, a tab
/// shortcut, an Action Center link or a jump from another screen.

const Map<String, dynamic> _manufacturing = <String, dynamic>{
  'mode': 'manufacturing',
  'dbId': 'db_mfg',
  'flags': <String, dynamic>{},
  'version': 1,
};
const Map<String, dynamic> _cnc = <String, dynamic>{
  'mode': 'cnc',
  'dbId': 'db_cnc',
  'flags': <String, dynamic>{},
  'version': 2,
};

/// The module tiles as they have always been, in order.
const List<String> _moduleTiles = <String>[
  'dashboard',
  'orders',
  'delivery_challans',
  'inventory',
  'production',
  'insights',
  'jobs',
  'pm',
  'action_center',
];

class _FakeAuth extends AuthProvider {
  _FakeAuth({required this.role}) : super(baseUrl: 'http://localhost:0');

  final String role;

  @override
  AuthUser? get user => AuthUser(
        id: 1,
        name: 'Tester',
        email: 'tester@example.test',
        role: role,
        permissions: const <String>[],
        isActive: true,
      );

  @override
  bool can(String permissionKey) => true;
}

SyncHealthProbe _probe() => SyncHealthProbe(
      client: MockClient((_) async => http.Response(jsonEncode(<String, dynamic>{'changelogHead': 1}), 200)),
      baseUrl: 'http://srv',
      appVersion: () async => '1.0.0+1',
    );

/// The sidebar tiles on screen, by destination key.
Set<String> _tiles(WidgetTester tester) => <String>{
      for (final widget in tester.widgetList<InkWell>(find.byType(InkWell)))
        if (widget.key case ValueKey<String>(value: final key) when key.startsWith('sidebar_tile_'))
          key.substring('sidebar_tile_'.length),
    };

Future<({NavigationProvider navigation, _FakeAuth auth})> _pumpSidebar(
  WidgetTester tester, {
  String role = 'super_admin',
  String? initialKey,
}) async {
  tester.view.physicalSize = const Size(1600, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final navigation = NavigationProvider(initialKey: initialKey);
  final auth = _FakeAuth(role: role);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<PaperThemeMode>(create: (_) => PaperThemeMode()),
        ChangeNotifierProvider<NavigationProvider>.value(value: navigation),
        Provider<AppNavigation>(create: (_) => AppNavigationWrapper(navigation)),
        ChangeNotifierProvider<AuthProvider>.value(value: auth),
        ChangeNotifierProvider<PreferencesProvider>(create: (_) => PreferencesProvider()),
        Provider<SyncHealthProbe>(create: (_) => _probe()),
      ],
      child: const MaterialApp(
        home: Scaffold(body: SizedBox(width: 300, height: 2400, child: AppSidebar(compact: false))),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (navigation: navigation, auth: auth);
}

Future<void> _openModules(WidgetTester tester) async {
  await tester.tap(find.text('Settings &\nPreferences'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Modules'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ConfigService.instance.loadDefaults();
    WorkspaceStore.instance.reset();
    MarketplaceStore.instance.debugReset();
  });

  tearDown(WorkspaceStore.instance.reset);

  group('the gate', () {
    test('a manufacturing server reaches every screen the sidebar walks', () {
      WorkspaceStore.instance.apply(_manufacturing);
      final navigation = NavigationProvider();
      addTearDown(navigation.dispose);
      expect(navigation.selectedKey, 'inventory');
      for (final key in kSidebarNavigationOrder) {
        if (WorkspaceProfile.allOptInNavKeys.contains(key)) continue;
        navigation.select(key);
        expect(navigation.selectedKey, key);
      }
      navigation.select('quotes');
      expect(navigation.selectedKey, isNot('quotes'));
      navigation.select('work_orders');
      expect(navigation.selectedKey, isNot('work_orders'));
      for (var tab = 0; tab <= 9; tab += 1) {
        navigation.setTab(tab);
        expect(navigation.selectedKey, primaryTabKeyForIndex(tab));
      }
    });

    test('a hidden screen is not reached by select, a tab shortcut or another screen', () {
      WorkspaceStore.instance.apply(_cnc);
      final navigation = NavigationProvider();
      addTearDown(navigation.dispose);
      // Lands where this type lands.
      expect(navigation.selectedKey, 'orders');
      var told = 0;
      navigation.addListener(() => told += 1);

      // Quotes too (owner, 2026-12-14: 'remove quotes tab').
      for (final key in <String>{...WorkspaceProfile.cnc.hiddenNavKeys, 'quotes'}) {
        navigation.select(key);
        expect(navigation.selectedKey, 'orders', reason: key);
      }
      // Ctrl+4 is Inventory, Ctrl+5 Production.
      navigation.setTab(3);
      navigation.setTab(4);
      expect(navigation.selectedKey, 'orders');
      // What Action Center links and screen-to-screen jumps go through.
      AppNavigationWrapper(navigation).select('inventory');
      AppNavigationWrapper(navigation).select('production');
      expect(navigation.selectedKey, 'orders');
      expect(told, 0, reason: 'a refused move redraws nothing');

      navigation.setTab(2);
      expect(navigation.selectedKey, 'delivery_challans');
      navigation.select('configurator_items');
      expect(navigation.selectedKey, 'configurator_items');
    });

    test('Ctrl+Tab walks only what this type shows', () {
      WorkspaceStore.instance.apply(_cnc);
      final navigation = NavigationProvider();
      addTearDown(navigation.dispose);
      final seen = <String>{navigation.selectedKey};
      for (var step = 0; step < kSidebarNavigationOrder.length; step += 1) {
        navigation.selectRelativeSidebarItem();
        seen.add(navigation.selectedKey);
      }
      expect(seen.intersection(<String>{...WorkspaceProfile.cnc.hiddenNavKeys, 'quotes'}), isEmpty);
      expect(seen, containsAll(<String>['work_orders', 'orders', 'delivery_challans', 'configurator_items', 'configurator_machines']));
    });

    test('someone standing on a screen the new type lacks is moved to its landing', () {
      WorkspaceStore.instance.apply(_manufacturing);
      final navigation = NavigationProvider();
      addTearDown(navigation.dispose);
      navigation.select('production');
      var told = 0;
      navigation.addListener(() => told += 1);

      WorkspaceStore.instance.apply(_cnc);
      expect(navigation.selectedKey, 'orders');
      expect(told, 1);

      // On a screen both types have, nobody is moved.
      navigation.select('delivery_challans');
      WorkspaceStore.instance.apply(<String, dynamic>{..._manufacturing, 'version': 3});
      expect(navigation.selectedKey, 'delivery_challans');
    });

    test('a navigation provider thrown away stops listening', () {
      final navigation = NavigationProvider();
      navigation.dispose();
      // Would throw "used after being disposed" if it still listened.
      WorkspaceStore.instance.apply(_cnc);
    });
  });

  group('the sidebar', () {
    testWidgets('a manufacturing server shows the tiles it always did', (tester) async {
      await _pumpSidebar(tester);
      final before = _tiles(tester);
      expect(before, containsAll(_moduleTiles));

      WorkspaceStore.instance.apply(_manufacturing);
      await tester.pumpAndSettle();
      expect(_tiles(tester), before);
    });

    testWidgets('the CNC type takes its hidden tiles away, live, and keeps the rest', (tester) async {
      final shell = await _pumpSidebar(tester);
      final before = _tiles(tester);
      expect(before, contains('configurator_sets'), reason: 'Items opens with its children showing');

      WorkspaceStore.instance.apply(_cnc);
      await tester.pumpAndSettle();
      final after = _tiles(tester);
      expect(
        after,
        <String>{
          ...before.difference(WorkspaceProfile.cnc.hiddenNavKeys),
          ...WorkspaceProfile.cnc.optInNavKeys,
        },
      );
      expect(after, containsAll(<String>['work_orders', 'orders', 'delivery_challans', 'action_center', 'configurator_items', 'configurator_groups']));
      expect(after.intersection(<String>{'inventory', 'production', 'insights', 'jobs', 'configurator_sets', 'configurator_dies'}), isEmpty);
      // The PM tab shows other ways to lay a CNC order out (owner,
      // 2026-12-12: "make a PM tab for this as well"). Taking an order in
      // is New Order on the Orders screen, not a screen of its own.
      expect(after, contains('pm'));
      // There PM is the Marketplace (owner, 2026-12-16: "instead of PM, call
      // it marketplace"); manufacturing keeps PM.
      expect(find.text('Marketplace'), findsOneWidget);
      expect(find.text('PM'), findsNothing);
      expect(after, isNot(contains('order_intake')));
      expect(after, isNot(contains('quotes')));
      expect(shell.navigation.selectedKey, 'orders', reason: 'moved off Inventory');
      // Owner, 2026-12-15: pipelines first, then machines, then the workforce.
      double top(String key) => tester
          .getTopLeft(find.byKey(ValueKey<String>('sidebar_tile_$key')))
          .dy;
      final tops = WorkspaceProfile.cnc.mastersOrder.map(top).toList();
      expect(tops, List<double>.of(tops)..sort());
      expect(top('configurator_pipelines'), lessThan(top('configurator_materials')));

      // And back: nothing was removed, only not drawn.
      WorkspaceStore.instance.apply(<String, dynamic>{..._manufacturing, 'version': 3});
      await tester.pumpAndSettle();
      expect(_tiles(tester), before);
      expect(find.text('PM'), findsOneWidget);
      expect(find.text('Marketplace'), findsNothing);
    });

    testWidgets('each type keeps its own button order', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        // Manufacturing's order, as kept before workspace types: same key.
        'sidebar_order.modules.u1': <String>['orders', 'dashboard'],
        'sidebar_order.modules.cnc.u1': <String>['delivery_challans', 'orders', 'dashboard'],
      });
      WorkspaceStore.instance.apply(_manufacturing);
      await _pumpSidebar(tester);
      double top(String key) => tester.getTopLeft(find.byKey(ValueKey<String>('sidebar_tile_$key'))).dy;
      expect(top('orders'), lessThan(top('dashboard')));
      expect(top('dashboard'), lessThan(top('delivery_challans')));

      WorkspaceStore.instance.apply(_cnc);
      await tester.pumpAndSettle();
      expect(top('delivery_challans'), lessThan(top('orders')));
      expect(top('orders'), lessThan(top('dashboard')));
    });
  });

  group('Settings › Modules', () {
    testWidgets('shows the active database workspace profile read-only with no switcher', (tester) async {
      WorkspaceStore.instance.apply(_cnc);
      await _pumpSidebar(tester);
      await _openModules(tester);

      expect(find.text('CNC job shop'), findsOneWidget);
      expect(find.textContaining('Database: db_cnc'), findsOneWidget);
      expect(find.text('Active'), findsOneWidget);
      expect(find.text('Manufacturing'), findsNothing);
      expect(find.textContaining('Change for everyone'), findsNothing);

      final note = tester.widget<Text>(find.byKey(const ValueKey<String>('workspace_type_note'))).data!;
      expect(note, contains('Set for this database on the server'));

      // The four old switches did nothing and are gone (owner, 2026-12-16).
      expect(find.byType(Switch), findsNothing);
      expect(find.text('Set by workspace type'), findsNothing);
      // So is Item Creation, here only: a CNC shop's parts come from orders.
      expect(find.text('Item Creation'), findsNothing);
      // Its server runs on its own PC, so it has Storage.
      expect(find.text('Storage'), findsOneWidget);
      // The folder customers' files arrive in: only with the Marketplace's
      // Watched Folder on.
      expect(find.text('Incoming Files'), findsNothing);
    });

    testWidgets('the Marketplace\'s Watched Folder brings Incoming Files where orders come from files', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        MarketplaceStore.prefsKey: <String>['watched_folder'],
      });
      MarketplaceStore.instance.debugReset();
      WorkspaceStore.instance.apply(_cnc);
      await _pumpSidebar(tester);
      await _openModules(tester);
      expect(find.text('Incoming Files'), findsOneWidget);

      // Turned off from the Marketplace while Settings is open, it goes.
      await MarketplaceStore.instance.turn(MarketplaceFeature.watchedFolder, false);
      await tester.pumpAndSettle();
      expect(find.text('Incoming Files'), findsNothing);
    });

    testWidgets('a manufacturing server has no Incoming Files, the Watched Folder on or not', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        MarketplaceStore.prefsKey: <String>['watched_folder'],
      });
      MarketplaceStore.instance.debugReset();
      WorkspaceStore.instance.apply(_manufacturing);
      await _pumpSidebar(tester);
      await _openModules(tester);
      expect(find.text('Incoming Files'), findsNothing);
    });

    testWidgets('a manufacturing server keeps Item Creation in Settings', (tester) async {
      WorkspaceStore.instance.apply(_manufacturing);
      await _pumpSidebar(tester);
      await _openModules(tester);
      expect(find.text('Item Creation'), findsOneWidget);
      expect(find.text('Set by workspace type'), findsNothing);
      // Its files are in the cloud: no Storage pane.
      expect(find.text('Storage'), findsNothing);
      expect(find.text('Incoming Files'), findsNothing);
    });

    testWidgets('tapping the workspace row in Settings triggers no confirmation or switch', (tester) async {
      WorkspaceStore.instance.apply(_manufacturing);
      await _pumpSidebar(tester);
      await _openModules(tester);

      expect(find.byKey(const ValueKey<String>('workspace_type_cnc')), findsNothing);
      await tester.tap(find.byKey(const ValueKey<String>('workspace_type_manufacturing')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Change the workspace type'), findsNothing);
      expect(WorkspaceStore.instance.profile, same(WorkspaceProfile.manufacturing));
    });

    testWidgets('a database from before workspace types defaults cleanly to Manufacturing', (tester) async {
      await _pumpSidebar(tester);
      await _openModules(tester);
      expect(find.text('Manufacturing'), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey<String>('workspace_type_note'))).data,
        startsWith('This database did not report a workspace type.'),
      );
    });

    testWidgets('a type this build does not know is named, with what to do', (tester) async {
      WorkspaceStore.instance.apply(<String, dynamic>{'mode': 'shipyard', 'dbId': 'db_ship', 'version': 4});
      await _pumpSidebar(tester);
      await _openModules(tester);
      final note = tester.widget<Text>(find.byKey(const ValueKey<String>('workspace_type_note'))).data!;
      expect(note, contains('shipyard'));
      expect(note, contains('until the app is updated'));
      expect(_tiles(tester), containsAll(_moduleTiles));
    });
  });
}
