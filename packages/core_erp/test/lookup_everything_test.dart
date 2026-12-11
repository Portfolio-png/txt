import 'dart:async';

import 'package:core_erp/features/search/data/repositories/search_repository.dart';
import 'package:core_erp/features/search/domain/search_result.dart';
import 'package:core_erp/features/search/presentation/providers/search_provider.dart';
import 'package:core_erp/features/search/presentation/widgets/global_search_overlay.dart';
import 'package:core_erp/features/groups/data/repositories/group_repository.dart';
import 'package:core_erp/features/groups/domain/group_definition.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'package:core_erp/features/inventory/data/repositories/inventory_repository.dart';
import 'package:core_erp/features/inventory/domain/variation_stock_record.dart';
import 'package:core_erp/features/items/data/repositories/item_repository.dart';
import 'package:core_erp/features/items/domain/item_definition.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:flutter_test/flutter_test.dart';

// The lookup searches every master and shows a found record's profile
// (owner, 2026-12-11).

class _Repository implements SearchRepository {
  final Map<String, Completer<List<SearchResult>>> asked = {};

  @override
  Future<List<SearchResult>> searchEverything(String query) =>
      (asked[query] = Completer<List<SearchResult>>()).future;

  @override
  Future<List<String>> getSearchHistory() async => const <String>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Inventory implements InventoryRepository {
  @override
  Future<List<VariationStockRecord>> getVariationStock() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Items implements ItemRepository {
  @override
  Future<void> init() async {}

  @override
  Future<List<ItemDefinition>> getItems() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Groups implements GroupRepository {
  @override
  Future<void> init() async {}

  @override
  Future<List<GroupDefinition>> getGroups({bool withCovers = false}) async =>
      const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

SearchResult _hit(String type, String id, String label) =>
    SearchResult.fromJson({
      'type': type,
      'id': id,
      'label': label,
      'subLabel': 'Operator • Press Shop',
      'metadata': {
        'photoUrl': '',
        'profile': [
          {'label': 'Role', 'value': 'Operator'},
          {'label': 'Department', 'value': 'Press Shop'},
          {'label': 'Phone', 'value': '9000012345'},
        ],
      },
    });

void main() {
  test('an answer to an older search never replaces the newer one', () async {
    final repo = _Repository();
    final provider = SearchProvider(repository: repo);
    final first = provider.searchEverything('rame');
    final second = provider.searchEverything('ramesh');
    repo.asked['ramesh']!.complete([_hit('employee', '2', 'Ramesh')]);
    await second;
    expect(provider.everything.single.label, 'Ramesh');
    // The slow first answer lands last, and is dropped.
    repo.asked['rame']!.complete([_hit('employee', '1', 'Rame Gowda')]);
    await first;
    expect(provider.everything.single.label, 'Ramesh');
    expect(provider.everythingLoading, isFalse);
  });

  test('a search that fails says so, and an empty one clears', () async {
    final repo = _Repository();
    final provider = SearchProvider(repository: repo);
    final asked = provider.searchEverything('acme');
    repo.asked['acme']!.completeError(Exception('offline'));
    await asked;
    expect(provider.everything, isEmpty);
    expect(provider.everythingError, contains('did not go through'));
    await provider.searchEverything('  ');
    expect(provider.everythingError, isNull);
  });

  test('closing the lookup forgets what was searched', () async {
    final repo = _Repository();
    final provider = SearchProvider(repository: repo)..toggleOverlay();
    final asked = provider.searchEverything('ramesh');
    repo.asked['ramesh']!.complete([_hit('employee', '2', 'Ramesh')]);
    await asked;
    provider.hideOverlay();
    expect(provider.everything, isEmpty);
    expect(provider.everythingQuery, '');
  });

  test('a hit reads its profile lines in the server\'s order', () {
    final hit = _hit('employee', '2', 'Ramesh');
    expect(hit.profile.map((line) => line.label), [
      'Role',
      'Department',
      'Phone',
    ]);
    expect(hit.profile.last.value, '9000012345');
    expect(
      const SearchResult(
        type: 'die',
        id: '1',
        label: 'D1',
        subLabel: '',
      ).profile,
      isEmpty,
    );
  });

  testWidgets('the profile shows who it is, every line, and opens the master', (
    tester,
  ) async {
    var opened = 0;
    var closed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RecordProfileView(
            record: _hit('employee', '2', 'Ramesh'),
            onOpen: () => opened += 1,
            onClose: () => closed += 1,
          ),
        ),
      ),
    );
    expect(find.text('Ramesh'), findsOneWidget);
    expect(find.text('Employee'), findsOneWidget);
    for (final text in [
      'Role',
      'Operator',
      'Department',
      'Press Shop',
      '9000012345',
    ]) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    // No small text: nothing on the profile is under 13.
    for (final text in tester.widgetList<Text>(find.byType(Text))) {
      final size = text.style?.fontSize;
      if (size != null) expect(size, greaterThanOrEqualTo(13));
    }
    await tester.tap(find.byKey(const ValueKey('profile_open')));
    expect(opened, 1);
    await tester.tap(find.byTooltip('Close this profile'));
    expect(closed, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'in the lookup: type, the hits are listed by kind, a click opens the '
    'profile, and Open goes to the master',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final repo = _Repository();
      final search = SearchProvider(repository: repo);
      final opened = <SearchResult>[];
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<InventoryRepository>.value(value: _Inventory()),
            ChangeNotifierProvider<SearchProvider>.value(value: search),
            ChangeNotifierProvider(
              create: (_) => ItemsProvider(repository: _Items()),
            ),
            ChangeNotifierProvider(
              create: (_) => GroupsProvider(repository: _Groups()),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(body: GlobalSearchOverlay(onOpenRecord: opened.add)),
          ),
        ),
      );
      search.toggleOverlay();
      for (var i = 0; i < 6; i += 1) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final field = find.byKey(const ValueKey('lookup_everything_field'));
      expect(field, findsOneWidget);
      expect(
        tester.widget<TextField>(field).focusNode?.hasFocus,
        isTrue,
        reason: 'opened to search: the cursor is in the search',
      );

      await tester.enterText(field, 'ram');
      await tester.pump(const Duration(milliseconds: 300));
      repo.asked['ram']!.complete([
        _hit('employee', '2', 'Ramesh'),
        _hit('client', '5', 'Ram Fans'),
      ]);
      await tester.pump();
      await tester.pump();
      expect(find.text('EMPLOYEES'), findsOneWidget);
      expect(find.text('CLIENTS'), findsOneWidget);
      expect(find.byType(RecordProfileView), findsNothing);

      await tester.tap(find.byKey(const ValueKey('lookup_hit_employee_2')));
      for (var i = 0; i < 6; i += 1) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(RecordProfileView), findsOneWidget);
      expect(find.byKey(const ValueKey('profile_name')), findsOneWidget);
      expect(find.text('Press Shop'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('profile_open')));
      await tester.pump();
      expect(opened.single.label, 'Ramesh');
      expect(search.isOverlayVisible, isFalse, reason: 'the lookup closes');
      for (var i = 0; i < 6; i += 1) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('with nowhere to open it, the button is drawn disabled', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RecordProfileView(
            record: _hit('die', '7', 'CD-48'),
            onClose: () {},
          ),
        ),
      ),
    );
    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('profile_open')),
    );
    expect(button.onPressed, isNull);
    expect(find.text('Open in Dies'), findsOneWidget);
  });

  testWidgets('a full profile: status, counts, fields under headings with '
      'the missing ones said, people, and linked records that open', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final opened = <RelatedRecord>[];
    final record = SearchResult.fromJson({
      'type': 'client',
      'id': '5',
      'label': 'Alakh Brass',
      'subLabel': 'Jamnagar',
      'metadata': {
        'status': {'label': 'Active', 'tone': 'good'},
        'details': [
          {'group': 'Contact', 'label': 'Phone', 'value': ''},
          {'group': 'Business', 'label': 'GST', 'value': '24ABCDE1234F1Z5'},
        ],
        'people': [
          {'name': 'Hiren Patel', 'role': 'Purchase', 'phone': '98980'},
        ],
        'stats': [
          {'label': 'Parts developed', 'value': '14'},
        ],
        'related': [
          {
            'title': 'Parts developed for this client',
            'total': 14,
            'rows': [
              {'type': 'item', 'id': '40', 'label': 'Clip', 'sub': 'SADP48'},
            ],
          },
        ],
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RecordProfileView(
            record: record,
            onClose: () {},
            onOpenRelated: opened.add,
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('profile_status')), findsOneWidget);
    expect(find.text('Not on file'), findsOneWidget, reason: 'no phone');
    expect(find.text('24ABCDE1234F1Z5'), findsOneWidget);
    expect(find.text('Hiren Patel'), findsOneWidget);
    expect(find.text('HP'), findsOneWidget);
    expect(find.text('Parts developed'), findsOneWidget);
    expect(find.text('and 13 more'), findsOneWidget);
    for (final text in tester.widgetList<Text>(find.byType(Text))) {
      final size = text.style?.fontSize;
      if (size != null) expect(size, greaterThanOrEqualTo(13));
    }
    await tester.tap(find.byKey(const ValueKey('profile_related_item_40')));
    expect(opened.single.id, '40');

    await tester.tap(find.byTooltip('Copy gst'));
    await tester.pump();
    expect(find.byTooltip('Copied'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byTooltip('Copied'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
