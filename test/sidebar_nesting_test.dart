import 'package:core_erp/features/auth/presentation/providers/auth_provider.dart';
import 'package:core_erp/features/groups/data/repositories/group_repository.dart';
import 'package:core_erp/features/groups/domain/group_definition.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'package:core_erp/features/items/data/repositories/item_repository.dart';
import 'package:core_erp/features/items/domain/item_definition.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper/app/shell/app_sidebar.dart';
import 'package:paper/app/shell/navigation_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Item Groups and Item Sets had screens, routes and keys all along — and no
/// way in from the sidebar. Unless you knew about a segmented control on the
/// Items toolbar, the two masters did not appear to exist.
///
/// They are children of Items now, which is the first nesting this sidebar has
/// ever had below the section level. What these guard is the part that is easy
/// to get wrong: a destination you cannot see is no better than one that is not
/// there, so a selection must always open the entry it lives under, and the
/// keyboard has to reach it.

const String _itemsTile = 'sidebar_tile_configurator_items';
const String _groupsTile = 'sidebar_tile_configurator_groups';
const String _setsTile = 'sidebar_tile_configurator_sets';
const String _itemsChevron = 'sidebar_chevron_configurator_items';
const String _onboarding = 'sidebar_tile_item_sheet';
const String _pipelinesTile = 'sidebar_tile_production_pipelines';

Finder _byTileKey(String key) => find.byKey(ValueKey<String>(key));

/// An auth that answers a fixed yes or no, so the gated affordances can be
/// seen in both states. The real provider needs a signed-in user.
class _FakeAuth extends AuthProvider {
  _FakeAuth({required this.allowed}) : super(baseUrl: 'http://localhost:0');

  final bool allowed;

  @override
  bool can(String permission) => allowed;
}

/// Empty masters. `noSuchMethod` so adding to either interface stays free.
class _FakeItemRepository implements ItemRepository {
  @override
  Future<void> init() async {}

  @override
  Future<List<ItemDefinition>> getItems() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeGroupRepository implements GroupRepository {
  @override
  Future<void> init() async {}

  @override
  Future<List<GroupDefinition>> getGroups({bool withCovers = false}) async =>
      const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<NavigationProvider> _pumpSidebar(
  WidgetTester tester, {
  bool compact = false,
  String initialKey = 'inventory',
  bool canWrite = true,
  bool keepPrefs = false,
}) async {
  if (!keepPrefs) SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = const Size(1600, 2200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final navigation = NavigationProvider(initialKey: initialKey);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<NavigationProvider>.value(value: navigation),
        ChangeNotifierProvider<AuthProvider>(
          create: (_) => _FakeAuth(allowed: canWrite),
        ),
        // Onboarding pushes ItemMasterSheetScreen, which reads these two.
        // Present so the tap runs the real path.
        ChangeNotifierProvider<ItemsProvider>(
          create: (_) => ItemsProvider(repository: _FakeItemRepository()),
        ),
        ChangeNotifierProvider<GroupsProvider>(
          create: (_) => GroupsProvider(repository: _FakeGroupRepository()),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 300,
            height: 2200,
            child: AppSidebar(compact: compact),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return navigation;
}

bool _isTileSelected(WidgetTester tester, String tileKey) {
  // Selection is painted as a gradient on the tile's container; an unselected
  // tile gets a flat colour instead.
  final container = tester.widget<Container>(
    find
        .descendant(of: _byTileKey(tileKey), matching: find.byType(Container))
        .first,
  );
  final decoration = container.decoration as BoxDecoration;
  return decoration.gradient != null;
}

void main() {
  testWidgets('Items holds the other two catalogue masters', (tester) async {
    await _pumpSidebar(tester);

    expect(_byTileKey(_itemsTile), findsOneWidget);
    // Open to begin with: these were unreachable from the sidebar until now,
    // and a closed drawer leaves them exactly as hard to find as they were.
    expect(_byTileKey(_groupsTile), findsOneWidget);
    expect(_byTileKey(_setsTile), findsOneWidget);
    expect(find.text('Item Groups'), findsOneWidget);
    expect(find.text('Item Sets'), findsOneWidget);
  });

  testWidgets('the chevron closes the children without going anywhere', (
    tester,
  ) async {
    final navigation = await _pumpSidebar(tester);

    await tester.tap(_byTileKey(_itemsChevron));
    await tester.pumpAndSettle();
    expect(_byTileKey(_groupsTile), findsNothing);
    expect(_byTileKey(_setsTile), findsNothing);
    expect(
      navigation.selectedKey,
      'inventory',
      reason: 'the chevron only folds — it is not a way to navigate',
    );

    await tester.tap(_byTileKey(_itemsChevron));
    await tester.pumpAndSettle();
    expect(_byTileKey(_groupsTile), findsOneWidget);
  });

  testWidgets('tapping Items goes there and leaves it open', (tester) async {
    final navigation = await _pumpSidebar(tester);

    // Folded first, so the tap has something to open.
    await tester.tap(_byTileKey(_itemsChevron));
    await tester.pumpAndSettle();

    await tester.tap(_byTileKey(_itemsTile));
    await tester.pumpAndSettle();

    expect(navigation.selectedKey, 'configurator_items');
    expect(
      _byTileKey(_groupsTile),
      findsOneWidget,
      reason: 'a parent that only navigated would hide what is under it',
    );
  });

  testWidgets('the children\'s bubbles sit in from Items\', on a guide line', (
    tester,
  ) async {
    // Owner, 2026-12-01: "indent item groups and item sets bubble under
    // items to denote they are inherited under item screen".
    await _pumpSidebar(tester);
    final items = tester.getRect(_byTileKey(_itemsTile));
    for (final child in [_groupsTile, _setsTile]) {
      final rect = tester.getRect(_byTileKey(child));
      expect(rect.left, greaterThan(items.left + 20), reason: child);
      expect(rect.right, lessThanOrEqualTo(items.right + 0.5), reason: child);
    }
    expect(
      find.byKey(const ValueKey('sidebar_children_configurator_items')),
      findsOneWidget,
    );
  });

  testWidgets('the children come in smoothly, not all at once', (tester) async {
    await _pumpSidebar(tester);
    await tester.tap(_byTileKey(_itemsChevron)); // fold
    await tester.pumpAndSettle();
    expect(_byTileKey(_groupsTile), findsNothing);

    await tester.tap(_byTileKey(_itemsChevron)); // open
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final group = find.byKey(
      const ValueKey('sidebar_children_configurator_items'),
    );
    expect(group, findsOneWidget, reason: 'already on its way in');
    final fade = tester.widget<FadeTransition>(
      find.ancestor(of: group, matching: find.byType(FadeTransition)).first,
    );
    expect(fade.opacity.value, inExclusiveRange(0.0, 1.0), reason: 'mid-fade');
    await tester.pumpAndSettle();
    expect(fade.opacity.value, 1.0);
    expect(_byTileKey(_groupsTile), findsOneWidget);
  });

  testWidgets('a child is the thing lit, not its parent', (tester) async {
    final navigation = await _pumpSidebar(tester);

    await tester.tap(_byTileKey(_setsTile));
    await tester.pumpAndSettle();

    expect(navigation.selectedKey, 'configurator_sets');
    expect(_isTileSelected(tester, _setsTile), isTrue);
    expect(
      _isTileSelected(tester, _itemsTile),
      isFalse,
      reason: 'Items is not where you are; Item Sets is',
    );
  });

  testWidgets('arriving at a child from elsewhere opens Items', (tester) async {
    final navigation = await _pumpSidebar(tester);

    // Fold it, then navigate the way the Items toolbar or the Action Center
    // does — from outside the sidebar entirely.
    await tester.tap(_byTileKey(_itemsChevron));
    await tester.pumpAndSettle();
    expect(_byTileKey(_groupsTile), findsNothing);

    navigation.select('configurator_groups');
    await tester.pumpAndSettle();

    expect(
      _byTileKey(_groupsTile),
      findsOneWidget,
      reason: 'the selection would otherwise be lit where nobody can see it',
    );
    expect(_isTileSelected(tester, _groupsTile), isTrue);
  });

  testWidgets('arriving from elsewhere opens a folded Masters drawer too', (
    tester,
  ) async {
    final navigation = await _pumpSidebar(tester);

    // Fold the whole Masters drawer, not just Items.
    final header = _byTileKey('sidebar_tile_configurator');
    // At its left edge: the middle of the header is the Sheet pill, which
    // opens the sheet over the sidebar rather than folding anything.
    await tester.tapAt(tester.getTopLeft(header) + const Offset(24, 20));
    await tester.pumpAndSettle();
    expect(_byTileKey(_itemsTile), findsNothing);

    navigation.select('configurator_sets');
    await tester.pumpAndSettle();

    expect(
      _byTileKey(_setsTile),
      findsOneWidget,
      reason: 'Item Sets lit inside a folded drawer is a selection nobody sees',
    );
    expect(_isTileSelected(tester, _setsTile), isTrue);
  });

  testWidgets('a child opens when the sidebar starts on it', (tester) async {
    await _pumpSidebar(tester, initialKey: 'configurator_sets');

    expect(_byTileKey(_setsTile), findsOneWidget);
    expect(_isTileSelected(tester, _setsTile), isTrue);
  });

  testWidgets('Tab reaches a child', (tester) async {
    final navigation = await _pumpSidebar(
      tester,
      initialKey: 'configurator_items',
    );

    // Focus has to be in the sidebar for its key handler to see anything.
    await tester.tap(_byTileKey(_itemsTile));
    await tester.pumpAndSettle();

    // Ctrl+Tab walks the visible keys in order; the one after Items is its
    // first child, which only happens if the children are in that list.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(navigation.selectedKey, 'configurator_groups');
  });

  testWidgets('Ctrl+Tab follows the order the buttons were arranged in', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'sidebar_order.modules.local': ['orders', 'inventory', 'dashboard'],
    });
    final navigation = await _pumpSidebar(tester, keepPrefs: true);
    final keys = navigation.sidebarOrder;
    final tops = [
      for (final key in ['orders', 'inventory', 'dashboard'])
        tester.getRect(_byTileKey('sidebar_tile_$key')).top,
    ];
    expect(tops, [...tops]..sort());
    expect(keys.indexOf('orders'), lessThan(keys.indexOf('inventory')));

    navigation.selectRelativeSidebarItem(reverse: true);
    expect(navigation.selectedKey, keys[keys.indexOf('inventory') - 1]);
    navigation.selectRelativeSidebarItem();
    navigation.selectRelativeSidebarItem();
    expect(navigation.selectedKey, keys[keys.indexOf('inventory') + 1]);
  });

  group('Onboarding', () {
    // Owner, 2026-12-01: "move sheet to below pipeline and change its name to
    // Onboarding" — the item sheet's door, once a pill in the Masters header.
    testWidgets('is a Masters button right under Pipelines', (tester) async {
      await _pumpSidebar(tester);
      expect(find.text('Onboarding'), findsOneWidget);
      expect(find.text('Sheet'), findsNothing, reason: 'the pill is gone');
      final pipelines = tester.getRect(_byTileKey(_pipelinesTile));
      final onboarding = tester.getRect(_byTileKey(_onboarding));
      expect(onboarding.top, greaterThan(pipelines.bottom - 1));
      expect(onboarding.top - pipelines.bottom, lessThan(20), reason: 'next');
    });

    testWidgets('opening it does not move the shell', (tester) async {
      final navigation = await _pumpSidebar(tester);
      await tester.tap(_byTileKey(_onboarding));
      await tester.pump();
      expect(
        navigation.selectedKey,
        'inventory',
        reason: 'it opens the sheet over the screen, it is not a screen',
      );
      expect(_byTileKey(_itemsTile), findsOneWidget, reason: 'drawer open');
    });

    testWidgets('without permission it is greyed, not gone', (tester) async {
      await _pumpSidebar(tester, canWrite: false);
      expect(_byTileKey(_onboarding), findsOneWidget);
      expect(tester.widget<InkWell>(_byTileKey(_onboarding)).onTap, isNull);
      expect(
        find.byTooltip(
          'You do not have permission to create records (config.write).',
        ),
        findsOneWidget,
      );
    });

    testWidgets('Tab steps past it rather than opening it', (tester) async {
      final navigation = await _pumpSidebar(
        tester,
        initialKey: 'production_pipelines',
      );
      await tester.tap(_byTileKey(_pipelinesTile));
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(navigation.selectedKey, isNot('item_sheet'));
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  testWidgets('the Masters header still reads at the narrowest width', (
    tester,
  ) async {
    await _pumpSidebar(tester);
    expect(tester.takeException(), isNull);
    final title = tester.widget<Text>(find.text('Masters'));
    expect(title.overflow, TextOverflow.ellipsis);
    expect(title.maxLines, 1);
  });

  group('rearranging the sidebar', () {
    // Owner, 2026-12-01: "give a drag icon to rearrange the buttons on
    // navigation sidebar too".
    Future<void> drag(WidgetTester tester, String key, String ontoTile) async {
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(ValueKey<String>('sidebar_handle_$key'))),
      );
      await tester.pump();
      await gesture.moveBy(const Offset(0, 10));
      await tester.pump();
      await gesture.moveTo(tester.getCenter(_byTileKey(ontoTile)));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
    }

    testWidgets('handles show only after Rearrange, and go on Done', (
      tester,
    ) async {
      await _pumpSidebar(tester);
      expect(
        find.byKey(const ValueKey('sidebar_handle_configurator_items')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('sidebar_arrange_toggle')));
      await tester.pumpAndSettle();
      for (final key in [
        'configurator_items',
        'production_pipelines',
        'item_sheet',
      ]) {
        expect(
          find.byKey(ValueKey('sidebar_handle_$key')),
          findsOneWidget,
          reason: key,
        );
      }
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('sidebar_arrange_toggle')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('sidebar_handle_configurator_items')),
        findsNothing,
      );
    });

    testWidgets('a button dropped on another takes its place, is kept, and '
        'Reset puts it back', (tester) async {
      await _pumpSidebar(tester);
      await tester.tap(find.byKey(const ValueKey('sidebar_arrange_toggle')));
      await tester.pumpAndSettle();
      // Onboarding up onto Items: it goes before Items, Items' children with
      // Items.
      await drag(tester, 'item_sheet', _itemsTile);
      final onboarding = tester.getRect(_byTileKey(_onboarding));
      final items = tester.getRect(_byTileKey(_itemsTile));
      expect(onboarding.top, lessThan(items.top));
      expect(
        tester.getRect(_byTileKey(_groupsTile)).top,
        greaterThan(items.top),
        reason: 'Item Groups still under Items',
      );
      final prefs = await SharedPreferences.getInstance();
      final kept = prefs.getStringList('sidebar_order.masters.local')!;
      expect(
        kept.indexOf('item_sheet'),
        lessThan(kept.indexOf('configurator_items')),
      );

      // Opened again, as it was left.
      await tester.pumpWidget(const SizedBox());
      await _pumpSidebar(tester, keepPrefs: true);
      await tester.pumpAndSettle();
      expect(
        tester.getRect(_byTileKey(_onboarding)).top,
        lessThan(tester.getRect(_byTileKey(_itemsTile)).top),
      );

      await tester.tap(find.byKey(const ValueKey('sidebar_arrange_toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sidebar_arrange_reset')));
      await tester.pumpAndSettle();
      expect(
        tester.getRect(_byTileKey(_onboarding)).top,
        greaterThan(tester.getRect(_byTileKey(_pipelinesTile)).top),
      );
      expect(prefs.getStringList('sidebar_order.masters.local'), isNull);
    });

    testWidgets('a button does not cross into the other section', (
      tester,
    ) async {
      await _pumpSidebar(tester);
      await tester.tap(find.byKey(const ValueKey('sidebar_arrange_toggle')));
      await tester.pumpAndSettle();
      await drag(tester, 'item_sheet', 'sidebar_tile_dashboard');
      expect(
        tester.getRect(_byTileKey(_onboarding)).top,
        greaterThan(tester.getRect(_byTileKey(_pipelinesTile)).top),
        reason: 'still last in Masters',
      );
    });
  });

  testWidgets('the compact rail draws no children', (tester) async {
    await _pumpSidebar(tester, compact: true);

    // Compact tiles are icons with no labels, so an indented tree would be a
    // column of anonymous glyphs.
    expect(_byTileKey(_itemsTile), findsOneWidget);
    expect(_byTileKey(_groupsTile), findsNothing);
    expect(_byTileKey(_setsTile), findsNothing);
    expect(_byTileKey(_itemsChevron), findsNothing);
    // No room for handles on the rail.
    expect(find.byKey(const ValueKey('sidebar_arrange_toggle')), findsNothing);
  });

  testWidgets('Rivets and Springs sit indented under Alloys, and selecting one opens Alloys', (tester) async {
    final navigation = await _pumpSidebar(tester);
    // Alloys starts folded: only Items is open by default.
    expect(_byTileKey(_rivetsTile), findsNothing);
    await tester.tap(_byTileKey('sidebar_chevron_configurator_materials'));
    await tester.pumpAndSettle();
    final alloys = tester.getRect(_byTileKey(_alloysTile));
    for (final child in [_rivetsTile, _springsTile]) {
      final rect = tester.getRect(_byTileKey(child));
      expect(rect.left, greaterThan(alloys.left + 20), reason: child);
    }
    await tester.tap(_byTileKey(_springsTile));
    await tester.pumpAndSettle();
    expect(navigation.selectedKey, 'configurator_springs');
    expect(_isTileSelected(tester, _springsTile), isTrue);
    expect(_isTileSelected(tester, _alloysTile), isFalse);

    // Arriving by code opens Alloys too.
    await tester.tap(_byTileKey('sidebar_chevron_configurator_materials'));
    await tester.pumpAndSettle();
    expect(_byTileKey(_rivetsTile), findsNothing);
    navigation.select('configurator_rivets');
    await tester.pumpAndSettle();
    expect(_byTileKey(_rivetsTile), findsOneWidget);
  });
}

// Rivets and Springs nest under Alloys as Item Groups and Item Sets do under
// Items (owner, 2026-12-02).
const String _alloysTile = 'sidebar_tile_configurator_materials';
const String _rivetsTile = 'sidebar_tile_configurator_rivets';
const String _springsTile = 'sidebar_tile_configurator_springs';

