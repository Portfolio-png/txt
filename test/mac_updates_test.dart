import 'dart:convert';

import 'package:core_erp/core/sync/sync_health.dart';
import 'package:core_erp/features/auth/presentation/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:paper/app/shell/app_sidebar.dart';
import 'package:paper/app/shell/navigation_provider.dart';
import 'package:paper/core/services/mac_updates.dart';
import 'package:provider/provider.dart';

// The Mac app updates itself from the server it talks to (Sparkle;
// Docs/architecture/15-mac-app-updates.md). Sparkle itself is proven by hand
// (doc 15, step 0); here: what the app asks of it, and the sidebar button.

class _FakeSparkle implements SparkleDriver {
  final List<String> calls = <String>[];
  void Function(String type, String? version)? emit;

  @override
  Future<void> setFeedURL(String url) async => calls.add('feed $url');
  @override
  Future<void> setScheduledCheckInterval(Duration every) async => calls.add('every ${every.inHours}h');
  @override
  Future<void> checkInBackground() async => calls.add('check quietly');
  @override
  Future<void> checkNow() async => calls.add('open window');
  @override
  void listen(void Function(String type, String? version) onEvent) => emit = onEvent;
}

class _FakeAuth extends AuthProvider {
  _FakeAuth() : super(baseUrl: 'http://localhost:0');
  @override
  bool can(String permission) => false;
}

SyncHealthProbe _probe() => SyncHealthProbe(
      client: MockClient((_) async => http.Response(
            jsonEncode(<String, dynamic>{'serverVersion': '1.0.0', 'apiVersion': kPaperApiVersion, 'changelogHead': 7}),
            200,
          )),
      baseUrl: 'http://srv',
      appVersion: () async => '1.0.0+1',
      localCursor: () async => 7,
    );

Future<void> _pumpSidebar(WidgetTester tester, {bool compact = false}) async {
  tester.view.physicalSize = const Size(1600, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<NavigationProvider>(create: (_) => NavigationProvider(initialKey: 'inventory')),
        ChangeNotifierProvider<AuthProvider>(create: (_) => _FakeAuth()),
        Provider<SyncHealthProbe>(create: (_) => _probe()),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SizedBox(width: compact ? 96 : 300, height: 1400, child: AppSidebar(compact: compact)),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  test('the feed is the signed-in server\'s own', () {
    expect(MacUpdates.feedUrlFor('http://16.170.236.173:18080'), 'http://16.170.236.173:18080/api/app/macos/appcast.xml');
    expect(MacUpdates.feedUrlFor('http://16.170.236.173:18081/'), 'http://16.170.236.173:18081/api/app/macos/appcast.xml');
  });

  test('on a Mac it points Sparkle at the server, every 4 hours, and checks once at launch — once', () async {
    final sparkle = _FakeSparkle();
    final updates = MacUpdates(driver: sparkle, isMacOS: true);
    await updates.start('http://srv:18080');
    await updates.start('http://srv:18080');
    expect(sparkle.calls, <String>['feed http://srv:18080/api/app/macos/appcast.xml', 'every 4h', 'check quietly']);
  });

  test('Sparkle silent at launch (still starting up): the check is asked again, 3 times in all', () async {
    final sparkle = _FakeSparkle();
    await MacUpdates(driver: sparkle, isMacOS: true, launchRetryAfter: const Duration(milliseconds: 1)).start('http://srv');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(sparkle.calls.where((c) => c == 'check quietly'), hasLength(MacUpdates.launchAttempts));
  });

  test('once Sparkle answers, the launch check is not asked again', () async {
    final sparkle = _FakeSparkle();
    await MacUpdates(driver: sparkle, isMacOS: true, launchRetryAfter: const Duration(milliseconds: 1)).start('http://srv');
    sparkle.emit!('checking', null);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(sparkle.calls.where((c) => c == 'check quietly'), hasLength(1));
  });

  test('nothing on another platform, or without a server', () async {
    final sparkle = _FakeSparkle();
    await MacUpdates(driver: sparkle, isMacOS: false).start('http://srv');
    await MacUpdates(driver: sparkle, isMacOS: true).start('  ');
    expect(sparkle.calls, isEmpty);
  });

  test('an update found or downloaded is "ready"; "no update" clears it', () async {
    final sparkle = _FakeSparkle();
    final updates = MacUpdates(driver: sparkle, isMacOS: true);
    await updates.start('http://srv');
    sparkle.emit!('available', '1.26.12071530');
    expect(updates.updateReady.value, '1.26.12071530');
    sparkle.emit!('error', null);
    expect(updates.updateReady.value, '1.26.12071530', reason: 'a failed download keeps what is known');
    sparkle.emit!('none', null);
    expect(updates.updateReady.value, isNull);
  });

  group('the sidebar', () {
    late _FakeSparkle sparkle;

    setUp(() {
      sparkle = _FakeSparkle();
      MacUpdates.instance.driver = sparkle;
      MacUpdates.instance.updateReady.value = null;
    });

    tearDown(() => MacUpdates.instance.updateReady.value = null);

    testWidgets('no button until an update is ready', (tester) async {
      await _pumpSidebar(tester);
      expect(find.byKey(const Key('sidebar_update_ready')), findsNothing);
    });

    testWidgets('"Update ready — Restart to update" opens Sparkle\'s window', (tester) async {
      await _pumpSidebar(tester);
      MacUpdates.instance.updateReady.value = '1.26.12071530';
      await tester.pump();
      expect(find.textContaining('Update ready (1.26.12071530)'), findsOneWidget);
      expect(find.textContaining('Restart to update'), findsOneWidget);
      await tester.tap(find.byKey(const Key('sidebar_update_ready')));
      await tester.pump();
      expect(sparkle.calls, <String>['open window']);
    });

    testWidgets('narrow sidebar: an icon that says the same in its tooltip', (tester) async {
      await _pumpSidebar(tester, compact: true);
      MacUpdates.instance.updateReady.value = '1.26.12071530';
      await tester.pump();
      expect(find.byKey(const Key('sidebar_update_ready')), findsOneWidget);
      expect(find.byTooltip('Update ready (1.26.12071530) — restart to update'), findsOneWidget);
    });
  });
}
