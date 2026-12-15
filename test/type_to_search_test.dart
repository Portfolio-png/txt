import 'package:core_erp/features/search/data/repositories/search_repository.dart';
import 'package:core_erp/features/search/presentation/providers/search_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper/app/shell/app_shell.dart';
import 'package:paper/app/shell/app_topbar.dart';
import 'package:paper/app/shell/navigation_provider.dart';
import 'package:provider/provider.dart';

// On Orders a letter typed anywhere starts the search (owner, 2026-12-15).
// It only did with nothing focused, and Orders always has something focused.

class _Repository implements SearchRepository {
  @override
  Future<List<String>> getSearchHistory() async => const <String>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late FocusNode row;
  late TextEditingController note;
  late int rowOpened;
  late String query;

  Future<void> pump(WidgetTester tester, String screen) async {
    row = FocusNode();
    note = TextEditingController();
    addTearDown(row.dispose);
    addTearDown(note.dispose);
    rowOpened = 0;
    query = '';
    final navigation = NavigationProvider()..select(screen);
    expect(navigation.selectedKey, screen);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: navigation),
          ChangeNotifierProvider(
            create: (_) => SearchProvider(repository: _Repository()),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: PaperShortcutManager(
              child: StatefulBuilder(
                builder: (context, setState) => Column(
                  children: [
                    ShellTopStripSearchField(
                      search: ShellTopStripSearchConfig(
                        placeholder: 'Search orders',
                        initialValue: query,
                        onChanged: (value) => setState(() => query = value),
                      ),
                    ),
                    TextButton(
                      focusNode: row,
                      onPressed: () => rowOpened += 1,
                      child: const Text('row'),
                    ),
                    TextField(key: const Key('note'), controller: note),
                    TextButton(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => const AlertDialog(title: Text('Order')),
                      ),
                      child: const Text('open'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  bool searching() =>
      FocusManager.instance.primaryFocus?.debugLabel == 'top_strip_search';

  testWidgets('a letter typed with an order row focused starts the search', (
    tester,
  ) async {
    await pump(tester, 'orders');
    row.requestFocus();
    await tester.pump();

    // The row keeps its own key.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(rowOpened, 1);
    expect(query, isEmpty);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.pumpAndSettle();
    expect(query, 's');
    expect(searching(), isTrue);

    // The cursor is after the letter, so the next one follows it.
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('shell_top_strip_search_field')),
    );
    expect(field.controller!.selection, const TextSelection.collapsed(offset: 1));
  });

  testWidgets('it starts with nothing focused, after a click beside the box', (
    tester,
  ) async {
    await pump(tester, 'orders');
    await tester.tap(find.byKey(const ValueKey('shell_top_strip_search_field')));
    await tester.pump();
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();
    expect(searching(), isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.pumpAndSettle();
    expect(query, '1');
  });

  testWidgets('a field, a dialog and a shortcut keep their keys', (
    tester,
  ) async {
    await pump(tester, 'orders');
    await tester.tap(find.byKey(const Key('note')));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.pumpAndSettle();
    expect(query, isEmpty);
    expect(searching(), isFalse);

    row.requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(query, isEmpty);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.pumpAndSettle();
    expect(query, isEmpty);
    expect(find.text('Order'), findsOneWidget);
  });

  testWidgets('another screen is as it was', (tester) async {
    await pump(tester, 'configurator_clients');
    row.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.pumpAndSettle();
    expect(query, isEmpty);
  });

  testWidgets('Ctrl+Tab works with nothing focused, and not over a window', (
    tester,
  ) async {
    await pump(tester, 'orders');
    final navigation = tester
        .element(find.text('row'))
        .read<NavigationProvider>()
      ..sidebarOrder = ['delivery_challans', 'orders', 'dashboard'];
    Future<void> ctrlTab({bool shift = false}) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();
    await ctrlTab();
    expect(navigation.selectedKey, 'dashboard');
    await ctrlTab();
    expect(navigation.selectedKey, 'delivery_challans', reason: 'round again');
    await ctrlTab(shift: true);
    await ctrlTab(shift: true);
    expect(navigation.selectedKey, 'orders');

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await ctrlTab();
    expect(navigation.selectedKey, 'orders');
  });
}
