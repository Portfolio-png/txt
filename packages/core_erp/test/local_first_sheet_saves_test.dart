import 'dart:convert';
import 'dart:io';

import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/core/sync/queued_save.dart';
import 'package:core_erp/core/sync/replica_freshness.dart';
import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:core_erp/features/clients/data/repositories/api_client_repository.dart'
    show ClientApiException;
import 'package:core_erp/features/clients/data/repositories/client_repository.dart';
import 'package:core_erp/features/clients/data/repositories/local_first_client_repository.dart';
import 'package:core_erp/features/clients/domain/client_inputs.dart';
import 'package:core_erp/features/clients/domain/party_contact.dart';
import 'package:core_erp/features/groups/data/repositories/group_repository.dart';
import 'package:core_erp/features/groups/data/repositories/local_first_group_repository.dart';
import 'package:core_erp/features/groups/domain/group_inputs.dart';
import 'package:core_erp/features/items/data/sheet_property_repository.dart';
import 'package:core_erp/features/items/domain/sheet_property.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Docs/architecture/18-local-first-writes.md, Phase 1, the sheet's other
// records: a new Group or Type, a company, its people and the sheet's own
// property columns are saved on this computer and sent by the queue, so a
// Save never waits on the server for them — line up or down.

/// Fails the test if anything asks the network directly.
class _NoNetwork implements GroupRepository, ClientRepository, SheetPropertyRepository {
  final List<Symbol> asked = <Symbol>[];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    asked.add(invocation.memberName);
    throw const SocketException('Network is unreachable');
  }
}

/// The server as far as these saves go: numbers what it is sent and
/// remembers every request.
class _Server {
  bool reachable = false;
  int changelog = 40;
  int nextId = 801;
  final List<http.Request> received = <http.Request>[];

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

    if (request.method == 'POST' && path == '/api/groups') {
      return answer({
        'success': true,
        'group': {...body, 'id': nextId++},
      });
    }
    if (request.method == 'POST' && path == '/api/clients') {
      return answer({
        'success': true,
        'client': {...body, 'id': nextId++, 'contacts': <Object>[]},
      });
    }
    final contacts = RegExp(r'^/api/clients/(\d+)/contacts(?:/(\d+))?$').firstMatch(path);
    if (contacts != null) {
      final person = contacts.group(2);
      return answer({
        'success': true,
        'contact': {
          ...body,
          'id': person == null ? nextId++ : int.parse(person),
          'partyId': int.parse(contacts.group(1)!),
        },
      });
    }
    if (path.startsWith('/api/item-sheet-properties')) {
      final id = RegExp(r'/(\d+)').firstMatch(path)?.group(1);
      return answer({
        'success': true,
        'property': {
          'id': id == null ? nextId++ : int.parse(id),
          'key': '${body['name'] ?? ''}'.toLowerCase(),
          'name': body['name'] ?? body['displayName'] ?? 'x',
          'kind': body['kind'] ?? 'text',
          'options': body['options'] ?? <Object>[],
        },
      });
    }
    return http.Response('{"success":false,"error":"no route"}', 404);
  });

  List<String> get calls => [
    for (final r in received) '${r.method} ${r.url.path}',
  ];
}

void main() {
  late Database outboxDb;
  late Database replica;
  late _Server server;
  late OutboxSyncEngine engine;
  late PendingOverlay overlay;
  late ReplicaReader reader;
  late _NoNetwork remote;
  int? cursor;

  setUp(() async {
    sqfliteFfiInit();
    outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final statement in OutboxStore.schemaStatements) {
      await outboxDb.execute(statement);
    }
    replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final table in const [
      'local_groups',
      'local_clients',
      'local_item_sheet_properties',
    ]) {
      await replica.execute(
        'CREATE TABLE $table (id INTEGER PRIMARY KEY, name TEXT, '
        'is_archived INTEGER DEFAULT 0, raw_payload_json TEXT)',
      );
    }
    await replica.insert('local_groups', {
      'id': 1,
      'name': 'Primary Group',
      'raw_payload_json': jsonEncode({
        'id': 1,
        'name': 'Primary Group',
        'groupType': 'item',
      }),
    });
    await replica.insert('local_clients', {
      'id': 9,
      'name': 'Acme',
      'raw_payload_json': jsonEncode({
        'id': 9,
        'name': 'Acme',
        'contacts': [
          {'id': 31, 'name': 'Ravi', 'isPrimary': true, 'phone': '98'},
        ],
        'contactName': 'Ravi',
        'phone': '98',
      }),
    });
    for (final (id, name, position, isDefault) in const [
      (61, 'Alloy', 1, true),
      (62, 'Finish', 2, false),
    ]) {
      await replica.insert('local_item_sheet_properties', {
        'id': id,
        'name': name,
        'raw_payload_json': jsonEncode({
          'id': id,
          'key': name.toLowerCase(),
          'name': name,
          'kind': 'select',
          'position': position,
          'options': ['A'],
          'isDefault': isDefault,
        }),
      });
    }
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
    reader = ReplicaReader(
      replica: () async => replica,
      isHydrated: () => true,
      freshness: ReplicaFreshness(),
      overlay: overlay,
    );
    remote = _NoNetwork();
  });

  tearDown(() async {
    engine.dispose();
    await outboxDb.close();
    await replica.close();
  });

  LocalFirstGroupRepository groups() => LocalFirstGroupRepository(
    remote: remote,
    replica: () async => replica,
    isHydrated: () => true,
    outbox: () => engine,
    reader: reader,
    clock: () => DateTime.utc(2026, 12, 8, 11),
  );

  LocalFirstClientRepository clients() => LocalFirstClientRepository(
    remote: remote,
    replica: () async => replica,
    isHydrated: () => true,
    outbox: () => engine,
    reader: reader,
    clock: () => DateTime.utc(2026, 12, 8, 11),
  );

  LocalFirstSheetPropertyRepository properties() =>
      LocalFirstSheetPropertyRepository(
        remote: remote,
        reader: reader,
        outbox: () => engine,
        clock: () => DateTime.utc(2026, 12, 8, 11),
      );

  Future<Map<String, dynamic>> sent(int at) async =>
      jsonDecode(server.received[at].body) as Map<String, dynamic>;

  test('QueuedSave.ref: a server id as it is, a waiting record as {ref:}, '
      'the server id once known', () async {
    final q = QueuedSave(engine);
    expect(await q.ref(null), isNull);
    expect(await q.ref(7), 7);
    expect(await q.ref('7'), '7');
    final made = await q.save(
      table: 'local_groups',
      operationType: 'groups.create',
      method: 'POST',
      endpoint: '/api/groups',
      body: {'name': 'Brackets'},
      row: (_) => {'name': 'Brackets'},
      label: 'Group Brackets',
    );
    expect(made.tempId, isNegative);
    expect(made.row['id'], made.tempId);
    expect(await q.ref(made.tempId), startsWith('{ref:'));
    expect(await q.ref('${made.tempId}'), startsWith('{ref:'),
        reason: 'a die id travels as text');
    expect(await q.keyOf(made.tempId), made.tempId);

    server.reachable = true;
    await engine.flushNow();
    expect(await q.ref(made.tempId), 801);
    expect(await q.keyOf(made.tempId), 801);
  });

  test('a new Group and a Type under it save with the line down, filed '
      'as the server files them, and go out joined', () async {
    final repo = groups();
    // The sheet names a unit (item_sheet_binding _unitForNewGroup): the
    // server refuses an item group without one, and so does this computer.
    final group = await repo.createGroup(
      const CreateGroupInput(name: 'Brackets', unitId: 1),
    );
    expect(group.id, isNegative);
    expect(group.parentGroupId, 1,
        reason: 'a new top-level group sits under Primary Group');
    final type = await repo.createGroup(
      CreateGroupInput(name: 'L brackets', parentGroupId: group.id, unitId: 1),
    );
    expect(type.parentGroupId, group.id);
    expect(remote.asked, isEmpty, reason: 'no server between click and Save');
    expect((await repo.getGroups()).map((g) => g.name),
        containsAll(['Brackets', 'L brackets']));

    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, ['POST /api/groups', 'POST /api/groups']);
    expect((await sent(0))['parentGroupId'], isNull,
        reason: 'the server files it itself');
    expect((await sent(1))['parentGroupId'], 801,
        reason: 'the Type lands under the Group the server numbered');
  });

  test('the groups screen with covers keeps a group made offline, and falls '
      'back to the copy when the server cannot be reached', () async {
    final repo = groups();
    final made = await repo.createGroup(const CreateGroupInput(name: 'Brackets', unitId: 1));
    final shown = await repo.getGroups(withCovers: true);
    expect(shown.map((g) => g.id), containsAll([1, made.id]));
    expect(remote.asked, [#getGroups]);
  });

  test('a company and its people save with the line down; the first person '
      'is the main contact', () async {
    final repo = clients();
    await expectLater(
      repo.createClient(const CreateClientInput(name: ' acme ')),
      throwsA(isA<ClientApiException>()),
      reason: 'the server refuses the same name; so does this computer',
    );
    final company = await repo.createClient(
      const CreateClientInput(name: 'Bharat Forge'),
    );
    expect(company.id, isNegative);
    final person = await repo.addContact(
      company.id,
      const PartyContact(name: 'Meera', phone: '99'),
    );
    expect(person.id, isNegative);
    expect(person.isPrimary, isTrue);
    final again = (await repo.getClients()).firstWhere((c) => c.id == company.id);
    expect(again.name, 'Bharat Forge');
    expect(again.contacts.map((c) => c.name), ['Meera']);
    expect(again.contactName, 'Meera', reason: 'the main contact is mirrored');
    expect(remote.asked, isEmpty);

    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, ['POST /api/clients', 'POST /api/clients/801/contacts']);

    // The person's answer is the person: the company's row is not taken over
    // by it while the replica catches up.
    final shown = (await repo.getClients()).firstWhere((c) => c.id == 801);
    expect(shown.name, 'Bharat Forge');
    expect(shown.contacts.map((c) => c.name), ['Meera']);
  });

  test('a second person on a held company is not its main contact; an edit '
      'keeps who is main', () async {
    final repo = clients();
    final added = await repo.addContact(9, const PartyContact(name: 'Anil'));
    expect(added.isPrimary, isFalse);
    final edited = await repo.updateContact(
      9,
      const PartyContact(id: 31, name: 'Ravi K', phone: '98'),
    );
    expect(edited.isPrimary, isTrue);
    final acme = (await repo.getClients()).single;
    expect(acme.contacts.map((c) => c.name), ['Ravi K', 'Anil']);
    expect(acme.contactName, 'Ravi K');

    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, [
      'POST /api/clients/9/contacts',
      'PATCH /api/clients/9/contacts/31',
    ]);
  });

  test('property columns: added, refused as the server refuses, changed and '
      'deleted with the line down', () async {
    final repo = properties();
    await expectLater(
      repo.create(name: ' finish ', kind: 'text'),
      throwsA(isA<SheetPropertyException>().having(
        (e) => e.code, 'code', 'property_exists',
      )),
    );
    final made = await repo.create(name: 'Plating', kind: 'select', options: ['Zinc']);
    expect(made.id, isNegative);
    expect(made.position, 3, reason: 'after the last column');
    await repo.addOption(made.id, 'Nickel');
    await repo.removeOption(62, 'A');
    await expectLater(
      repo.remove(61),
      throwsA(isA<SheetPropertyException>().having(
        (e) => e.code, 'code', 'default_property',
      )),
    );
    await repo.remove(62);
    final list = await repo.list();
    expect(list.map((p) => p.name), ['Alloy', 'Plating']);
    expect(list.last.options, ['Zinc', 'Nickel']);
    expect(remote.asked, isEmpty);

    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, [
      'POST /api/item-sheet-properties',
      'POST /api/item-sheet-properties/801/options',
      'DELETE /api/item-sheet-properties/62/options',
      'DELETE /api/item-sheet-properties/62',
    ]);
    expect(server.received[2].url.queryParameters['label'], 'A');
  });

  test('without a queue (tests, demo) every write still goes to the server', () async {
    final repo = LocalFirstGroupRepository(
      remote: remote,
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => null,
      reader: reader,
    );
    await expectLater(
      repo.createGroup(const CreateGroupInput(name: 'X')),
      throwsA(isA<SocketException>()),
    );
    expect(remote.asked, [#createGroup]);
  });
}
