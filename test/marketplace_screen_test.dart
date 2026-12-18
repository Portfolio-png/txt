import 'package:core_erp/core/services/config_service.dart';
import 'package:core_erp/core/workspace/workspace_profile.dart';
import 'package:core_erp/features/marketplace/data/marketplace_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper/features/pm/presentation/screens/pm_screen.dart';
import 'package:paper/features/pm/presentation/widgets/pm_hero.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Owner, 2026-12-16: "remove everything we had for paper … this custom buttons
// and all this … from the front end for now", and the Watched Folder shown in
// steps, in pictures.
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    MarketplaceStore.instance.debugReset();
  });
  tearDown(() {
    ConfigService.instance.applyWorkspace(null);
    MarketplaceStore.instance.debugReset();
  });

  test(
    'the app carries every step picture where the Marketplace loads it',
    () async {
      for (final feature in MarketplaceFeature.all) {
        for (final step in feature.steps) {
          // Image.asset(picture, package: 'core_erp') reads this key.
          final bytes = await rootBundle.load(
            'packages/core_erp/${step.picture}',
          );
          expect(bytes.lengthInBytes, greaterThan(1000), reason: step.picture);
        }
      }
    },
  );

  testWidgets('where the workspace has a Marketplace, the tab is the '
      'Marketplace and nothing else', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    ConfigService.instance.applyWorkspace(WorkspaceProfile.cnc);
    await tester.pumpWidget(const MaterialApp(home: PMScreen()));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('marketplace')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('marketplace_card_watched_folder')),
      findsOneWidget,
    );
    // The playground is kept in the code, not drawn.
    expect(find.byType(PMHero), findsNothing);
  });
}
