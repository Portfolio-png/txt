import 'package:core_erp/core/widgets/searchable_select.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Where the list opens from a field [top] down a 1920 x 1080 window.
Future<({Rect field, Rect search})> _openAt(
  WidgetTester tester,
  double top,
) async {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  const field = ValueKey<String>('field');
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Stack(
          children: [
            Positioned(
              top: top,
              left: 1300,
              child: Builder(
                builder: (context) => TextButton(
                  key: field,
                  onPressed: () => showSearchableSelectDialog<int>(
                    context: context,
                    title: 'Machine',
                    searchHintText: 'Search machine',
                    selectedValue: null,
                    options: [
                      for (var i = 0; i < 12; i += 1)
                        SearchableSelectOption<int>(
                          value: i,
                          label: 'Machine $i',
                        ),
                    ],
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(field));
  await tester.pumpAndSettle();
  return (
    field: tester.getRect(find.byKey(field)),
    search: tester.getRect(find.byType(TextField)),
  );
}

void main() {
  testWidgets('a field low in the window opens its list upwards', (
    tester,
  ) async {
    // Where the machine stood in the owner's picture.
    final at = await _openAt(tester, 770);
    expect(at.search.bottom, lessThan(at.field.top));
    for (final row in find.textContaining('Machine ').evaluate()) {
      expect(
        tester.getRect(find.byWidget(row.widget)).bottom,
        lessThan(at.field.top),
      );
    }
  });

  testWidgets('any other opens it down', (tester) async {
    final at = await _openAt(tester, 600);
    expect(at.search.top, greaterThan(at.field.bottom));
  });
}
