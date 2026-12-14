import 'dart:convert';

import 'package:core_erp/features/items/data/models/item_api_models.dart';
import 'package:core_erp/features/items/domain/item_definition.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:core_erp/features/search/data/local_lookup_search.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_item_repository.dart';

/// An order keeps a record of each part it was taken in for. Until someone
/// presses "Save as item" that record is the order's own business: the Items
/// master and the search do not list it (owner, 2026-12-13: "this app doesn't
/// create an item first").
Map<String, dynamic> _row(int id, String name, {bool? orderOnly}) =>
    <String, dynamic>{
      'id': id,
      'name': name,
      'displayName': name,
      'groupId': 9,
      'unitId': 1,
      'isArchived': false,
      'createdAt': '2026-12-13T10:00:00Z',
      'updatedAt': '2026-12-13T10:00:00Z',
      'orderOnly': ?orderOnly,
    };

ItemDefinition _item(int id, String name, {bool? orderOnly}) =>
    ItemDto.fromJson(
      jsonDecode(jsonEncode(_row(id, name, orderOnly: orderOnly)))
          as Map<String, dynamic>,
    ).toDomain();

void main() {
  test('a part only its order knows is held, and not listed', () async {
    final repository = FakeItemRepository()
      ..items = [
        _item(1, 'Bracket', orderOnly: false),
        _item(2, 'housing', orderOnly: true),
        // From a server that does not say: an item, as it always was.
        _item(3, 'Flange'),
      ];
    final provider = ItemsProvider(repository: repository);
    await provider.refresh();

    expect(provider.filteredItems.map((i) => i.name), ['Bracket', 'Flange']);
    provider.setSearchQuery('hous');
    expect(provider.filteredItems, isEmpty);
    // The order can still name its part.
    expect(provider.items.singleWhere((i) => i.id == 2).displayName, 'housing');
    // A rename on the way to the server does not turn it into an item.
    expect(
      _item(2, 'housing', orderOnly: true).renamed(name: 'x').orderOnly,
      isTrue,
    );
  });

  test('the search finds it once it is saved as an item', () {
    List<String> found(bool orderOnly) => [
      for (final hit in LocalLookupSearch.search('housing', {
        'item': [_row(2, 'housing', orderOnly: orderOnly)],
      }))
        hit.label,
    ];
    expect(found(true), isEmpty);
    expect(found(false), ['housing']);
  });
}
