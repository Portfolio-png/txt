import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper/app/shell/navigation_provider.dart';
import 'package:provider/provider.dart';

import 'support/harness.dart';

// The workspace type, in the real app against a CNC-provisioned database
// (doc 19). Multi-PM2 servers differentiate client databases by DB file +
// WORKSPACE_MODE; the app reads the database's type at sign-in, lands on CNC
// layout, blocks hidden shortcuts, and shows the active type read-only in
// Settings (no in-app switcher for super admins or users).

Finder _tile(String key) => find.byKey(ValueKey<String>('sidebar_tile_$key'));

String _selected(WidgetTester tester) =>
    tester.element(_tile('orders')).read<NavigationProvider>().selectedKey;

Future<void> _openModules(WidgetTester tester) async {
  final settings = find.text('Settings &\nPreferences');
  await tester.ensureVisible(settings);
  await tester.pump();
  await tester.tap(settings);
  await pumpUntil(
    tester,
    find.text('Modules'),
    reason: 'Settings opens with its panes listed',
  );
  await tester.tap(find.text('Modules'));
  await pumpUntil(
    tester,
    find.byKey(const ValueKey<String>('workspace_type_cnc')),
    reason: 'the Modules pane shows the active database workspace type',
  );
}

Future<void> _closeSettings(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Close'));
  await pumpUntilGone(
    tester,
    find.byKey(const ValueKey<String>('workspace_type_cnc')),
  );
}

Future<void> _ctrl(WidgetTester tester, LogicalKeyboardKey digit) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(digit);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  ensureBinding();

  testWidgets(
    'a database provisioned as CNC draws the CNC layout, blocks hidden screens, and has no in-app switcher',
    (tester) async {
      await bootApp(tester);

      // Lands on orders; CNC-hidden modules never appear.
      await pumpUntil(
        tester,
        _tile('orders'),
        reason: 'CNC workspace lands on orders',
      );
      expect(_selected(tester), 'orders');
      for (final key in const <String>[
        'inventory',
        'production',
        'insights',
        'jobs',
        'pm',
        'configurator_sets',
        'configurator_dies',
      ]) {
        expect(_tile(key), findsNothing, reason: '$key is hidden in CNC mode');
      }
      for (final key in const <String>[
        'orders',
        'delivery_challans',
        'action_center',
      ]) {
        expect(_tile(key), findsOneWidget, reason: '$key stays visible');
      }

      // Keyboard shortcuts reach visible destinations but cannot open hidden ones.
      await tester.tap(_tile('orders'));
      await tester.pump(const Duration(milliseconds: 300));
      await _ctrl(tester, LogicalKeyboardKey.digit3);
      expect(_selected(tester), 'delivery_challans');
      await _ctrl(tester, LogicalKeyboardKey.digit4);
      expect(_selected(tester), 'delivery_challans');
      await _ctrl(tester, LogicalKeyboardKey.digit5);
      expect(_selected(tester), 'delivery_challans');

      // Settings › Modules displays the database workspace type read-only.
      await _openModules(tester);
      expect(find.text('CNC job shop'), findsOneWidget);
      expect(find.text('Active'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('workspace_type_manufacturing')),
        findsNothing,
      );
      expect(find.textContaining('Change for everyone'), findsNothing);
      await _closeSettings(tester);
    },
  );
}
