import 'package:core_erp/features/search/data/repositories/search_repository.dart';
import 'package:core_erp/features/search/presentation/providers/search_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper/app/shell/app_topbar.dart';
import 'package:paper/app/shell/navigation_provider.dart';
import 'package:provider/provider.dart';

// The top bar's search is typed into and searches the screen under it
// (owner, 2026-12-11: "no search happening for client and vendors screen,
// click doesn't work" — it was read only and a click opened the lookup).

class _Repository implements SearchRepository {
  @override
  Future<List<String>> getSearchHistory() async => const <String>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('typing searches the screen; the lookup is its own button', (
    tester,
  ) async {
    final typed = <String>[];
    final search = SearchProvider(repository: _Repository());
    var query = '';
    late StateSetter rebuild;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => NavigationProvider()),
          ChangeNotifierProvider<SearchProvider>.value(value: search),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return ShellTopStripSearchField(
                  search: ShellTopStripSearchConfig(
                    placeholder:
                        'Search clients, people, phone, GST, or address',
                    initialValue: query,
                    onChanged: (value) {
                      typed.add(value);
                      rebuild(() => query = value);
                    },
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    final field = find.byKey(const ValueKey('shell_top_strip_search_field'));
    expect(tester.widget<TextField>(field).readOnly, isFalse);
    expect(
      find.text('Search clients, people, phone, GST, or address'),
      findsOneWidget,
      reason: 'the hint says what this screen searches',
    );

    // A click puts the cursor in it; it does not open the lookup.
    await tester.tap(field);
    await tester.pump();
    expect(search.isOverlayVisible, isFalse);

    await tester.enterText(field, 'acme');
    await tester.pump();
    expect(typed.last, 'acme');
    expect(tester.widget<TextField>(field).controller?.text, 'acme');

    await tester.tap(
      find.byKey(const ValueKey('shell_top_strip_search_clear')),
    );
    await tester.pump();
    expect(typed.last, '');

    await tester.tap(find.byKey(const ValueKey('shell_top_strip_lookup')));
    await tester.pump();
    expect(search.isOverlayVisible, isTrue);
    expect(tester.takeException(), isNull);
  });
}
