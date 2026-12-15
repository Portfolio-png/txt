import 'package:core_erp/core/widgets/searchable_select.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// The buttons under a list's search: each narrows it to the rows that have
// what it is set to, beside whatever is typed.

const Map<String, (Map<int, String>, Map<int, String>)> _rows = {
  // The machine was renamed between the two: the newest name is offered.
  'Newest': ({1: 'Haas VF2'}, {}),
  'Older': ({1: 'Haas', 2: 'Doosan'}, {}),
  'Oldest': ({2: 'Doosan'}, {}),
  'None': ({}, {}),
};

Finder _filter(String name) =>
    find.byKey(ValueKey<String>('searchable_select_filter_$name'));
Finder _off(String name) =>
    find.byKey(ValueKey<String>('searchable_select_filter_off_$name'));
final Finder _search = find.byKey(
  const ValueKey<String>('searchable_select_search'),
);

void main() {
  late List<String?> picked;

  Future<void> open(WidgetTester tester, {bool filters = true}) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    picked = [];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 420,
              child: SearchableSelectField<String>(
                key: const ValueKey('field'),
                value: 'Oldest',
                options: [
                  for (final name in _rows.keys)
                    SearchableSelectOption<String>(
                      value: name,
                      label: name,
                      subtitle: 'what it is',
                      detail: name == 'Newest' ? 'and how' : null,
                    ),
                ],
                decoration: const InputDecoration(),
                filters: [
                  if (filters) ...[
                    SearchableSelectFilter<String>(
                      name: 'Machine',
                      of: (row) => _rows[row]!.$1,
                      whyNone: 'No machine yet',
                    ),
                    SearchableSelectFilter<String>(
                      name: 'Worker',
                      of: (row) => _rows[row]!.$2,
                      whyNone: 'Nobody yet',
                    ),
                  ],
                ],
                onChanged: picked.add,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('field')));
    await tester.pumpAndSettle();
  }

  /// The rows in the list, top to bottom.
  List<String> shown(WidgetTester tester) => [
    for (final text in tester.widgetList<Text>(
      find.descendant(
        of: find.byType(ListView).last,
        matching: find.byType(Text),
      ),
    ))
      if (_rows.containsKey(text.data)) text.data!,
  ];

  Future<void> choose(WidgetTester tester, String machine) async {
    await tester.tap(_filter('Machine'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(machine).last);
    await tester.pumpAndSettle();
  }

  testWidgets('a filter leaves the rows that have what it is set to, with the '
      'search, until it is taken off', (tester) async {
    await open(tester);
    expect(shown(tester), ['Newest', 'Older', 'Oldest', 'None']);
    expect(find.text('and how'), findsOneWidget);

    await tester.tap(_filter('Machine'));
    await tester.pumpAndSettle();
    expect(find.text('Haas'), findsNothing, reason: 'the name it has now');
    await tester.tap(find.text('Haas VF2'));
    await tester.pumpAndSettle();
    expect(shown(tester), ['Newest', 'Older']);
    expect(
      find.descendant(of: _filter('Machine'), matching: find.text('Haas VF2')),
      findsOneWidget,
    );

    await tester.enterText(_search, 'old');
    await tester.pump();
    expect(shown(tester), ['Older']);

    await tester.tap(_off('Machine'));
    await tester.pumpAndSettle();
    expect(shown(tester), ['Older', 'Oldest'], reason: 'the search stays');
    expect(_off('Machine'), findsNothing);
    expect(picked, isEmpty, reason: 'nothing is picked by narrowing');
  });

  testWidgets('a filter no row has anything for does not open, and says why', (
    tester,
  ) async {
    await open(tester);
    expect(
      find.descendant(
        of: _filter('Worker'),
        matching: find.byTooltip('Nobody yet'),
      ),
      findsOneWidget,
    );
    await tester.tap(_filter('Worker'));
    await tester.pumpAndSettle();
    expect(_search, findsOneWidget, reason: 'no second list');
  });

  testWidgets('the keyboard goes on in the search after a filter is chosen, '
      'and Enter takes the first row left', (tester) async {
    await open(tester);
    await choose(tester, 'Haas VF2');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(picked, ['Newest']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a list with none has no buttons', (tester) async {
    await open(tester, filters: false);
    expect(_filter('Machine'), findsNothing);
    expect(shown(tester), ['Newest', 'Older', 'Oldest', 'None']);
  });
}
