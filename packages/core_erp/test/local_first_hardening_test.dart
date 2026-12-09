import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/core/database/local_database_helper.dart';
import 'package:core_erp/core/database/pii_vault.dart';
import 'package:core_erp/core/media/file_cache.dart';
import 'package:core_erp/core/services/company_documents.dart';
import 'package:core_erp/core/services/entity_photos.dart';
import 'package:core_erp/core/sync/delta_sync_engine.dart';
import 'package:core_erp/core/sync/generic_upload_step.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:core_erp/features/departments/data/repositories/local_first_departments_repository.dart';
import 'package:core_erp/features/departments/domain/employee_definition.dart';
import 'package:core_erp/features/items/data/repositories/item_repository.dart';
import 'package:core_erp/features/items/data/repositories/local_first_item_repository.dart';
import 'package:core_erp/features/items/domain/item_definition.dart';
import 'package:core_erp/features/items/domain/item_inputs.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:core_erp/features/orders/data/repositories/local_first_order_repository.dart';
import 'package:core_erp/features/orders/data/repositories/order_repository.dart';
import 'package:core_erp/features/orders/domain/order_entry.dart';
import 'package:core_erp/features/orders/domain/order_inputs.dart';
import 'package:core_erp/features/production_pipelines/domain/pen_paper_baseline.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _OfflineItemRemote implements ItemRepository {
  Map<int, PenPaperBaseline> remoteDiePlans = <int, PenPaperBaseline>{};

  @override
  Future<void> init() async {}

  @override
  Future<Map<int, PenPaperBaseline>> getDieRawPlans(int itemId) async =>
      remoteDiePlans;

  @override
  Future<List<ItemDefinition>> getItems() async => const <ItemDefinition>[];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} should not be reached');
}

class _OfflineOrderRemote implements OrderRepository {
  @override
  Future<void> init() async {}

  @override
  Future<List<OrderEntry>> getOrders({
    String search = '',
    int? clientId,
    List<String> statuses = const <String>[],
    List<int> ids = const <int>[],
    int? limit,
    int offset = 0,
  }) async => throw const SocketException('offline');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} should not be reached');
}

class _StubAssetHttp extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(
      Stream<List<int>>.value(
        utf8.encode(
          jsonEncode(<String, dynamic>{
            'success': true,
            'documents': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 71,
                'title': 'Original GST',
                'fileName': 'gst.pdf',
                'contentType': 'application/pdf',
                'sizeBytes': 123,
                'uploadedAt': '2026-12-01T00:00:00.000Z',
              },
              <String, dynamic>{
                'id': 72,
                'title': 'To Delete',
                'fileName': 'old.pdf',
                'contentType': 'application/pdf',
                'sizeBytes': 45,
                'uploadedAt': '2026-12-01T00:00:00.000Z',
              },
            ],
          }),
        ),
      ),
      200,
    );
  }
}

void main() {
  setUp(() {
    sqfliteFfiInit();
    PiiVault.instance.useTestKey(
      Uint8List.fromList(List<int>.generate(32, (i) => i + 7)),
    );
  });

  tearDown(() {
    PiiVault.instance.useTestKey(null);
    PendingOverlay.instance.useStore(() async => null);
  });

  test('refused new item or order create is amended in place when edited (no stuck child PATCH)', () async {
    final replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in LocalDatabaseHelper.schemaStatements) {
      await replica.execute(s);
    }
    final outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in OutboxStore.schemaStatements) {
      await outboxDb.execute(s);
    }

    var rejectFirstCreate = true;
    final sentBodies = <Map<String, dynamic>>[];
    final sentKeys = <String?>[];
    final client = MockClient((req) async {
      if (req.method == 'POST' && req.url.path == '/api/items') {
        sentBodies.add(jsonDecode(req.body) as Map<String, dynamic>);
        sentKeys.add(req.headers['X-Idempotency-Key']);
        if (rejectFirstCreate) {
          rejectFirstCreate = false;
          return http.Response(
            jsonEncode(<String, dynamic>{
              'success': false,
              'error': 'Duplicate name in group.',
            }),
            409,
          );
        }
        return http.Response(
          jsonEncode(<String, dynamic>{
            'success': true,
            'item': <String, dynamic>{'id': 901, 'name': sentBodies.last['name']},
          }),
          201,
          headers: const <String, String>{'X-Paper-Change-Id': '10'},
        );
      }
      throw UnimplementedError('Unexpected ${req.method} ${req.url.path}');
    });

    final engine = OutboxSyncEngine(
      store: OutboxStore(outboxDb),
      client: client,
      uploadClient: client,
      baseUrl: 'http://srv',
      mediaYieldDelay: Duration.zero,
    );
    final overlay = PendingOverlay(store: () async => engine.store);
    final repo = LocalFirstItemRepository(
      remote: _OfflineItemRemote(),
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      reader: ReplicaReader(
        replica: () async => replica,
        isHydrated: () => true,
        overlay: overlay,
      ),
    );

    final created = await repo.createItem(
      const CreateItemInput(
        name: 'Duplicate Name',
        displayName: 'Duplicate Name',
        groupId: 1,
        unitId: 1,
      ),
    );
    await engine.flushNow();

    final afterFail = await engine.store.unsettled();
    expect(afterFail.length, 1);
    expect(afterFail.single.status, OutboxStatus.conflict);
    expect(created.id, isNegative);

    // Editing the refused temp part amends the POST create in place.
    final fixed = await repo.updateItem(
      UpdateItemInput(
        id: created.id,
        name: 'Unique Fixed Name',
        displayName: 'Unique Fixed Name',
        groupId: 1,
        unitId: 1,
      ),
    );
    expect(fixed.id, created.id);
    expect(fixed.name, 'Unique Fixed Name');
    await engine.flushNow();

    expect(await engine.store.unsettled(), isEmpty);
    expect(sentBodies.length, 2);
    expect(sentBodies.last['name'], 'Unique Fixed Name');
    expect(sentBodies.last.containsKey('partIdentitySpecified'), isFalse);
    expect(sentKeys[0], isNot(equals(sentKeys[1])));

    engine.dispose();
    await replica.close();
    await outboxDb.close();
  });

  test('stale full-record retry is blocked when a newer save exists; the old refusal waits for a person', () async {
    final replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in LocalDatabaseHelper.schemaStatements) {
      await replica.execute(s);
    }
    final outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in OutboxStore.schemaStatements) {
      await outboxDb.execute(s);
    }

    var failFirstOrder = true;
    final client = MockClient((req) async {
      if (req.method == 'PUT' && req.url.path == '/api/orders/40') {
        if (failFirstOrder) {
          failFirstOrder = false;
          return http.Response(
            jsonEncode(<String, dynamic>{'success': false, 'error': 'Invalid qty'}),
            422,
          );
        }
        final decoded = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode(<String, dynamic>{
            'success': true,
            'order': <String, dynamic>{'id': 40, 'quantity': decoded['quantity']},
          }),
          200,
          headers: const <String, String>{'X-Paper-Change-Id': '15'},
        );
      }
      throw UnimplementedError('Unexpected ${req.method} ${req.url.path}');
    });

    final engine = OutboxSyncEngine(
      store: OutboxStore(outboxDb),
      client: client,
      uploadClient: client,
      baseUrl: 'http://srv',
      mediaYieldDelay: Duration.zero,
    );
    final orders = LocalFirstOrderRepository(
      remote: _OfflineOrderRemote(),
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      overlay: PendingOverlay(store: () async => engine.store),
    );
    await replica.insert('local_order_items', <String, Object?>{
      'id': 40,
      'order_no': 'ORD-40',
      'client_id': 1,
      'status': 'notStarted',
      'created_at': '2026-12-01T00:00:00.000Z',
      'raw_payload_json': jsonEncode(<String, dynamic>{
        'id': 40,
        'orderNo': 'ORD-40',
        'clientId': 1,
        'clientName': 'Acme',
        'poNumber': '',
        'clientCode': '',
        'itemId': 5,
        'itemName': 'Box',
        'variationLeafNodeId': 0,
        'variationPathLabel': '',
        'variationPathNodeIds': <int>[],
        'quantity': 10,
        'status': 'notStarted',
        'createdAt': '2026-12-01T00:00:00.000Z',
      }),
    });

    CreateOrderInput orderInput(int qty) => CreateOrderInput(
      orderNo: 'ORD-40',
      clientId: 1,
      clientName: 'Acme',
      poNumber: '',
      clientCode: '',
      itemId: 5,
      itemName: 'Box',
      variationLeafNodeId: 0,
      variationPathLabel: '',
      variationPathNodeIds: const <int>[],
      quantity: qty,
      status: OrderStatus.notStarted,
    );

    // 1. Direct stale retry guard against newer entry:
    final e1 = await engine.record(
      operationType: 'orders.update',
      method: 'PUT',
      endpoint: '/api/orders/40',
      body: <String, dynamic>{'quantity': 99},
      preview: (_) => OutboxPreview.upsert(
        table: 'local_order_items',
        key: 40,
        row: const <String, dynamic>{'id': 40, 'quantity': 99},
        label: 'Old edit',
      ),
    );
    await engine.flushNow();
    expect((await engine.store.entry(e1.id))!.status, OutboxStatus.conflict);

    // Force-insert a newer entry without retiring conflict (simulating race),
    // then verify retry() throws StaleOutboxRetryException.
    await engine.store.add(
      id: 'newer-save-uuid',
      operationType: 'orders.update',
      method: 'PUT',
      endpoint: '/api/orders/40',
      payloadJson: jsonEncode(<String, dynamic>{'quantity': 20}),
      previewTable: 'local_order_items',
      previewKey: '40',
      now: DateTime.utc(2026, 12, 9, 10),
    );
    await expectLater(
      engine.retry(e1.id),
      throwsA(isA<StaleOutboxRetryException>()),
    );

    // 2. A fresh full-record save goes out; the old refusal is never taken
    // away automatically — it waits in Not saved for Discard (owner,
    // 2026-12-09).
    await orders.updateOrder(40, orderInput(25));
    await engine.flushNow();
    expect((await engine.store.entry(e1.id))!.status, OutboxStatus.conflict);
    await expectLater(
      engine.retry(e1.id),
      throwsA(isA<StaleOutboxRetryException>()),
    );

    engine.dispose();
    await replica.close();
    await outboxDb.close();
  });

  test('slow file upload in media lane does not block independent control writes behind it', () async {
    final outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in OutboxStore.schemaStatements) {
      await outboxDb.execute(s);
    }

    final uploadStarted = Completer<void>();
    final allowUploadFinish = Completer<void>();
    final orderSent = Completer<void>();
    final seen = <String>[];

    final client = MockClient((req) async {
      seen.add('${req.method} ${req.url.path}');
      if (req.method == 'POST' && req.url.path == '/api/upload/generic') {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'success': true,
            'intent': <String, dynamic>{
              'upload': <String, dynamic>{
                'uploadUrl': 'https://storage.test/k/big-cad',
                'headers': <String, dynamic>{},
                'objectKey': 'k/big-cad',
                'viewUrl': 'https://files.test/k/big-cad',
              },
            },
          }),
          201,
        );
      }
      if (req.method == 'PUT' && req.url.path == '/k/big-cad') {
        if (!uploadStarted.isCompleted) uploadStarted.complete();
        await allowUploadFinish.future;
        return http.Response('', 200);
      }
      if (req.method == 'POST' && req.url.path == '/api/orders') {
        if (!orderSent.isCompleted) orderSent.complete();
        return http.Response(
          jsonEncode(<String, dynamic>{
            'success': true,
            'order': <String, dynamic>{'id': 500},
          }),
          201,
        );
      }
      if (req.method == 'POST' && req.url.path == '/api/items') {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'success': true,
            'item': <String, dynamic>{'id': 600},
          }),
          201,
        );
      }
      throw UnimplementedError('Unexpected ${req.method} ${req.url.path}');
    });

    final engine = OutboxSyncEngine(
      store: OutboxStore(outboxDb),
      client: client,
      uploadClient: client,
      baseUrl: 'http://srv',
      mediaYieldDelay: const Duration(milliseconds: 20),
      runners: const <String, OutboxRunner>{
        GenericUploadStep.operationType: GenericUploadStep.run,
      },
    );

    final bigKey = await GenericUploadStep.queue(
      engine,
      bytes: Uint8List.fromList(List<int>.filled(64, 9)),
      fileName: 'huge.step',
      contentType: 'application/octet-stream',
      asObjectKey: true,
    );
    await uploadStarted.future;

    // Queue one write that depends on the slow file, and an unrelated order behind it.
    await engine.record(
      operationType: 'items.create',
      method: 'POST',
      endpoint: '/api/items',
      body: <String, dynamic>{'name': 'CAD Part', 'cadFileKey': bigKey},
      // Every real save says what it shows on; one that does not holds
      // everything behind it while it waits (L32).
      preview: (tempId) => OutboxPreview.upsert(
        table: 'local_items', key: tempId, row: <String, dynamic>{'name': 'CAD Part'}, label: 'Part'),
    );
    await engine.record(
      operationType: 'orders.save',
      method: 'POST',
      endpoint: '/api/orders',
      body: const <String, dynamic>{'orderNo': 'FAST-ORD'},
      preview: (tempId) => OutboxPreview.upsert(
        table: 'local_orders', key: tempId, row: const <String, dynamic>{'orderNo': 'FAST-ORD'}, label: 'Order'),
    );

    // Unrelated order completes while big upload is STILL blocked.
    await orderSent.future.timeout(const Duration(seconds: 2));
    expect(allowUploadFinish.isCompleted, isFalse);
    expect(seen, contains('POST /api/orders'));
    expect(seen, isNot(contains('POST /api/items')));

    // Finishing the upload wakes and drains the dependent item save cleanly.
    allowUploadFinish.complete();
    await engine.flushNow();
    expect(seen, contains('POST /api/items'));
    expect(await engine.store.unsettled(), isEmpty);

    engine.dispose();
    await outboxDb.close();
  });

  test('queued photo removals and document renames survive app restart', () async {
    final outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in OutboxStore.schemaStatements) {
      await outboxDb.execute(s);
    }

    final client = MockClient((_) async => throw const SocketException('offline'));
    final engine = OutboxSyncEngine(
      store: OutboxStore(outboxDb),
      client: client,
      uploadClient: client,
      baseUrl: 'http://srv',
    );
    final docRepo = CompanyDocumentRepository(
      client: _StubAssetHttp(),
      baseUrl: 'http://srv',
      outbox: () => engine,
    );
    final assetRepo = docRepo.assets;

    final firstPhotos = EntityPhotosProvider(
      repository: assetRepo,
      listen: false,
      queueChanges: const Stream<void>.empty(),
    );
    await assetRepo.queueRemove('item', '10', 55);
    await firstPhotos.reloadQueued();
    final firstDocs = CompanyDocumentsProvider(
      repository: docRepo,
      listen: false,
      queueChanges: const Stream<void>.empty(),
    );
    firstDocs.request('client', '20');
    await firstDocs.refresh('client', '20');
    await firstDocs.rename(
      'client',
      '20',
      firstDocs.documentsOf('client', '20')!.first,
      'Updated GST',
    );
    await firstDocs.remove(
      'client',
      '20',
      firstDocs.documentsOf('client', '20')!.last,
    );
    firstPhotos.dispose();
    firstDocs.dispose();

    // Simulate app restart with brand-new providers reading from client_outbox.
    final restartedPhotos = EntityPhotosProvider(
      repository: assetRepo,
      listen: false,
      queueChanges: const Stream<void>.empty(),
    );
    await restartedPhotos.reloadQueued();
    expect(restartedPhotos.removingFrom('item', '10'), contains(55));

    final restartedDocs = CompanyDocumentsProvider(
      repository: docRepo,
      listen: false,
      queueChanges: const Stream<void>.empty(),
    );
    await restartedDocs.refresh('client', '20');
    await restartedDocs.reloadQueued();
    final docs = restartedDocs.documentsOf('client', '20')!;
    expect(docs.map((d) => d.id), const <int>[71]);
    expect(docs.single.title, 'Updated GST');

    restartedPhotos.dispose();
    restartedDocs.dispose();
    engine.dispose();
    await outboxDb.close();
  });

  test('quiet background raw-plan check does not overwrite unsettled queued plan', () async {
    final replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in LocalDatabaseHelper.schemaStatements) {
      await replica.execute(s);
    }
    final outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in OutboxStore.schemaStatements) {
      await outboxDb.execute(s);
    }

    await replica.insert('local_items', <String, Object?>{
      'id': 10,
      'name': 'Bracket',
      'group_id': 1,
      'is_archived': 0,
      'raw_payload_json': jsonEncode(<String, dynamic>{
        'id': 10,
        'name': 'Bracket',
        'alias': '',
        'displayName': 'Bracket',
        'groupId': 1,
        'unitId': 1,
        'dieRawPlans': <Map<String, dynamic>>[
          <String, dynamic>{
            'dieId': 2,
            'baseline': const PenPaperBaseline(sheetWidthInches: 100).toJson(),
          },
        ],
        'routes': const <Object>[],
      }),
    });

    final offlineClient = MockClient((_) async => throw const SocketException('offline'));
    final engine = OutboxSyncEngine(
      store: OutboxStore(outboxDb),
      client: offlineClient,
      uploadClient: offlineClient,
      baseUrl: 'http://srv',
    );
    PendingOverlay.instance.useStore(() async => engine.store);
    final remote = _OfflineItemRemote()
      ..remoteDiePlans = <int, PenPaperBaseline>{
        2: const PenPaperBaseline(sheetWidthInches: 100),
      };
    final repo = LocalFirstItemRepository(
      remote: remote,
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      reader: ReplicaReader(
        replica: () async => replica,
        isHydrated: () => true,
        overlay: PendingOverlay.instance,
      ),
    );
    final provider = ItemsProvider(repository: repo);
    final updates = <Map<int, PenPaperBaseline>>[];
    final sub = provider.diePlansChanged.listen((event) => updates.add(event.$2));

    await repo.saveDieRawPlan(10, 2, const PenPaperBaseline(sheetWidthInches: 250));
    final shown = await provider.dieRawPlansFor(10);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(shown?[2]?.sheetWidthInches, 250);
    expect(updates, isEmpty, reason: 'stale server baseline must not overwrite queued save');

    await sub.cancel();
    provider.dispose();
    engine.dispose();
    await replica.close();
    await outboxDb.close();
  });

  test('employee Aadhar, PAN, and bank numbers are encrypted in replica and outbox SQLite, unsealed on read and send', () async {
    final replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in LocalDatabaseHelper.schemaStatements) {
      await replica.execute(s);
    }
    final outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in OutboxStore.schemaStatements) {
      await outboxDb.execute(s);
    }

    var reachable = false;
    final sentPayloads = <String>[];
    final client = MockClient((req) async {
      if (!reachable) throw const SocketException('offline');
      sentPayloads.add(req.body);
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      return http.Response(
        jsonEncode(<String, dynamic>{
          'success': true,
          'employee': <String, dynamic>{'id': 88, ...body},
        }),
        201,
        headers: const <String, String>{'X-Paper-Change-Id': '30'},
      );
    });

    final sync = DeltaSyncEngine(
      database: replica,
      fetchRecord: (_, _) async => null,
      fetchList: (_) async => const <Map<String, dynamic>>[],
    );
    await sync.applyListRows(<String, List<Map<String, dynamic>>>{
      'employees': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 12,
          'name': 'Asha',
          'role': 'Operator',
          'phone': '9000000001',
          'aadharNumber': '999988887777',
          'aadharPhotoUrl': '',
          'panNumber': 'ABCDE9999K',
          'panPhotoUrl': '',
          'address': 'Pune',
          'employeePhotoUrl': '',
          'employmentType': 'in-house',
          'status': 'active',
          'barcodeId': 'E12',
          'bankAccountNumber': '445566778899',
          'bankIfsc': 'HDFC0000123',
          'uanNumber': '100200300400',
          'esicNumber': 'ESIC555',
          'createdAt': '2026-12-01T00:00:00.000Z',
          'updatedAt': '2026-12-01T00:00:00.000Z',
        },
      ],
    });

    final engine = OutboxSyncEngine(
      store: OutboxStore(outboxDb),
      client: client,
      uploadClient: client,
      baseUrl: 'http://srv',
      mediaYieldDelay: Duration.zero,
    );
    final overlay = PendingOverlay(store: () async => engine.store);
    final deptRepo = LocalFirstDepartmentsRepository(
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      reader: ReplicaReader(
        replica: () async => replica,
        isHydrated: () => true,
        overlay: overlay,
      ),
    );

    final created = await deptRepo.createEmployee(
      null,
      'Vikram',
      'Supervisor',
      '9111111111',
      '111122223333',
      '',
      'ZXCVB1234Q',
      '',
      'Nashik',
      '',
      'in-house',
      'E99',
      extras: const EmployeeExtras(
        bankAccountNumber: '776655443322',
        bankIfsc: 'ICIC0000777',
        uanNumber: '998877665544',
      ),
    );
    expect(created.aadharNumber, '111122223333');
    expect(created.extras.bankAccountNumber, '776655443322');

    // Disk rows contain ciphertext only, never plaintext PII.
    final replicaRaw = (await replica.query('local_employees')).single['raw_payload_json'] as String;
    final outboxRow = (await outboxDb.query('client_outbox')).single;
    final outboxRaw = '${outboxRow['payload_json']} ${outboxRow['preview_json']}';
    for (final secret in const <String>[
      '999988887777',
      'ABCDE9999K',
      '445566778899',
      'HDFC0000123',
      '111122223333',
      'ZXCVB1234Q',
      '776655443322',
      'ICIC0000777',
    ]) {
      expect(replicaRaw, isNot(contains(secret)));
      expect(outboxRaw, isNot(contains(secret)));
    }
    expect(replicaRaw, contains('enc:v1:'));

    // Domain reads unseal transparently.
    final listed = await deptRepo.getEmployees();
    expect(listed.firstWhere((e) => e.id == 12).aadharNumber, '999988887777');
    expect(listed.firstWhere((e) => e.id == 12).extras.bankAccountNumber, '445566778899');
    expect(listed.firstWhere((e) => e.name == 'Vikram').aadharNumber, '111122223333');

    // HTTP dispatch unseals before sending, while sealed response stays protected on disk.
    reachable = true;
    await engine.flushNow();
    expect(sentPayloads.single, contains('111122223333'));
    expect(sentPayloads.single, contains('776655443322'));
    final syncedRow = (await outboxDb.query('client_outbox')).single['server_response_json'] as String;
    expect(syncedRow, isNot(contains('111122223333')));

    engine.dispose();
    await replica.close();
    await outboxDb.close();
  });

  test('offline archive/delete/regroup on unsent item + FileCache local URL keys and subdir trim', () async {
    final replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in LocalDatabaseHelper.schemaStatements) {
      await replica.execute(s);
    }
    final outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in OutboxStore.schemaStatements) {
      await outboxDb.execute(s);
    }

    var reachable = false;
    final calls = <String>[];
    final client = MockClient((req) async {
      if (!reachable) throw const SocketException('offline');
      calls.add('${req.method} ${req.url.path}');
      if (req.method == 'POST' && req.url.path == '/api/groups') {
        return http.Response(
          jsonEncode(<String, dynamic>{'success': true, 'group': <String, dynamic>{'id': 33}}),
          201,
        );
      }
      if (req.method == 'POST' && req.url.path == '/api/items') {
        return http.Response(
          jsonEncode(<String, dynamic>{'success': true, 'item': <String, dynamic>{'id': 401, 'name': 'A'}}),
          201,
        );
      }
      if (req.method == 'PATCH' && req.url.path == '/api/items/401/group') {
        expect(jsonDecode(req.body)['groupId'], 33);
        return http.Response(
          jsonEncode(<String, dynamic>{'success': true, 'item': <String, dynamic>{'id': 401, 'groupId': 33}}),
          200,
        );
      }
      if (req.method == 'PATCH' && req.url.path == '/api/items/401/archive') {
        return http.Response(jsonEncode(<String, dynamic>{'success': true}), 200);
      }
      throw UnimplementedError('Unexpected ${req.method} ${req.url.path}');
    });

    final engine = OutboxSyncEngine(
      store: OutboxStore(outboxDb),
      client: client,
      uploadClient: client,
      baseUrl: 'http://srv',
      mediaYieldDelay: Duration.zero,
    );
    final overlay = PendingOverlay(store: () async => engine.store);
    final repo = LocalFirstItemRepository(
      remote: _OfflineItemRemote(),
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      reader: ReplicaReader(
        replica: () async => replica,
        isHydrated: () => true,
        overlay: overlay,
      ),
    );

    final grp = await engine.record(
      operationType: 'groups.create',
      method: 'POST',
      endpoint: '/api/groups',
      body: const <String, dynamic>{'name': 'New Group'},
    );
    final p1 = await repo.createItem(
      const CreateItemInput(name: 'A', displayName: 'A', groupId: 1, unitId: 1),
    );
    final p2 = await repo.createItem(
      const CreateItemInput(name: 'B', displayName: 'B', groupId: 1, unitId: 1),
    );

    await repo.reassignItemGroup(p1.id, grp.tempId);
    await repo.archiveItem(p1.id);
    // Deleting a brand-new unsent create discards it locally without hitting server.
    await repo.deleteItem(p2.id);

    final itemsNow = await repo.getItems();
    expect(itemsNow.where((i) => i.id == p2.id), isEmpty);
    expect(itemsNow.singleWhere((i) => i.id == p1.id).isArchived, isTrue);
    expect(itemsNow.singleWhere((i) => i.id == p1.id).groupId, grp.tempId);

    reachable = true;
    await engine.flushNow();
    expect(calls, const <String>[
      'POST /api/groups',
      'POST /api/items',
      'PATCH /api/items/401/group',
      'PATCH /api/items/401/archive',
    ]);

    // FileCache normalizes local server asset URLs across host/expiry changes
    // and trims open/ scratch subdirectories when over budget.
    expect(
      FileCache.keyOfUrl('http://10.0.0.5:3000/api/assets/local/a%2Fb.png?exp=100&sig=abc'),
      FileCache.keyOfUrl('https://tunnel.example.com/api/assets/local/a%2Fb.png?exp=999&sig=xyz'),
    );
    expect(
      FileCache.keyOfUrl('http://10.0.0.5:3000/api/assets/view/a%2Fb.png?sig=111'),
      '/api/assets/view/a%2Fb.png',
    );

    final tmp = await Directory.systemTemp.createTemp('file-cache-trim-test-');
    try {
      final cache = FileCache(maxDiskBytes: 50);
      final wsDir = Directory(p.join(tmp.path, 'file_cache', 'ws1'));
      await wsDir.create(recursive: true);
      cache.useDirectory(wsDir);
      await cache.put('k1', Uint8List(40));
      final opened = await cache.asFile('k1', 'spec.pdf');
      expect(opened != null && await opened.exists(), isTrue);
      // Opening another file exceeding the 50B workspace budget trims old scratch files cleanly.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await cache.put('k2', Uint8List(35));
      await cache.trimNow();
      var totalAfterTrim = 0;
      await for (final f in wsDir.list(recursive: true)) {
        if (f is File) totalAfterTrim += await f.length();
      }
      expect(totalAfterTrim, lessThanOrEqualTo(50));
      expect(await opened!.exists(), isFalse);
    } finally {
      await tmp.delete(recursive: true);
    }

    // Fresh signed URL for the same cacheKey must NOT reuse a failing expired in-flight URL.
    final firstHung = Completer<void>();
    final cacheClient = MockClient((req) async {
      if (req.url.queryParameters['v'] == 'expired') {
        await firstHung.future;
        return http.Response('expired', 403);
      }
      return http.Response.bytes(<int>[7, 8, 9], 200);
    });
    final freshCache = FileCache(client: cacheClient);
    final staleFuture = freshCache.fetch('asset:42', 'https://cdn.test/img?v=expired');
    final freshBytes = await freshCache.fetch('asset:42', 'https://cdn.test/img?v=fresh');
    expect(freshBytes, Uint8List.fromList(<int>[7, 8, 9]));
    firstHung.complete();
    expect(await staleFuture, isNull);

    // Item unitId and unitConversions[].unitId resolve offline unit {ref:}.
    final unitEntry = await engine.record(
      operationType: 'units.create',
      method: 'POST',
      endpoint: '/api/units',
      body: const <String, dynamic>{'name': 'Box'},
    );
    final unitItemEntry = await repo.createItem(
      CreateItemInput(
        name: 'With Offline Unit',
        displayName: 'With Offline Unit',
        groupId: 1,
        unitId: unitEntry.tempId,
        unitConversions: <ItemUnitConversionInput>[
          ItemUnitConversionInput(unitId: unitEntry.tempId, factorToPrimary: 10),
        ],
      ),
    );
    final rawItemRow = (await engine.store.byTempId(unitItemEntry.id))!;
    final itemPayload = jsonDecode(rawItemRow.payloadJson) as Map<String, dynamic>;
    expect(itemPayload['unitId'], '{ref:${unitEntry.id}}');
    expect(
      ((itemPayload['unitConversions'] as List).single as Map)['unitId'],
      '{ref:${unitEntry.id}}',
    );

    engine.dispose();
    await replica.close();
    await outboxDb.close();
  });
}
