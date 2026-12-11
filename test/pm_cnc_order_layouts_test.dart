import 'package:core_erp/core/navigation/app_navigation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper/features/pm/presentation/widgets/pm_cnc_order_layouts_section.dart';
import 'package:provider/provider.dart';

class _Nav implements AppNavigation {
  final List<String> went = <String>[];

  @override
  void select(String key, {bool skipTransition = false}) => went.add(key);
}

void main() {
  testWidgets('the PM tab shows the order three ways and opens Orders', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1500, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final nav = _Nav();
    await tester.pumpWidget(
      Provider<AppNavigation>.value(
        value: nav,
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: PMCncOrderLayoutsSection()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('pm_cnc_board')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('pm_cnc_layout_ticket')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('pm_cnc_tickets')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey<String>('pm_cnc_board')), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('pm_cnc_layout_load')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('pm_cnc_load')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey<String>('pm_cnc_open_intake')));
    expect(nav.went, <String>['orders']);
  });
}
