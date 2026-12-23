import 'dart:convert';

import 'package:core_erp/app/preferences/preferences_provider.dart';
import 'package:core_erp/core/services/config_service.dart';
import 'package:core_erp/core/services/feature_flags.dart';
import 'package:core_erp/core/services/socket_service.dart';
import 'package:core_erp/core/workspace/workspace_profile.dart';
import 'package:core_erp/core/workspace/workspace_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The workspace type (doc 19): what a server says it is for, and what the
/// app does with the answer. The promise these hold is the one made to the
/// first client: on a manufacturing server, and in an app that never asks,
/// nothing reads differently from before.

/// Every destination the desktop shell can be sent to.
const List<String> _navKeys = <String>[
  'dashboard',
  'orders',
  'delivery_challans',
  'challan_invoice_report',
  'inventory',
  'inventory_scan',
  'production',
  'production_pipelines',
  'telemetry',
  'jobs',
  'pm',
  'action_center',
  'user_management',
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
];

Map<String, bool> _reach() => <String, bool>{
  for (final key in _navKeys) key: ConfigService.instance.isNavKeyAllowed(key),
};

List<bool> _switches(PreferencesProvider p) => <bool>[
  p.maintainStocks,
  p.enableTrading,
  p.enableManufacturing,
  p.enableServiceMode,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late WorkspaceStore store;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ConfigService.instance.loadDefaults();
    ConfigService.instance.applyWorkspace(null);
    store = WorkspaceStore();
  });

  tearDown(() {
    store.reset();
    store.dispose();
    ConfigService.instance.applyWorkspace(null);
  });

  group('the profiles', () {
    test('manufacturing hides, overrides and adds nothing', () {
      const profile = WorkspaceProfile.manufacturing;
      expect(profile.hiddenNavKeys, isEmpty);
      expect(profile.modules, isEmpty);
      expect(profile.replicaTables, isEmpty);
      expect(profile.landingKey, 'inventory');
    });

    test('a type this build does not know draws as manufacturing', () {
      expect(WorkspaceProfile.forMode('cnc'), same(WorkspaceProfile.cnc));
      expect(WorkspaceProfile.forMode('shipyard'), same(WorkspaceProfile.manufacturing));
      expect(WorkspaceProfile.forMode(null), same(WorkspaceProfile.manufacturing));
      expect(WorkspaceProfile.knows('shipyard'), isFalse);
    });

    test('the CNC type lands on a screen it shows', () {
      const profile = WorkspaceProfile.cnc;
      expect(profile.hides(profile.landingKey), isFalse);
      expect(
        WorkspaceProfile.allOptInNavKeys.difference(profile.optInNavKeys),
        isNot(contains(profile.landingKey)),
      );
      // Stock keeping stays on underneath: with it off the server drops the
      // order link from every challan line.
      expect(profile.modules.containsKey('inventory'), isFalse);
    });

    test('a server answer is read, and anything else is not one', () {
      final setting = WorkspaceSetting.tryParse(<String, dynamic>{
        'mode': 'cnc',
        'dbId': 'db_1111',
        'flags': <String, dynamic>{},
        'version': 3,
        'updatedAt': '2026-12-09T10:00:00.000Z',
      });
      expect(setting?.mode, 'cnc');
      expect(setting?.dbId, 'db_1111');
      expect(setting?.version, 3);
      expect(WorkspaceSetting.tryParse(null), isNull);
      expect(WorkspaceSetting.tryParse('cnc'), isNull);
      expect(WorkspaceSetting.tryParse(<String, dynamic>{'version': 1}), isNull);
      expect(WorkspaceSetting.tryParse(<String, dynamic>{'mode': ''}), isNull);
    });
  });

  group('what the screens are asked', () {
    test('manufacturing reaches exactly what no workspace type reaches', () {
      final before = _reach();
      final landing = ConfigService.instance.landingKey;
      store.apply(<String, dynamic>{'mode': 'manufacturing', 'version': 0});
      expect(_reach(), before);
      expect(before.values, everyElement(isTrue));
      expect(ConfigService.instance.landingKey, landing);
      expect(landing, 'inventory');
    });

    test('the CNC type closes its hidden screens and no others', () {
      final before = _reach();
      store.apply(<String, dynamic>{'mode': 'cnc', 'version': 1});
      final after = _reach();
      for (final key in _navKeys) {
        expect(
          after[key],
          WorkspaceProfile.cnc.hides(key) ? isFalse : before[key],
          reason: key,
        );
      }
      expect(after['inventory'], isFalse);
      expect(after['orders'], isTrue);
      expect(ConfigService.instance.isNavKeyAllowed('work_orders'), isTrue);
      expect(ConfigService.instance.isNavKeyAllowed('quotes'), isFalse);
      expect(ConfigService.instance.landingKey, 'orders');
      // Hidden, not switched off.
      expect(ConfigService.instance.isModuleEnabled('inventory'), isTrue);
      expect(ConfigService.instance.isModuleEnabled('production'), isTrue);
    });

    test('a type can switch a module off, and that closes its screens', () {
      ConfigService.instance.applyWorkspace(
        const WorkspaceProfile(
          mode: 'typewriter',
          label: 'Typewriter',
          summary: '',
          modules: <String, bool>{'production': false},
        ),
      );
      expect(ConfigService.instance.isModuleEnabled('production'), isFalse);
      expect(ConfigService.instance.isNavKeyAllowed('production'), isFalse);
      expect(ConfigService.instance.isNavKeyAllowed('production_pipelines'), isFalse);
      // Insights reads production runs.
      expect(ConfigService.instance.isNavKeyAllowed('insights'), isFalse);
      expect(ConfigService.instance.isNavKeyAllowed('orders'), isTrue);
    });

    test('Insights follows Production', () {
      expect(ConfigService.instance.isNavKeyAllowed('insights'), isTrue);
    });
  });

  group('the four switches', () {
    test('with the flags seeded, a workspace type changes none of them', () {
      final preferences = PreferencesProvider(workspace: store);
      addTearDown(preferences.dispose);
      final before = _switches(preferences);
      expect(before, <bool>[true, true, true, true]);
      store.apply(<String, dynamic>{'mode': 'manufacturing', 'version': 1});
      expect(_switches(preferences), before);
      store.apply(<String, dynamic>{'mode': 'cnc', 'version': 2});
      expect(_switches(preferences), before);
    });

    test('with the flags never seeded (the challan app) a type changes none either', () {
      // No loadDefaults, as in the challan app. What each switch then reads
      // depends on the build (a debug run lays dev_config over the flags), so
      // this holds the promise itself: applying a type moves none of them.
      FeatureFlags.setConfig(<String, dynamic>{});
      addTearDown(ConfigService.instance.loadDefaults);
      final preferences = PreferencesProvider(workspace: store);
      addTearDown(preferences.dispose);
      final before = _switches(preferences);
      final reach = _reach();
      store.apply(<String, dynamic>{'mode': 'manufacturing', 'version': 1});
      expect(_switches(preferences), before);
      expect(_reach(), reach);
      store.apply(<String, dynamic>{'mode': 'cnc', 'version': 2});
      expect(_switches(preferences), before);
    });

    test('a screen reading them is told when the type changes', () {
      final preferences = PreferencesProvider(workspace: store);
      addTearDown(preferences.dispose);
      var told = 0;
      preferences.addListener(() => told += 1);
      store.apply(<String, dynamic>{'mode': 'cnc', 'version': 1});
      expect(told, 1);
      // The same answer again is not news.
      store.apply(<String, dynamic>{'mode': 'cnc', 'version': 1});
      expect(told, 1);
    });
  });

  group('the store', () {
    test('nothing is applied until a server says', () {
      expect(store.setting, isNull);
      expect(store.profile, same(WorkspaceProfile.manufacturing));
      expect(store.typeIsUnknownHere, isFalse);
      expect(ConfigService.instance.workspace, isNull);
    });

    test('an answer with no workspace in it changes nothing', () {
      store.apply(<String, dynamic>{'mode': 'cnc', 'version': 1});
      var told = 0;
      store.addListener(() => told += 1);
      // A server from before workspace types: sign-in carries none.
      store.apply(null);
      store.apply(<String, dynamic>{});
      expect(store.profile, same(WorkspaceProfile.cnc));
      expect(told, 0);
    });

    test('a type this build does not know shows every screen and says so', () {
      store.apply(<String, dynamic>{'mode': 'shipyard', 'version': 4});
      expect(store.profile, same(WorkspaceProfile.manufacturing));
      expect(store.typeIsUnknownHere, isTrue);
      expect(store.setting?.mode, 'shipyard');
      expect(_reach().values, everyElement(isTrue));
    });

    test('a server reset to version 0 is believed', () {
      store.apply(<String, dynamic>{'mode': 'cnc', 'version': 3});
      // Factory reset: the setting is gone, so the server is on its default.
      store.apply(<String, dynamic>{'mode': 'manufacturing', 'version': 0});
      expect(store.profile, same(WorkspaceProfile.manufacturing));
      expect(ConfigService.instance.isNavKeyAllowed('inventory'), isTrue);
    });

    test('what a database said is kept per server and database identity', () async {
      await store.open('http://cnc.example');
      store.apply(<String, dynamic>{
        'mode': 'cnc',
        'dbId': 'db_cnc_1',
        'version': 2,
      });
      // The write is not awaited by apply.
      await Future<void>.delayed(Duration.zero);
      final prefs = await SharedPreferences.getInstance();
      expect(
        jsonDecode(prefs.getString('workspace_setting.http://cnc.example.db_cnc_1')!),
        containsPair('mode', 'cnc'),
      );

      // The next launch, before anyone signs in.
      final next = WorkspaceStore();
      addTearDown(() {
        next.reset();
        next.dispose();
      });
      await next.open('http://cnc.example');
      expect(next.profile, same(WorkspaceProfile.cnc));
      expect(next.setting?.dbId, 'db_cnc_1');
      expect(next.setting?.version, 2);

      // A second client database on the SAME server host keeps its own entry.
      next.apply(<String, dynamic>{
        'mode': 'manufacturing',
        'dbId': 'db_mfg_2',
        'version': 1,
      });
      await Future<void>.delayed(Duration.zero);
      expect(next.profile, same(WorkspaceProfile.manufacturing));

      final reopenedCnc = WorkspaceStore();
      addTearDown(() {
        reopenedCnc.reset();
        reopenedCnc.dispose();
      });
      await reopenedCnc.open('http://cnc.example', dbId: 'db_cnc_1');
      expect(reopenedCnc.profile, same(WorkspaceProfile.cnc));

      // Another server's app starts with nothing applied.
      final other = WorkspaceStore();
      addTearDown(() {
        other.reset();
        other.dispose();
      });
      ConfigService.instance.applyWorkspace(null);
      await other.open('http://factory.example');
      expect(other.setting, isNull);
    });

    test('a sign-in that answered first is not undone by the kept copy', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'workspace_setting.http://srv': jsonEncode(<String, dynamic>{'mode': 'cnc', 'version': 1}),
      });
      store.apply(<String, dynamic>{'mode': 'manufacturing', 'version': 2});
      await store.open('http://srv');
      expect(store.profile, same(WorkspaceProfile.manufacturing));
    });

    test('a kept copy that cannot be read is ignored', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'workspace_setting.http://srv': 'not json',
      });
      await store.open('http://srv');
      expect(store.setting, isNull);
    });
  });

  group('live', () {
    test('a change on the server reaches a signed-in computer', () {
      store.follow(SocketService.instance, refresh: () async {});
      SocketService.instance.processEventForTest(
        'event: custom-event\n'
        'data: ${jsonEncode(<String, dynamic>{
          'event': 'workspace_changed',
          'data': <String, dynamic>{'mode': 'cnc', 'flags': <String, dynamic>{}, 'version': 5},
        })}',
      );
      expect(store.profile, same(WorkspaceProfile.cnc));
      expect(store.setting?.version, 5);
    });

    test('after the stream was down the type is asked for again', () async {
      var asked = 0;
      store.follow(
        SocketService.instance,
        refresh: () async {
          asked += 1;
          // What the server answers reaches the store the usual way.
          store.apply(<String, dynamic>{'mode': 'cnc', 'version': 6});
        },
      );
      SocketService.instance.requestResync();
      await Future<void>.delayed(Duration.zero);
      expect(asked, 1);
      expect(store.profile, same(WorkspaceProfile.cnc));
    });

    test('a refresh that fails is survived, and nothing is heard once unfollowed', () async {
      var asked = 0;
      store.follow(
        SocketService.instance,
        refresh: () async {
          asked += 1;
          throw StateError('offline');
        },
      );
      SocketService.instance.requestResync();
      await Future<void>.delayed(Duration.zero);
      expect(asked, 1);
      store.unfollow();
      SocketService.instance.requestResync();
      await Future<void>.delayed(Duration.zero);
      expect(asked, 1);
    });
  });
  test('only a workspace that says so takes its orders in from a file', () {
    expect(WorkspaceProfile.manufacturing.ordersFromFile, isFalse);
    expect(WorkspaceProfile.cnc.ordersFromFile, isTrue);
    expect(
      WorkspaceProfile.allOptInNavKeys,
      isNot(contains('order_intake')),
      reason: 'it is New Order on the Orders screen, not a screen',
    );
  });
}
