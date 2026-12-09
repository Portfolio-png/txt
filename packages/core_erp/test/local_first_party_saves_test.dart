import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/core/media/file_cache.dart';
import 'package:core_erp/core/sync/generic_upload_step.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/core/sync/replica_freshness.dart';
import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:core_erp/features/clients/data/repositories/api_client_repository.dart'
    show ClientApiException;
import 'package:core_erp/features/clients/data/repositories/client_repository.dart';
import 'package:core_erp/features/clients/data/repositories/local_first_client_repository.dart';
import 'package:core_erp/features/clients/domain/client_inputs.dart';
import 'package:core_erp/features/vendors/data/repositories/api_vendor_repository.dart';
import 'package:core_erp/features/vendors/data/repositories/local_first_vendor_repository.dart';
import 'package:core_erp/features/vendors/data/repositories/vendor_repository.dart';
import 'package:core_erp/features/vendors/domain/vendor_inputs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Docs/architecture/18-local-first-writes.md, Phase 2: every client and
// vendor save — edit, archive, restore, remove, a person archived, a logo
// picked — finishes on this computer and goes out by the queue. The server's
// own rules that the copy can answer (same name; same GST at the same
// address) are made here at once; the rest come back red.

/// Fails the test if anything asks the network directly.
class _NoNetwork implements ClientRepository, VendorRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Network is unreachable');
}

class _Server {
  bool reachable = false;
  bool refuseRemoval = false;
  bool refuseUpload = false;
  int changelog = 40;
  int nextId = 901;
  final List<http.Request> received = <http.Request>[];
  final Map<String, Uint8List> stored = {};

  http.Response _answer(Map<String, dynamic> json, [int status = 200]) {
    changelog += 1;
    return http.Response(jsonEncode(json), status, headers: {'x-paper-change-id': '$changelog'});
  }

  late final MockClient api = MockClient((request) async {
    if (!reachable) throw const SocketException('Network is unreachable');
    received.add(request);
    final body = request.body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(request.body) as Map<String, dynamic>;
    final path = request.url.path;
    final m = request.method;
    if (path == '/api/upload/generic') {
      if (refuseUpload) {
        return _answer({'success': false, 'error': 'Pictures up to 10 MB.'}, 413);
      }
      return _answer({
        'success': true,
        'intent': {
          'upload': {
            'uploadUrl': 'https://storage.test/k/logo',
            'headers': {'Content-Type': body['contentType']},
            'objectKey': 'k/logo',
            'viewUrl': 'https://files.test/k/logo',
          },
        },
      });
    }
    if (m == 'DELETE' && refuseRemoval) {
      return _answer({
        'success': false,
        'code': 'in_use',
        'error': 'Still named on 3 parts.',
      }, 409);
    }
    if (m == 'DELETE') return _answer({'success': true});
    final party = RegExp(r'^/api/(clients|vendors)(?:/(\d+))?').firstMatch(path)!;
    final kind = party.group(1) == 'clients' ? 'client' : 'vendor';
    final id = party.group(2) == null ? nextId++ : int.parse(party.group(2)!);
    if (path.endsWith('/archive') || path.endsWith('/unarchive')) {
      return _answer({
        'success': true,
        kind: {'id': id, 'name': 'Acme', 'isArchived': path.endsWith('/archive')},
      });
    }
    if (path.contains('/contacts/')) {
      return _answer({'success': true, 'contact': {...body, 'id': 31}});
    }
    return _answer({'success': true, kind: {...body, 'id': id}});
  });

  late final MockClient storage = MockClient((request) async {
    if (!reachable) throw const SocketException('Network is unreachable');
    received.add(request);
    stored[request.url.path] = request.bodyBytes;
    return http.Response('', 200);
  });

  List<String> get calls => [for (final r in received) '${r.method} ${r.url.path}'];
}

void main() {
  late Database outboxDb;
  late Database replica;
  late _Server server;
  late OutboxSyncEngine engine;
  late ReplicaReader reader;
  late LocalFirstClientRepository clients;
  late LocalFirstVendorRepository vendors;

  setUp(() async {
    FileCache.instance.useDirectory(null);
    sqfliteFfiInit();
    outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final statement in OutboxStore.schemaStatements) {
      await outboxDb.execute(statement);
    }
    replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final table in const ['local_clients', 'local_vendors']) {
      await replica.execute(
        'CREATE TABLE $table (id INTEGER PRIMARY KEY, name TEXT, '
        'is_archived INTEGER DEFAULT 0, raw_payload_json TEXT)',
      );
    }
    Future<void> put(String table, Map<String, dynamic> row) => replica.insert(table, {
      'id': row['id'],
      'name': row['name'],
      'raw_payload_json': jsonEncode(row),
    });
    await put('local_clients', {
      'id': 9,
      'name': 'Acme',
      'gstNumber': '27AAACA1234A1Z5',
      'address': 'Plot 4, Bhosari, Pune',
      'contacts': [
        {'id': 31, 'name': 'Ravi', 'isPrimary': true, 'phone': '98'},
        {'id': 32, 'name': 'Meena', 'isPrimary': false, 'phone': '97'},
      ],
      'contactName': 'Ravi',
      'phone': '98',
      'isArchived': false,
    });
    await put('local_clients', {'id': 10, 'name': 'Bharat Forge', 'isArchived': false});
    await put('local_vendors', {
      'id': 5,
      'name': 'Steel Mart',
      'gstNumber': '27AABCS9999B1Z2',
      'address': 'Gate 2, Chakan',
      'isArchived': false,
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
      overlay: PendingOverlay(store: () async => store, replicaCursor: () async => 40),
    );
    final remote = _NoNetwork();
    final clock = DateTime.utc(2026, 12, 9, 11);
    clients = LocalFirstClientRepository(
      remote: remote,
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      reader: reader,
      clock: () => clock,
    );
    vendors = LocalFirstVendorRepository(
      remote: remote,
      replica: () async => replica,
      isHydrated: () => true,
      fromJson: ApiVendorRepository(client: server.api, baseUrl: 'http://srv').vendorFromJson,
      outbox: () => engine,
      reader: reader,
      clock: () => clock,
    );
  });

  tearDown(() async {
    await engine.drain();
    engine.dispose();
    await outboxDb.close();
    await replica.close();
  });

  Map<String, dynamic> sent(String call) {
    final r = server.received.firstWhere((r) => '${r.method} ${r.url.path}' == call);
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  test('a company edited with the line down shows at once and goes out '
      'as the same PATCH when it is back', () async {
    final saved = await clients.updateClient(const UpdateClientInput(
      id: 9,
      name: 'Acme Engineering',
      gstNumber: '27AAACA1234A1Z5',
      address: 'Plot 4, Bhosari, Pune',
      contactName: 'Ravi',
      phone: '99',
    ));
    expect(saved.name, 'Acme Engineering');
    expect((await clients.getClient(9))!.phone, '99');
    expect((await clients.getClients()).map((c) => c.name), contains('Acme Engineering'));
    expect(server.calls, isEmpty);

    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, ['PATCH /api/clients/9']);
    expect(sent('PATCH /api/clients/9')['name'], 'Acme Engineering');
  });

  test('the same name, or the same GST at the same address, is refused here '
      'at once; the same GST elsewhere is another branch', () async {
    expect(
      () => clients.updateClient(const UpdateClientInput(id: 10, name: ' acme ')),
      throwsA(isA<ClientApiException>()),
    );
    expect(
      () => clients.createClient(const CreateClientInput(
        name: 'Acme Two',
        gstNumber: '27aaaca1234a1z5',
        address: 'plot 4 bhosari pune',
      )),
      throwsA(isA<ClientApiException>().having((e) => e.message, 'message', contains('GST'))),
    );
    final branch = await clients.createClient(const CreateClientInput(
      name: 'Acme Chakan',
      gstNumber: '27AAACA1234A1Z5',
      address: 'Gate 7, Chakan',
    ));
    expect(branch.id, isNegative);
    expect(
      () => vendors.createVendor(const CreateVendorInput(name: 'steel  mart')),
      throwsA(isA<VendorApiException>()),
    );
  });

  test('archive, restore and remove queue; a removal the server refuses '
      'keeps the company listed, red', () async {
    final archived = await clients.archiveClient(9);
    expect(archived.isArchived, isTrue);
    expect((await clients.getClient(9))!.isArchived, isTrue);
    expect((await clients.restoreClient(9)).isArchived, isFalse);

    await clients.deleteClient(10);
    expect((await clients.getClients()).map((c) => c.id), isNot(contains(10)),
        reason: 'gone from the list at once');

    server
      ..reachable = true
      ..refuseRemoval = true;
    await engine.flushNow();
    expect(server.calls, [
      'PATCH /api/clients/9/archive',
      'PATCH /api/clients/9/unarchive',
      'DELETE /api/clients/10',
    ]);
    expect((await clients.getClients()).map((c) => c.id), contains(10),
        reason: 'the server kept it: shown again');
    final why = await reader.pending('local_clients', 10);
    expect(why!.state, PendingState.refused);
    expect(why.error, contains('3 parts'));
  });

  test('archiving the first call hands it to the next person, as the server '
      'does', () async {
    final ravi = await clients.archiveContact(9, 31);
    expect(ravi.isArchived, isTrue);
    final acme = (await clients.getClient(9))!;
    expect(acme.contactName, 'Meena');
    expect(acme.phone, '97');
    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, ['PATCH /api/clients/9/contacts/31/archive']);
    expect(sent('PATCH /api/clients/9/contacts/31/archive'), {'isArchived': true});
  });

  test('a vendor made, edited and removed offline goes out in order, the '
      'edit naming the server\'s number', () async {
    final made = await vendors.createVendor(const CreateVendorInput(
      name: 'Coil House',
      suppliesRawMaterial: true,
    ));
    expect(made.id, isNegative);
    expect((await vendors.getVendors()).map((v) => v.name), contains('Coil House'));
    await vendors.updateVendor(UpdateVendorInput(id: made.id, name: 'Coil House Pvt Ltd'));
    expect((await vendors.getVendor(made.id))!.name, 'Coil House Pvt Ltd');
    await vendors.deleteVendor(5);
    expect((await vendors.getVendors()).map((v) => v.id), isNot(contains(5)));

    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, [
      'POST /api/vendors',
      'PATCH /api/vendors/901',
      'DELETE /api/vendors/5',
    ]);
    expect(await engine.store.unsettled(), isEmpty);
  });

  test('a logo picked offline shows from this computer; the company save '
      'goes out with the link the upload got', () async {
    final logo = Uint8List.fromList(List<int>.generate(64, (i) => i));
    final local = await GenericUploadStep.queue(
      engine,
      bytes: logo,
      fileName: 'acme.png',
      contentType: 'image/png',
      label: 'Logo',
    );
    expect(OutboxSyncEngine.isLocalFile(local), isTrue);
    expect(FileCache.instance.peek(local), logo, reason: 'drawn at once');
    await clients.updateClient(UpdateClientInput(id: 9, name: 'Acme', logoUrl: local));
    expect((await clients.getClient(9))!.logoUrl, local);

    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, [
      'POST /api/upload/generic',
      'PUT /k/logo',
      'PATCH /api/clients/9',
    ]);
    expect(server.stored['/k/logo'], logo);
    expect(sent('PATCH /api/clients/9')['logoUrl'], 'https://files.test/k/logo');
    expect(FileCache.instance.peek('https://files.test/k/logo'), logo,
        reason: 'never downloaded back');
  });

  test('a logo the server refuses: the company save waits for a person, '
      'saying why', () async {
    final local = await GenericUploadStep.queue(
      engine,
      bytes: Uint8List(8),
      fileName: 'huge.png',
      contentType: 'image/png',
    );
    await clients.updateClient(UpdateClientInput(id: 9, name: 'Acme', logoUrl: local));
    server
      ..reachable = true
      ..refuseUpload = true;
    await engine.flushNow();
    expect(server.calls, ['POST /api/upload/generic']);
    final refused = await engine.store.unsettled();
    expect(refused.map((e) => e.status), everyElement(OutboxStatus.conflict));
    expect(refused.last.lastError, contains('file was refused'));
  });
}
