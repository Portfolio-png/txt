import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/core/media/file_cache.dart';
import 'package:core_erp/core/sync/generic_upload_step.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/core/sync/replica_freshness.dart';
import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:core_erp/features/clients/data/repositories/api_sub_contractor_repository.dart';
import 'package:core_erp/features/clients/data/repositories/client_repository.dart';
import 'package:core_erp/features/clients/data/repositories/local_first_client_repository.dart';
import 'package:core_erp/features/clients/data/repositories/local_first_sub_contractor_repository.dart';
import 'package:core_erp/features/clients/data/repositories/sub_contractor_repository.dart';
import 'package:core_erp/features/clients/domain/client_inputs.dart';
import 'package:core_erp/features/clients/domain/sub_contractor_inputs.dart';
import 'package:core_erp/features/groups/data/repositories/api_group_repository.dart';
import 'package:core_erp/features/groups/data/repositories/group_repository.dart';
import 'package:core_erp/features/groups/data/repositories/local_first_group_repository.dart';
import 'package:core_erp/features/groups/domain/group_inputs.dart';
import 'package:core_erp/features/units/data/repositories/api_unit_repository.dart';
import 'package:core_erp/features/units/data/repositories/local_first_unit_repository.dart';
import 'package:core_erp/features/units/data/repositories/unit_repository.dart';
import 'package:core_erp/features/units/domain/unit_inputs.dart';
import 'package:core_erp/features/vendors/data/repositories/api_vendor_repository.dart';
import 'package:core_erp/features/vendors/data/repositories/local_first_vendor_repository.dart';
import 'package:core_erp/features/vendors/domain/vendor_group.dart';
import 'package:core_erp/features/vendors/domain/vendor_inputs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Docs/architecture/18-local-first-writes.md, Phase 2 leftovers:
// units, groups' own screen (edit/archive/restore/delete/assign/overview),
// vendor groups + members, and sub-contractors + queued photo.

class _NoNetwork
    implements
        UnitRepository,
        GroupRepository,
        ClientRepository,
        SubContractorRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Network is unreachable');
}

class _Server {
  bool reachable = false;
  bool refuseUnitDelete = false;
  int changelog = 50;
  int nextId = 950;
  final List<http.Request> received = <http.Request>[];

  http.Response _answer(Map<String, dynamic> json, [int status = 200]) {
    changelog += 1;
    return http.Response(
      jsonEncode(json),
      status,
      headers: {'x-paper-change-id': '$changelog'},
    );
  }

  late final MockClient api = MockClient((request) async {
    if (!reachable) throw const SocketException('Network is unreachable');
    received.add(request);
    final path = request.url.path;
    final method = request.method;
    final body = request.body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(request.body) as Map<String, dynamic>;

    if (path == '/api/upload/generic') {
      return _answer({
        'success': true,
        'intent': {
          'upload': {
            'uploadUrl': 'https://storage.test/k/sub-photo',
            'headers': {'Content-Type': body['contentType']},
            'objectKey': 'k/sub-photo',
            'viewUrl': 'https://files.test/k/sub-photo',
          },
        },
      });
    }

    if (method == 'DELETE') {
      if (path.startsWith('/api/units/') && refuseUnitDelete) {
        return _answer({'success': false, 'error': 'Unit is in use.'}, 409);
      }
      return _answer({'success': true});
    }

    if (path == '/api/units') {
      final id = nextId++;
      return _answer({'success': true, 'unit': {...body, 'id': id}}, 201);
    }
    if (path.startsWith('/api/units/')) {
      final id = int.parse(path.split('/').last);
      return _answer({'success': true, 'unit': {...body, 'id': id}});
    }

    if (path == '/api/groups') {
      final id = nextId++;
      return _answer({'success': true, 'group': {...body, 'id': id}}, 201);
    }
    final groupItems = RegExp(r'^/api/groups/(\d+)/items$').firstMatch(path);
    if (groupItems != null) {
      final id = int.parse(groupItems.group(1)!);
      final ids = body['itemIds'] as List<dynamic>? ?? const [];
      return _answer({
        'success': true,
        'group': {'id': id, 'name': 'Combo'},
        'assignedCount': ids.length,
      }, 201);
    }
    if (path.startsWith('/api/groups/')) {
      final parts = path.split('/');
      final id = int.parse(parts[3]);
      final isArchive = path.endsWith('/archive');
      final isUnarchive = path.endsWith('/unarchive');
      return _answer({
        'success': true,
        'group': {
          ...body,
          'id': id,
          if (isArchive) 'isArchived': true,
          if (isUnarchive) 'isArchived': false,
        },
      });
    }

    if (path == '/api/vendors/groups') {
      final id = nextId++;
      return _answer({'success': true, 'group': {...body, 'id': id}}, 201);
    }
    final vendorMembers = RegExp(
      r'^/api/vendors/groups/(\d+)/members$',
    ).firstMatch(path);
    if (vendorMembers != null) {
      final id = int.parse(vendorMembers.group(1)!);
      final ids = body['vendorIds'] as List<dynamic>? ?? const [];
      return _answer({
        'success': true,
        'group': {'id': id, 'name': 'Group', 'vendorCount': ids.length},
      });
    }
    if (path.startsWith('/api/vendors/groups/')) {
      final id = int.parse(path.split('/').last);
      return _answer({'success': true, 'group': {...body, 'id': id}});
    }
    if (path == '/api/vendors') {
      final id = nextId++;
      return _answer({'success': true, 'vendor': {...body, 'id': id}}, 201);
    }

    if (path == '/api/clients') {
      final id = nextId++;
      return _answer({'success': true, 'client': {...body, 'id': id}}, 201);
    }
    final subCreate = RegExp(
      r'^/api/clients/(\d+)/sub-contractors$',
    ).firstMatch(path);
    if (subCreate != null) {
      final clientId = int.parse(subCreate.group(1)!);
      final id = nextId++;
      return _answer({
        'success': true,
        'subContractor': {...body, 'id': id, 'clientId': clientId},
      }, 201);
    }
    if (path.startsWith('/api/sub-contractors/')) {
      final id = int.parse(path.split('/').last);
      return _answer({
        'success': true,
        'subContractor': {...body, 'id': id, 'clientId': 9},
      });
    }

    if (path.startsWith('/api/items')) {
      final id = nextId++;
      return _answer({'success': true, 'item': {...body, 'id': id}}, 201);
    }

    return _answer({'success': true});
  });

  late final MockClient storage = MockClient((request) async {
    if (!reachable) throw const SocketException('Network is unreachable');
    received.add(request);
    return http.Response('', 200);
  });

  List<String> get calls => [for (final r in received) '${r.method} ${r.url.path}'];

  Map<String, dynamic> sent(String call) =>
      jsonDecode(
            received.firstWhere((r) => '${r.method} ${r.url.path}' == call).body,
          )
          as Map<String, dynamic>;
}

void main() {
  late Database outboxDb;
  late Database replica;
  late _Server server;
  late OutboxSyncEngine engine;
  late ReplicaReader reader;
  late LocalFirstUnitRepository units;
  late LocalFirstGroupRepository groups;
  late LocalFirstVendorRepository vendors;
  late LocalFirstClientRepository clients;
  late LocalFirstSubContractorRepository subContractors;

  setUp(() async {
    FileCache.instance.useDirectory(null);
    sqfliteFfiInit();
    outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in OutboxStore.schemaStatements) {
      await outboxDb.execute(s);
    }
    replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final table in const [
      'local_units',
      'local_groups',
      'local_items',
      'local_vendors',
      'local_vendor_groups',
      'local_clients',
      'local_sub_contractors',
    ]) {
      await replica.execute(
        'CREATE TABLE $table (id INTEGER PRIMARY KEY, name TEXT, '
        'symbol TEXT, client_id INTEGER, is_archived INTEGER DEFAULT 0, '
        'raw_payload_json TEXT)',
      );
    }

    Future<void> put(String table, Map<String, dynamic> row) =>
        replica.insert(table, {
          'id': row['id'],
          'name': row['name'] ?? '',
          if (table == 'local_units') 'symbol': row['symbol'] ?? '',
          if (table == 'local_sub_contractors') 'client_id': row['clientId'],
          'raw_payload_json': jsonEncode(row),
        });

    await put('local_units', {
      'id': 1,
      'name': 'Kilogram',
      'symbol': 'kg',
      'unitGroupId': 10,
      'unitGroupName': 'Weight',
      'conversionFactor': 1.0,
      'conversionBaseUnitId': null,
      'isArchived': false,
      'usageCount': 5,
    });
    await put('local_units', {
      'id': 2,
      'name': 'Piece',
      'symbol': 'pc',
      'isArchived': false,
      'usageCount': 0,
    });
    await put('local_groups', {
      'id': 1,
      'name': 'Primary Group',
      'groupType': 'item',
      'groupStructure': 'hierarchical',
      'parentGroupId': null,
      'unitId': 2,
      'isArchived': false,
      'itemCount': 0,
    });
    await put('local_groups', {
      'id': 2,
      'name': 'Clips',
      'groupType': 'item',
      'groupStructure': 'hierarchical',
      'parentGroupId': 1,
      'unitId': 2,
      'isArchived': false,
      'itemCount': 1,
    });
    await put('local_groups', {
      'id': 3,
      'name': 'Clip Child',
      'groupType': 'item',
      'groupStructure': 'hierarchical',
      'parentGroupId': 2,
      'unitId': 2,
      'isArchived': false,
      'itemCount': 0,
    });
    await put('local_groups', {
      'id': 4,
      'name': 'Raw Materials',
      'groupType': 'item',
      'groupStructure': 'hierarchical',
      'parentGroupId': null,
      'unitId': 1,
      'systemKey': 'raw_materials',
      'isArchived': false,
      'itemCount': 0,
    });
    await put('local_groups', {
      'id': 5,
      'name': 'Combo Set',
      'groupType': 'item',
      'groupStructure': 'combination',
      'parentGroupId': null,
      'isArchived': false,
      'itemCount': 0,
    });
    await put('local_items', {
      'id': 20,
      'name': 'Clip 10mm',
      'displayName': 'Clip 10mm',
      'groupId': 2,
      'unitId': 2,
      'isArchived': false,
      'combinationGroupIds': <int>[],
    });
    await put('local_vendors', {
      'id': 11,
      'name': 'Alpha Steel',
      'vendorGroupId': null,
      'isArchived': false,
    });
    await put('local_vendor_groups', {
      'id': 30,
      'name': 'Steel Suppliers',
      'vendorCount': 0,
    });
    await put('local_clients', {
      'id': 9,
      'name': 'Acme Motors',
      'isArchived': false,
      'contacts': const <Object>[],
    });
    await put('local_sub_contractors', {
      'id': 40,
      'clientId': 9,
      'clientName': 'Acme Motors',
      'name': 'Shinde Works',
      'phone': '90001',
    });

    server = _Server();
    final store = OutboxStore(outboxDb);
    engine = OutboxSyncEngine(
      store: store,
      client: server.api,
      uploadClient: server.storage,
      baseUrl: 'http://srv',
      runners: const {GenericUploadStep.operationType: GenericUploadStep.run},
    );
    reader = ReplicaReader(
      replica: () async => replica,
      isHydrated: () => true,
      freshness: ReplicaFreshness(),
      overlay: PendingOverlay(
        store: () async => store,
        replicaCursor: () async => 50,
      ),
    );
    final apiVendor = ApiVendorRepository(client: server.api, baseUrl: 'http://srv');
    units = LocalFirstUnitRepository(
      remote: _NoNetwork(),
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      reader: reader,
      clock: () => DateTime.utc(2026, 12, 9, 12),
    );
    groups = LocalFirstGroupRepository(
      remote: _NoNetwork(),
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      reader: reader,
      clock: () => DateTime.utc(2026, 12, 9, 12),
    );
    vendors = LocalFirstVendorRepository(
      remote: apiVendor,
      replica: () async => replica,
      isHydrated: () => true,
      fromJson: apiVendor.vendorFromJson,
      outbox: () => engine,
      reader: reader,
      clock: () => DateTime.utc(2026, 12, 9, 12),
    );
    clients = LocalFirstClientRepository(
      remote: _NoNetwork(),
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      reader: reader,
      clock: () => DateTime.utc(2026, 12, 9, 12),
    );
    subContractors = LocalFirstSubContractorRepository(
      remote: _NoNetwork(),
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      reader: reader,
      clock: () => DateTime.utc(2026, 12, 9, 12),
    );
  });

  tearDown(() async {
    await engine.drain();
    engine.dispose();
    await outboxDb.close();
    await replica.close();
  });

  // Q3: a record made here, sent, and edited from a screen that still holds
  // its temp id met itself in the "same name" check and was refused.
  group('A record edited by its temp id after the server numbered it (Q3)', () {
    Future<int> sendAndCopy(String table, Map<String, dynamic> row) async {
      server.reachable = true;
      await engine.flushNow();
      final serverId = server.nextId - 1;
      await replica.insert(table, {
        'id': serverId,
        'name': row['name'],
        if (table == 'local_units') 'symbol': row['symbol'],
        'raw_payload_json': jsonEncode({...row, 'id': serverId}),
      });
      return serverId;
    }

    test('a unit', () async {
      final made = await units.createUnit(
        const CreateUnitInput(name: 'Gram', symbol: 'g', unitGroupName: 'Weight', conversionFactor: 0.001),
      );
      await sendAndCopy('local_units', {
        'name': 'Gram', 'symbol': 'g', 'unitGroupName': 'Weight', 'conversionFactor': 0.001,
        'conversionBaseUnitId': 1, 'isArchived': false, 'usageCount': 0,
      });
      final edited = await units.updateUnit(
        UpdateUnitInput(id: made.id, name: 'Gram', symbol: 'g', unitGroupName: 'Weight', conversionFactor: 0.001),
      );
      expect(edited.name, 'Gram');
    });

    test('a group', () async {
      final made = await groups.createGroup(
        const CreateGroupInput(name: 'Hinges', unitId: 1, parentGroupId: 1),
      );
      await sendAndCopy('local_groups', {
        'name': 'Hinges', 'unitId': 1, 'parentGroupId': 1, 'groupType': 'item',
        'groupStructure': 'hierarchical', 'isArchived': false,
      });
      final edited = await groups.updateGroup(
        UpdateGroupInput(id: made.id, name: 'Hinges', unitId: 1, parentGroupId: 1, description: 'brass'),
      );
      expect(edited.name, 'Hinges');
    });

    test('a vendor and a vendor group', () async {
      final group = await vendors.createVendorGroup('Platers');
      await sendAndCopy('local_vendor_groups', {'name': 'Platers', 'vendorCount': 0});
      expect((await vendors.renameVendorGroup(group.id, 'Platers')).name, 'Platers');
    });
  });

  // Q1: the server refuses these every time; queued, one held the queue.
  test('a group with no name or no unit is refused here, before it is queued (Q1)', () async {
    await expectLater(
      groups.createGroup(const CreateGroupInput(name: '  ', unitId: 1)),
      throwsA(isA<GroupApiException>()),
    );
    await expectLater(
      groups.createGroup(const CreateGroupInput(name: 'Loose')),
      throwsA(isA<GroupApiException>().having((e) => e.message, 'message', contains('unit'))),
    );
    // A combination or component carries no unit of its own; a machine group none.
    await groups.createGroup(const CreateGroupInput(name: 'Kit', groupStructure: 'combination'));
    await groups.createGroup(const CreateGroupInput(name: 'Parts of', groupStructure: 'component'));
    await groups.createGroup(const CreateGroupInput(name: 'Presses', groupType: 'machine'));
    expect(await engine.store.db.query('client_outbox'), hasLength(3));
  });

  group('Units', () {
    test('create, edit, duplicate check and delete work offline; refused delete returns', () async {
      final made = await units.createUnit(
        const CreateUnitInput(
          name: 'Gram',
          symbol: 'g',
          unitGroupName: 'Weight',
          conversionFactor: 0.001,
        ),
      );
      expect(made.id, isNegative);
      expect(made.conversionBaseUnitId, 1);
      expect(made.conversionBaseUnitName, 'Kilogram');

      await expectLater(
        units.createUnit(const CreateUnitInput(name: 'Kilogram', symbol: 'kg')),
        throwsA(isA<UnitApiException>()),
      );

      await expectLater(
        units.updateUnit(
          const UpdateUnitInput(
            id: 1,
            name: 'Kilogram Renamed',
            symbol: 'kg',
          ),
        ),
        throwsA(isA<UnitApiException>()),
        reason: 'used unit cannot change identity offline',
      );

      final edited = await units.updateUnit(
        UpdateUnitInput(
          id: made.id,
          name: 'Gram Updated',
          symbol: 'g',
          unitGroupName: 'Weight',
          conversionFactor: 0.001,
        ),
      );
      expect(edited.name, 'Gram Updated');
      expect((await units.getUnits()).any((u) => u.name == 'Gram Updated'), isTrue);

      server.refuseUnitDelete = true;
      await units.deleteUnit(2);
      expect((await units.getUnits()).any((u) => u.id == 2), isFalse);

      server.reachable = true;
      await engine.flushNow();
      expect(server.calls, [
        'POST /api/units',
        'PATCH /api/units/950',
        'DELETE /api/units/2',
      ]);
      // Refused delete brings Piece back into the list.
      expect((await units.getUnits()).any((u) => u.id == 2), isTrue);
    });
  });

  group('Groups', () {
    test('edit, archive/restore guards, cascade delete, assignItems and offline overview', () async {
      await expectLater(
        groups.updateGroup(
          const UpdateGroupInput(
            id: 2,
            name: 'Clips',
            parentGroupId: 3,
            unitId: 2,
          ),
        ),
        throwsA(isA<GroupApiException>()),
        reason: 'cannot move under own descendant',
      );

      await expectLater(
        groups.updateGroup(
          const UpdateGroupInput(
            id: 4,
            name: 'Renamed System',
            parentGroupId: null,
            unitId: 1,
          ),
        ),
        throwsA(isA<GroupApiException>()),
        reason: 'system group cannot be renamed',
      );

      await expectLater(
        groups.archiveGroup(2),
        throwsA(isA<GroupApiException>()),
        reason: 'active child and item block archive',
      );

      final updated = await groups.updateGroup(
        const UpdateGroupInput(
          id: 3,
          name: 'Clip Child Renamed',
          parentGroupId: 2,
          unitId: 2,
        ),
      );
      expect(updated.name, 'Clip Child Renamed');

      final archivedChild = await groups.archiveGroup(3);
      expect(archivedChild.isArchived, isTrue);
      final restoredChild = await groups.restoreGroup(3);
      expect(restoredChild.isArchived, isFalse);

      final added = await groups.assignItemsToGroup(5, [20]);
      expect(added, 1);

      final overview = await groups.getGroupOverview(5);
      expect(overview.items.map((i) => i.itemId), [20]);

      await groups.deleteGroup(2);
      final remaining = await groups.getGroups();
      expect(remaining.any((g) => g.id == 2 || g.id == 3), isFalse);

      server.reachable = true;
      await engine.flushNow();
      expect(server.calls, [
        'PATCH /api/groups/3',
        'PATCH /api/groups/3/archive',
        'PATCH /api/groups/3/unarchive',
        'POST /api/groups/5/items',
        'DELETE /api/groups/2',
      ]);
    });
  });

  group('Vendor groups', () {
    test('create, rename, setMembers with offline vendor, and delete update both lists', () async {
      final newVendor = await vendors.createVendor(
        const CreateVendorInput(name: 'Beta Co'),
      );
      final group = await vendors.createVendorGroup('Fasteners');
      expect(group.id, isNegative);

      await expectLater(
        vendors.createVendorGroup('  fasteners '),
        throwsA(isA<VendorGroupException>()),
      );

      final renamed = await vendors.renameVendorGroup(group.id, 'Fasteners Pro');
      expect(renamed.name, 'Fasteners Pro');

      await vendors.setVendorGroupMembers(group.id, [11, newVendor.id]);
      final currentVendors = await vendors.getVendors();
      expect(
        currentVendors.where((v) => v.vendorGroupId == group.id).map((v) => v.name),
        containsAll(['Alpha Steel', 'Beta Co']),
      );
      expect(
        (await vendors.getVendorGroups()).firstWhere((g) => g.id == group.id).vendorCount,
        2,
      );

      await vendors.deleteVendorGroup(group.id);
      expect(
        (await vendors.getVendorGroups()).any((g) => g.id == group.id),
        isFalse,
      );
      expect(
        (await vendors.getVendors()).every((v) => v.vendorGroupId == null),
        isTrue,
      );

      server.reachable = true;
      await engine.flushNow();
      expect(server.calls, [
        'POST /api/vendors',
        'POST /api/vendors/groups',
        'PATCH /api/vendors/groups/951',
        'PUT /api/vendors/groups/951/members',
        'DELETE /api/vendors/groups/951',
      ]);
      expect(
        server.sent('PUT /api/vendors/groups/951/members')['vendorIds'],
        [11, 950],
      );
    });
  });

  group('Sub-contractors', () {
    test('create under offline client with queued photo, update, and delete', () async {
      await expectLater(
        subContractors.createSubContractor(
          9,
          const CreateSubContractorInput(name: '   '),
        ),
        throwsA(isA<SubContractorApiException>()),
      );
      final client = await clients.createClient(
        const CreateClientInput(name: 'New Buyer Co'),
      );
      final photoRef = await GenericUploadStep.queue(
        engine,
        bytes: Uint8List.fromList([1, 2, 3, 4]),
        fileName: 'face.png',
        contentType: 'image/png',
        label: 'Sub-contractor Photo',
      );
      final made = await subContractors.createSubContractor(
        client.id,
        CreateSubContractorInput(name: 'Kiran Works', photoUrl: photoRef),
      );
      expect(made.id, isNegative);
      expect(made.clientId, client.id);
      expect(
        (await subContractors.getSubContractors(client.id)).map((s) => s.name),
        ['Kiran Works'],
      );

      final edited = await subContractors.updateSubContractor(
        made.id,
        const UpdateSubContractorInput(name: 'Kiran Works Pvt', phone: '998877'),
      );
      expect(edited.name, 'Kiran Works Pvt');
      expect(edited.phone, '998877');

      await subContractors.deleteSubContractor(40);
      expect(
        (await subContractors.getAllSubContractors()).any((s) => s.id == 40),
        isFalse,
      );

      server.reachable = true;
      await engine.flushNow();
      expect(server.calls, [
        'POST /api/clients',
        'POST /api/upload/generic',
        'PUT /k/sub-photo',
        'POST /api/clients/950/sub-contractors',
        'PUT /api/sub-contractors/951',
        'DELETE /api/sub-contractors/40',
      ]);
      expect(
        server.sent('POST /api/clients/950/sub-contractors')['photoUrl'],
        'https://files.test/k/sub-photo',
      );
    });
  });
}
