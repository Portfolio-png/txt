import 'package:core_erp/features/groups/data/repositories/group_repository.dart';
import 'package:core_erp/features/groups/domain/group_definition.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'package:core_erp/features/items/data/repositories/api_item_repository.dart';
import 'package:core_erp/features/items/domain/developed_for.dart';
import 'package:core_erp/features/items/domain/item_definition.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/process_routes/domain/part_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper/features/production/screens/pipelines_screen.dart';
import 'package:paper/features/production_pipelines/data/repositories/pipeline_run_repository.dart';
import 'package:paper/features/production_pipelines/domain/pipeline_template.dart';
import 'package:provider/provider.dart';

// A route saved for a part on the item sheet IS that part's pipeline (owner,
// 2026-12-01: "routes saved for items in wizard is pipeline, so show them in
// pipelines, by item names").

class _Templates implements PipelineRunRepository {
  @override
  Future<List<PipelineTemplate>> getTemplates() async => const [];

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

class _Groups implements GroupRepository {
  @override
  Future<void> init() async {}

  @override
  Future<List<GroupDefinition>> getGroups({bool withCovers = false}) async => [
    GroupDefinition(
      id: 2,
      name: 'dolly',
      groupType: 'item',
      groupStructure: 'hierarchical',
      parentGroupId: null,
      unitId: 1,
      isArchived: false,
      usageCount: 0,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    ),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ItemDefinition _part(int id, String name, int partNo) => ItemDefinition(
  id: id,
  name: name,
  alias: '',
  displayName: name,
  partNo: partNo,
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
);

void main() {
  testWidgets('each item route shows as a pipeline, named by its item, under '
      'its own status', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final routes = ProcessRouteService(baseUrl: '', useMockResponses: true);
    await routes.save(7, const [
      RouteStep(stageId: 2, stageName: 'Shearing'),
      RouteStep(stageId: 3, stageName: 'Cutting'),
    ]);
    await routes.save(8, const [
      RouteStep(stageId: 4, stageName: 'Riveting'),
    ], status: 'draft');
    final groups = GroupsProvider(repository: _Groups());
    await groups.initialize();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<PipelineRunRepository>.value(value: _Templates()),
          Provider<ProcessRouteService>.value(value: routes),
          ChangeNotifierProvider<ItemsProvider>.value(
            value: _Items([_part(7, 'patti', 1), _part(8, 'hook', 2)]),
          ),
          ChangeNotifierProvider<GroupsProvider>.value(value: groups),
        ],
        child: const MaterialApp(
          home: Scaffold(body: PipelinesScreen(shopFloorId: 'floor-1')),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Active: the active route, by the item's name, its stages in order.
    expect(find.byKey(const ValueKey('item-route-7')), findsOneWidget);
    expect(find.text('1 No. patti'), findsOneWidget);
    expect(find.text('Shearing ➔ Cutting'), findsOneWidget);
    expect(find.byKey(const ValueKey('item-route-8')), findsNothing);
    expect(find.text('No pipelines found'), findsNothing);

    // Drafts: the draft one.
    await tester.tap(find.text('Drafts'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('item-route-8')), findsOneWidget);
    expect(find.text('2 No. hook'), findsOneWidget);
    expect(find.byKey(const ValueKey('item-route-7')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
