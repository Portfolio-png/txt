import 'package:core_erp/core/widgets/searchable_select.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// A second click on a list that is already closing must not pop the route
// beneath it. Inside the machine dialog's folder (a route typed Machine?) it
// did: the option was handed to that route as its result, a TypeError broke
// the pop half-way, and the next save could not close the dialog (Sentry
// PAPER-DESKTOP-3 / -4, 2026-12-01).

class _Host extends StatefulWidget {
  const _Host();
  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  int? value;

  @override
  Widget build(BuildContext context) => Material(
    child: Center(
      child: SizedBox(
        width: 300,
        child: SearchableSelectField<int>(
          key: const ValueKey('field'),
          value: value,
          options: const [
            SearchableSelectOption(value: 1, label: 'Power Press'),
            SearchableSelectOption(value: 2, label: 'Lathe'),
          ],
          decoration: const InputDecoration(labelText: 'Group'),
          onChanged: (v) => setState(() => value = v),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('a double click on an option closes the list, not the dialog under it', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? closedWith;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              // A route with its own result type, as the machine folder is.
              final result = await showGeneralDialog<String>(
                context: context,
                pageBuilder: (_, _, _) => const _Host(),
              );
              closedWith = result ?? 'closed';
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('field')));
    await tester.pumpAndSettle();

    final option = find.text('Lathe').last;
    final at = tester.getCenter(option);
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 20)); // still closing
    await tester.tapAt(at);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(closedWith, isNull, reason: 'the dialog under the list stays');
    expect(find.byKey(const ValueKey('field')), findsOneWidget);
    expect(find.text('Lathe'), findsOneWidget, reason: 'picked once');
  });
  testWidgets('Enter, and Enter again while the list is closing, does not pop '
      'the dialog under it', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? closedWith;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final result = await showGeneralDialog<String>(
                context: context,
                pageBuilder: (_, _, _) => const _Host(),
              );
              closedWith = result ?? 'closed';
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('field')));
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.enter); // picks
    await tester.pump(const Duration(milliseconds: 20)); // list still closing
    await tester.sendKeyEvent(LogicalKeyboardKey.enter); // "and on"
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(closedWith, isNull, reason: 'the dialog under the list stays');
    expect(find.byKey(const ValueKey('field')), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
