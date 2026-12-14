import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/core/sync/queued_save.dart';
import 'package:core_erp/core/sync/replica_freshness.dart';
import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:core_erp/features/items/data/models/item_api_models.dart';
import 'package:core_erp/features/items/data/repositories/item_repository.dart';
import 'package:core_erp/features/items/data/repositories/local_first_item_repository.dart';
import 'package:core_erp/features/items/domain/developed_for.dart';
import 'package:core_erp/features/items/domain/item_definition.dart';
import 'package:core_erp/features/items/domain/item_inputs.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/process_routes/domain/part_route.dart';
import 'package:core_erp/features/production_pipelines/domain/pen_paper_baseline.dart';
import 'package:core_erp/sheet/sheet_draft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Docs/architecture/18-local-first-writes.md, Phase 1. Owner, 2026-12-08:
// opening a part and preparing a save read 100% from this computer; a save is
// "read the part from the local replica → apply the edit → write to local
// replica + OutboxSession → done", and never refused because a fetch dropped.

/// Fails the test if anything asks the network directly.
class _NoNetwork implements ItemRepository {
  final List<Symbol> asked = <Symbol>[];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    asked.add(invocation.memberName);
    throw const SocketException('Network is unreachable');
  }
}

/// The items server as far as these saves go.
class _Server {
  bool reachable = false;
  int changelog = 40;
  int nextId = 501;
  final List<http.Request> received = <http.Request>[];

  /// What it holds, answered whole after every write as the real one does.
  final Map<int, Map<String, dynamic>> items = <int, Map<String, dynamic>>{
    7: {'id': 7, 'name': 'Bracket', 'partCode': 'SADP7'},
  };

  late final MockClient client = MockClient((request) async {
    if (!reachable) throw const SocketException('Network is unreachable');
    received.add(request);
    final body = request.body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(request.body) as Map<String, dynamic>;
    final path = request.url.path;
    http.Response answer(Map<String, dynamic> json) {
      changelog += 1;
      return http.Response(
        jsonEncode(json),
        200,
        headers: {'x-paper-change-id': '$changelog'},
      );
    }

    // A Group, a company and a die made beside the part on the sheet.
    for (final (endpoint, field) in const [
      ('/api/groups', 'group'),
      ('/api/clients', 'client'),
      ('/api/dies', 'die'),
    ]) {
      if (request.method == 'POST' && path == endpoint) {
        return answer({
          'success': true,
          field: {...body, 'id': field == 'die' ? '${nextId++}' : nextId++},
        });
      }
    }
    if (request.method == 'POST' && path == '/api/items') {
      final id = nextId++;
      items[id] = {'id': id, 'name': body['name'], 'partCode': 'SADP$id'};
      return answer({'success': true, 'item': items[id]});
    }
    final item = RegExp(r'^/api/items/(\d+)').firstMatch(path);
    if (item != null) {
      final id = int.parse(item.group(1)!);
      if (path.endsWith('/routes')) {
        return answer({'success': true, 'routes': <Object>[]});
      }
      if (path.contains('/die-raw-plans/')) {
        return answer({
          'success': true,
          'plan': {'itemId': id, 'dieId': 3, 'baseline': body['baseline']},
        });
      }
      items[id] = {
        ...items[id]!,
        if (body.containsKey('name')) 'name': body['name'],
        if (body.containsKey('tree')) 'sectionTree': body['tree'],
        // As backend/modules/items/save.js: a code said is stored, blank too.
        if (body.containsKey('partNo')) 'partNo': body['partNo'],
        if (body.containsKey('partCode')) 'partCode': body['partCode'],
      };
      return answer({'success': true, 'item': items[id]});
    }
    return http.Response('{"success":false,"error":"no route"}', 404);
  });
}

Map<String, dynamic> _fullRecord() => {
  'id': 7,
  'name': 'Bracket',
  'displayName': 'Bracket',
  'partCode': 'SADP7',
  'groupId': 2,
  'unitId': 1,
  'usageCount': 4,
  'updatedAt': '2026-12-01T10:00:00.000Z',
  'variationTree': [
    {
      'id': 11,
      'kind': 'property',
      'name': 'Alloy',
      'children': [
        {'id': 12, 'parentNodeId': 11, 'kind': 'value', 'name': 'MS'},
      ],
    },
  ],
  'dies': [
    {'id': '3', 'toolCode': 'D-3', 'dieType': 'blanking'},
  ],
  'developedFor': {
    'kind': 'client',
    'clientId': 9,
    'clientName': 'Acme',
    'companyName': 'Acme',
  },
  'dieRawPlans': [
    {
      'itemId': 7,
      'dieId': 3,
      'baseline': PenPaperBaseline.blank().toJson(),
    },
  ],
  'routes': [
    {
      'id': 70,
      'partId': 7,
      'version': 1,
      'status': 'active',
      'steps': [
        {'seq': 1, 'stageId': 2, 'stageName': 'Shearing'},
      ],
    },
  ],
};

UpdateItemInput _rename(int id, String name, {List<String>? dieIds}) =>
    UpdateItemInput(
      id: id,
      name: name,
      displayName: name,
      groupId: 2,
      unitId: 1,
      dieIds: dieIds ?? const ['3'],
      variationTree: const [
        ItemVariationNodeInput(
          id: 11,
          kind: ItemVariationNodeKind.property,
          name: 'Alloy',
          children: [
            ItemVariationNodeInput(
              id: 12,
              parentNodeId: 11,
              kind: ItemVariationNodeKind.value,
              name: 'MS',
            ),
          ],
        ),
      ],
    );

void main() {
  late Database outboxDb;
  late Database replica;
  late _Server server;
  late OutboxSyncEngine engine;
  late PendingOverlay overlay;
  late _NoNetwork remote;
  late LocalFirstItemRepository items;
  int? cursor;

  setUp(() async {
    sqfliteFfiInit();
    outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final statement in OutboxStore.schemaStatements) {
      await outboxDb.execute(statement);
    }
    replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final table in const ['local_items', 'local_dies']) {
      await replica.execute(
        'CREATE TABLE $table (id INTEGER PRIMARY KEY, name TEXT, '
        'is_archived INTEGER DEFAULT 0, raw_payload_json TEXT)',
      );
    }
    await replica.insert('local_items', {
      'id': 7,
      'name': 'Bracket',
      'raw_payload_json': jsonEncode(_fullRecord()),
    });
    await replica.insert('local_dies', {
      'id': 4,
      'name': 'D-4',
      'raw_payload_json': jsonEncode({'id': 4, 'toolCode': 'D-4'}),
    });
    cursor = 40;
    server = _Server();
    final store = OutboxStore(outboxDb);
    engine = OutboxSyncEngine(
      store: store,
      client: server.client,
      baseUrl: 'http://srv',
    );
    overlay = PendingOverlay(
      store: () async => store,
      replicaCursor: () async => cursor,
    );
    remote = _NoNetwork();
    items = LocalFirstItemRepository(
      remote: remote,
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      clock: () => DateTime.utc(2026, 12, 8, 11),
      reader: ReplicaReader(
        replica: () async => replica,
        isHydrated: () => true,
        freshness: ReplicaFreshness(),
        overlay: overlay,
      ),
    );
  });

  tearDown(() async {
    engine.dispose();
    await outboxDb.close();
    await replica.close();
  });

  test('a part opens and is prepared for a save from this computer alone', () async {
    final part = await items.getItemFresh(7);
    expect(part!.name, 'Bracket');
    expect((await items.getDieRawPlans(7)).keys, [3]);
    expect((await items.localRoutes(7))!.single['id'], 70);
    expect(remote.asked, isEmpty, reason: 'no server between click and part');
  });

  test('an edit saves at once with the line down, and reaches the server '
      'when it is back', () async {
    final saved = await items.updateItem(_rename(7, 'Bracket L', dieIds: ['3', '4']));
    expect(saved.name, 'Bracket L');
    expect(remote.asked, isEmpty);

    // The next open, and the next save, start from the edit.
    final again = await items.getItemFresh(7);
    expect(again!.name, 'Bracket L');
    expect(again.usageCount, 4, reason: 'what the save does not carry stays');
    expect(again.dies.map((d) => d.toolCode), ['D-3', 'D-4'],
        reason: 'a die linked here is named from its copy');
    expect(again.developedFor.clientName, 'Acme');
    expect((await items.getDieRawPlans(7)).keys, [3],
        reason: 'the record stays whole');
    expect((await overlay.rowsFor('local_items'))['7']!.state,
        PendingState.waiting);

    server.reachable = true;
    await engine.flushNow();
    final sent = server.received.single;
    expect('${sent.method} ${sent.url.path}', 'PATCH /api/items/7');
    expect((jsonDecode(sent.body) as Map)['name'], 'Bracket L');

    // Saved; the server answered shorter than the record, which stays whole
    // until the replica has the server's own.
    final row = (await overlay.rowsFor('local_items'))['7']!;
    expect(row.state, PendingState.saved);
    expect(row.row!['dieRawPlans'], isNotEmpty);
  });

  test('a new part: temporary id, its later saves wait on it, and the sheet '
      'learns the server\'s number', () async {
    final created = await items.createItem(
      const CreateItemInput(
        name: 'Hinge',
        displayName: 'Hinge',
        groupId: 2,
        unitId: 1,
        variationTree: [
          ItemVariationNodeInput(
            kind: ItemVariationNodeKind.property,
            name: 'Alloy',
          ),
        ],
      ),
    );
    expect(created.id, isNegative);
    expect(created.partCode, '', reason: 'the server numbers it: Pending');
    final node = created.variationTree.single.id;
    expect(node, isNegative, reason: 'a node new here has its own id');
    expect(
      ItemVariationNodeRequest.fromInput(
        ItemVariationNodeInput(
          id: node,
          kind: ItemVariationNodeKind.property,
          name: 'Alloy',
        ),
      ).toJson()['id'],
      isNull,
      reason: 'sent as new; the server refuses ids under 1',
    );

    await items.updateItem(_rename(created.id, 'Hinge L', dieIds: const []));
    await items.saveSectionTree(created.id, const {'die': 'item'});
    await items.saveDieRawPlan(created.id, 3, PenPaperBaseline.blank());
    expect((await items.getItemFresh(created.id))!.name, 'Hinge L');
    expect((await items.getDieRawPlans(created.id)).keys, [3]);
    expect(remote.asked, isEmpty);

    final renumbered = <(int, int)>[];
    final sub = overlay.renumbered.listen(renumbered.add);
    addTearDown(sub.cancel);

    server.reachable = true;
    await engine.flushNow();
    expect(
      [for (final r in server.received) '${r.method} ${r.url.path}'],
      [
        'POST /api/items',
        'PATCH /api/items/501',
        'PUT /api/items/501/section-tree',
        'PUT /api/items/501/die-raw-plans/3',
      ],
    );
    await overlay.refresh();
    await Future<void>.delayed(Duration.zero); // the event's own turn
    expect(renumbered, contains((created.id, 501)));
    expect(overlay.resolve(created.id), 501);

    // Asked for by the temporary id the sheet still holds: found.
    final numbered = await items.getItemFresh(created.id);
    expect(numbered!.id, 501);
    expect(numbered.partCode, isNot(''), reason: 'the code arrived');
  });

  // Owner, 2026-12-14, Action › Dolly › Patti 10: "part no. is also not saving
  // and part code is also not being generated automatically". A die attached
  // before the server had numbered the part sent the part's own blank code
  // back with it, and the server cleared the code it had just given.
  test('a die, a machine or a raw plan put on a part the server has not '
      'numbered yet leaves its number and code to the server', () async {
    final provider = ItemsProvider(repository: items);
    addTearDown(provider.dispose);
    final part = await provider.createItem(
      const CreateItemInput(
        name: 'Patti',
        displayName: 'Patti',
        groupId: 2,
        unitId: 1,
      ),
    );
    expect(part!.id, isNegative);
    await provider.setItemLinks(part.id, dieIds: const ['4']);
    await provider.setItemLinks(part.id, machineIds: const ['9']);
    await provider.setItemPenPaperBaseline(part.id, PenPaperBaseline.blank());

    server.reachable = true;
    await engine.flushNow();
    for (final r in server.received) {
      final body = jsonDecode(r.body) as Map;
      expect(body.containsKey('partNo'), isFalse, reason: '${r.method} ${r.body}');
      expect(body.containsKey('partCode'), isFalse, reason: r.method);
    }
    expect(server.items[501]!['partCode'], 'SADP501');
  });

  test('a part naming a Group, a company and a die made in the same Save '
      'goes out naming the server\'s numbers', () async {
    final q = QueuedSave(engine);
    Future<int> made(String table, String endpoint, String name, {bool text = false}) async =>
        (await q.save(
          table: table,
          operationType: 'test.create',
          method: 'POST',
          endpoint: endpoint,
          body: {'name': name},
          row: (_) => {'name': name},
          label: name,
          idAsText: text,
        )).tempId;
    final group = await made('local_groups', '/api/groups', 'Hinges');
    final company = await made('local_clients', '/api/clients', 'Bharat');
    final die = await made('local_dies', '/api/dies', 'D-9', text: true);

    final created = await items.createItem(
      CreateItemInput(
        name: 'Hinge',
        displayName: 'Hinge',
        groupId: group,
        unitId: 1,
        dieIds: ['$die', '3'],
        developedFor: DevelopedFor(kind: DevelopedForKind.client, clientId: company),
      ),
    );
    expect(created.id, isNegative);
    expect(remote.asked, isEmpty);

    server.reachable = true;
    await engine.flushNow();
    expect(
      [for (final r in server.received) '${r.method} ${r.url.path}'],
      ['POST /api/groups', 'POST /api/clients', 'POST /api/dies', 'POST /api/items'],
    );
    final part = jsonDecode(server.received.last.body) as Map<String, dynamic>;
    expect(part['groupId'], 501);
    expect(part['dieIds'], [503, '3']);
    expect(jsonEncode(part), isNot(contains('{ref:')));
    expect(jsonEncode(part), contains('"clientId":502'));
  });

  test('routes save here, by the server\'s rules', () async {
    final routes = ProcessRouteService(
      baseUrl: 'http://srv',
      localRoutes: items.localRoutes,
      recordRoutes: items.recordRoutes,
    );
    const steps = [RouteStep(stageId: 2), RouteStep(stageId: 5)];
    await expectLater(
      routes.save(7, steps),
      throwsA(isA<RouteActiveException>()),
      reason: 'an active route is changed by a new version',
    );
    final draft = await routes.save(7, steps, status: 'draft');
    expect([for (final r in draft) '${r.status.wire} v${r.version}'],
        ['active v1', 'draft v2']);
    expect(draft.last.steps.first.stageName, 'Shearing',
        reason: 'the stage name comes from a route that uses it');

    final versioned = await routes.declareVersion(7, steps);
    expect([for (final r in versioned) '${r.status.wire} v${r.version}'],
        ['active v3', 'draft v2', 'retired v1']);
    expect(
      [for (final r in (await routes.localRoutesFor(7))!) r.version],
      [3, 2, 1],
      reason: 'the part opens with them',
    );
    expect(remote.asked, isEmpty);

    server.reachable = true;
    await engine.flushNow();
    expect(
      [for (final r in server.received) '${r.method} ${r.url.path}'],
      ['POST /api/items/7/routes', 'POST /api/items/7/routes/versions'],
    );
  });

  test('a part this computer does not hold whole saves the old way', () async {
    await replica.update(
      'local_items',
      {'raw_payload_json': jsonEncode({'id': 7, 'name': 'Bracket'})},
    );
    await expectLater(
      items.updateItem(_rename(7, 'X')),
      throwsA(isA<SocketException>()),
    );
    expect(remote.asked, [#updateItem]);
    expect(await outboxDb.query('client_outbox'), isEmpty);
  });

  test('a sheet row keeps its edits when its part is renumbered', () {
    final draft = SheetDraft(sheetKey: 'items', entityId: -3)
      ..set(1, const CellValue(columnId: 1, textValue: 'typed'));
    expect(draft.renumber(-4, 9), isFalse);
    expect(draft.renumber(-3, 501), isTrue);
    expect(draft.entityId, 501);
    expect(draft.isDirtySinceSave, isTrue);
    expect(draft.get(1)!.textValue, 'typed');
  });
}
