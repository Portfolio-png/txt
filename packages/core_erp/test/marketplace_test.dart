import 'dart:io';

import 'package:core_erp/features/marketplace/data/marketplace_store.dart';
import 'package:core_erp/features/marketplace/presentation/marketplace_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Owner, 2026-12-16: "treat PM as a marketplace … put this feature as like a
// card … enabling that will revert what we have now in place of that".
void main() {
  const folder = MarketplaceFeature.watchedFolder;

  test('a feature is off until turned on, and stays as it was left on this '
      'computer', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final store = MarketplaceStore();
    await store.load();
    expect(store.isOn(folder), isFalse);

    var heard = 0;
    store.addListener(() => heard++);
    await store.turn(folder, true);
    expect(store.isOn(folder), isTrue);
    expect(heard, 1);
    // Already on: nothing to say.
    await store.turn(folder, true);
    expect(heard, 1);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(MarketplaceStore.prefsKey), ['watched_folder']);
    final later = MarketplaceStore();
    await later.load();
    expect(later.isOn(folder), isTrue);

    await later.turn(folder, false);
    expect(prefs.getStringList(MarketplaceStore.prefsKey), isEmpty);
  });

  test('preferences that cannot be read leave everything off', () async {
    final store = MarketplaceStore(prefs: () async => throw StateError('no'));
    await store.load();
    expect(store.isOn(folder), isFalse);
  });

  testWidgets('each feature is a card with its switch', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final store = MarketplaceStore();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MarketplaceSection(store: store)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Marketplace'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('marketplace_card_watched_folder')),
      findsOneWidget,
    );
    expect(find.text('Watched Folder'), findsOneWidget);
    expect(find.text('New Order'), findsOneWidget);
    // What it does is in its information mark, not on the card.
    final about = tester.widget<Tooltip>(
      find.ancestor(
        of: find.byKey(
          const ValueKey<String>('marketplace_about_watched_folder'),
        ),
        matching: find.byType(Tooltip),
      ),
    );
    expect(about.message, folder.about);

    final toggle = find.byKey(
      const ValueKey<String>('marketplace_switch_watched_folder'),
    );
    expect(tester.widget<Switch>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(store.isOn(folder), isTrue);
    expect(tester.widget<Switch>(toggle).value, isTrue);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(store.isOn(folder), isFalse);
  });

  test('every step has its picture, and the pictures are shipped', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    for (final feature in MarketplaceFeature.all) {
      expect(feature.steps, isNotEmpty, reason: feature.id);
      for (final step in feature.steps) {
        final file = File(step.picture);
        expect(file.existsSync(), isTrue, reason: step.picture);
        // A PNG, not an empty or half-written file.
        expect(file.readAsBytesSync().take(4), [0x89, 0x50, 0x4E, 0x47]);
        final folder = step.picture.substring(
          0,
          step.picture.lastIndexOf('/') + 1,
        );
        expect(pubspec, contains('- $folder'), reason: step.picture);
      }
    }
  });

  // Owner, 2026-12-16: "show in steps what it means to have a watch folder in
  // terms of photos … like the way Chrome extensions are shown".
  group('a feature\'s page', () {
    Finder key(String name) => find.byKey(ValueKey<String>(name));

    /// The step picture on show once the slide has finished.
    String shown(WidgetTester tester) =>
        (tester.widgetList<Image>(find.byType(Image)).single.image
                as AssetImage)
            .assetName;

    bool enabled(WidgetTester tester, String name) =>
        tester.widget<IconButton>(key(name)).onPressed != null;

    Future<MarketplaceStore> pump(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1400, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final store = MarketplaceStore();
      // As the Marketplace screen holds it: in a page that scrolls.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: MarketplaceSection(store: store),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return store;
    }

    testWidgets('Details opens it: a picture for each step, in order, and '
        'arrows, step titles and the keyboard move between them', (
      tester,
    ) async {
      await pump(tester);
      final steps = folder.steps;
      await tester.tap(key('marketplace_details_watched_folder'));
      await tester.pumpAndSettle();

      expect(key('marketplace_card_watched_folder'), findsNothing);
      expect(
        tester.widget<Text>(key('marketplace_page_title')).data,
        'Watched Folder',
      );
      for (final (i, step) in steps.indexed) {
        expect(
          find.descendant(
            of: key('marketplace_step_$i'),
            matching: find.text(step.title),
          ),
          findsOneWidget,
        );
      }
      expect(shown(tester), steps.first.picture);
      expect(enabled(tester, 'marketplace_step_back'), isFalse);
      expect(enabled(tester, 'marketplace_step_next'), isTrue);

      await tester.tap(key('marketplace_step_next'));
      await tester.pumpAndSettle();
      expect(shown(tester), steps[1].picture);
      expect(enabled(tester, 'marketplace_step_back'), isTrue);

      // A step's title goes straight to it; the last has no next.
      await tester.tap(key('marketplace_step_${steps.length - 1}'));
      await tester.pumpAndSettle();
      expect(shown(tester), steps.last.picture);
      expect(enabled(tester, 'marketplace_step_next'), isFalse);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(shown(tester), steps[steps.length - 2].picture);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(shown(tester), steps.last.picture);
      // Past the end: stays.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(shown(tester), steps.last.picture);

      // Esc goes back to the cards.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(key('marketplace_page_title'), findsNothing);
      expect(key('marketplace_card_watched_folder'), findsOneWidget);
    });

    testWidgets('the card itself opens it; it turns the feature on and off, '
        'and Marketplace goes back', (tester) async {
      final store = await pump(tester);
      await tester.tap(find.text('Watched Folder'));
      await tester.pumpAndSettle();
      expect(key('marketplace_page_title'), findsOneWidget);
      // Every page starts at its first step.
      expect(shown(tester), folder.steps.first.picture);

      final turn = key('marketplace_turn_watched_folder');
      expect(
        find.descendant(of: turn, matching: find.text('Turn on')),
        findsOneWidget,
      );
      expect(find.text('Off'), findsOneWidget);
      await tester.tap(turn);
      await tester.pumpAndSettle();
      expect(store.isOn(folder), isTrue);
      expect(
        find.descendant(of: turn, matching: find.text('Turn off')),
        findsOneWidget,
      );
      expect(find.text('On'), findsOneWidget);

      await tester.tap(key('marketplace_back'));
      await tester.pumpAndSettle();
      expect(key('marketplace_page_title'), findsNothing);
      // The card says what the page did.
      expect(
        tester.widget<Switch>(key('marketplace_switch_watched_folder')).value,
        isTrue,
      );

      await tester.tap(find.text('Watched Folder'));
      await tester.pumpAndSettle();
      await tester.tap(turn);
      await tester.pumpAndSettle();
      expect(store.isOn(folder), isFalse);
    });
  });
}
