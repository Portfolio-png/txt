import 'package:core_erp/features/groups/data/repositories/group_repository.dart';
import 'package:core_erp/features/groups/domain/group_definition.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'package:core_erp/features/items/data/repositories/api_item_repository.dart';
import 'package:core_erp/features/items/domain/developed_for.dart';
import 'package:core_erp/features/items/domain/item_definition.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper/features/dies/data/mock_die_repository.dart';
import 'package:paper/features/dies/presentation/providers/die_provider.dart';
import 'package:paper/features/dies/presentation/screens/die_list_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The die master names a die by the part it makes, the way the Items list
// names a part — "1 No. MS patti" (owner, 2026-12-01: "also show that same
// item name in die master screen"). A die no part uses keeps its own name.

class _Groups implements GroupRepository {
  @override
  Future<void> init() async {}

  @override
  Future<List<GroupDefinition>> getGroups({bool withCovers = false}) async =>
      const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Items extends ItemsProvider {
  _Items(this.fake) : super(repository: ApiItemRepository());
  final List<ItemDefinition> fake;

  @override
  List<ItemDefinition> get items => fake;

  @override
  Future<void> initialize() async {}
}

ItemDefinition _part() => ItemDefinition(
  id: 7,
  name: 'patti',
  alias: '',
  displayName: 'patti',
  partNo: 1,
  partCode: '',
  quantity: 0,
  groupId: 2,
  unitId: 3,
  developedFor: DevelopedFor.empty,
  isArchived: false,
  usageCount: 0,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
  variationTree: const [],
  dies: const [ItemDieLink(id: 'd1', toolCode: 'TL-890-A')],
);

void main() {
  testWidgets('a die is named by the part it makes; one without keeps its own', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'dies_grid_view': false});
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dies = DiesProvider(repository: MockDieRepository());
    final groups = GroupsProvider(repository: _Groups());
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<DiesProvider>.value(value: dies),
          ChangeNotifierProvider<GroupsProvider>.value(value: groups),
          ChangeNotifierProvider<ItemsProvider>.value(value: _Items([_part()])),
        ],
        child: const MaterialApp(home: Scaffold(body: DiesScreen())),
      ),
    );
    // The mock answers after a short wait: pumped, not awaited.
    dies.initialize();
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('1 No. patti'), findsOneWidget, reason: 'd1 makes it');
    expect(find.text('Amada Press Die Set A'), findsNothing);
    expect(find.text('Haas CNC Cutter Head'), findsOneWidget, reason: 'no part');
    expect(find.text('Item'), findsWidgets, reason: 'the column says so');

    // Owner, 2026-12-18: "show die set in dies master as a column".
    expect(find.text('Die Set'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('die-row-set-d1')),
        matching: find.text('—'),
      ),
      findsOneWidget,
      reason: 'no sets recorded',
    );
  });
}
