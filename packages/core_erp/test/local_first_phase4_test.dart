import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/core/database/local_database_helper.dart';
import 'package:core_erp/core/sync/generic_upload_step.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/core/sync/po_upload_step.dart';
import 'package:core_erp/features/inventory/data/repositories/api_inventory_repository.dart';
import 'package:core_erp/features/inventory/data/repositories/inventory_repository.dart';
import 'package:core_erp/features/inventory/data/repositories/local_first_inventory_repository.dart';
import 'package:core_erp/features/inventory/domain/inventory_control_tower.dart';
import 'package:core_erp/features/inventory/domain/inventory_set_definition.dart';
import 'package:core_erp/features/inventory/domain/material_inputs.dart';
import 'package:core_erp/features/orders/data/repositories/local_first_order_repository.dart';
import 'package:core_erp/features/orders/data/repositories/order_repository.dart';
import 'package:core_erp/features/orders/domain/order_entry.dart';
import 'package:core_erp/features/orders/domain/order_inputs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _OfflineOrderRepo implements OrderRepository {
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
  }) async => throw const SocketException('Network is unreachable');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} should not be reached');
}

class _OfflineInventoryRepo implements InventoryRepository, InventoryOverviewReader {
  @override
  Future<InventoryOverview> getOverview({bool includeMaterials = true}) async =>
      throw const SocketException('Network is unreachable');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} should not be reached');
}

void main() {
  late Database replica;
  late Database outboxDb;
  late OutboxSyncEngine engine;
  late PendingOverlay overlay;
  late LocalFirstOrderRepository orders;
  late LocalFirstInventoryRepository inventory;
  late List<http.Request> received;
  var reachable = false;
  var refuseOrderDelete = false;
  var poAlreadyUploaded = false;
  var changelog = 200;

  http.Response jsonResponse(Map<String, dynamic> body, [int status = 200]) {
    changelog += 1;
    return http.Response(
      jsonEncode(body),
      status,
      headers: <String, String>{'X-Paper-Change-Id': '$changelog'},
    );
  }

  setUp(() async {
    sqfliteFfiInit();
    replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in LocalDatabaseHelper.schemaStatements) {
      await replica.execute(s);
    }
    outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in OutboxStore.schemaStatements) {
      await outboxDb.execute(s);
    }
    received = <http.Request>[];
    reachable = false;
    refuseOrderDelete = false;
    poAlreadyUploaded = false;

    await replica.insert('local_order_items', <String, Object?>{
      'id': 40,
      'order_no': 'ORD-40',
      'client_id': 10,
      'status': 'inProgress',
      'created_at': '2026-12-01T00:00:00.000Z',
      'raw_payload_json': jsonEncode(<String, dynamic>{
        'id': 40,
        'orderNo': 'ORD-40',
        'clientId': 10,
        'clientName': 'Acme',
        'poNumber': '',
        'clientCode': '',
        'itemId': 5,
        'itemName': 'Widget',
        'variationLeafNodeId': 0,
        'variationPathLabel': '',
        'variationPathNodeIds': <int>[],
        'quantity': 10,
        'status': 'inProgress',
        'createdAt': '2026-12-01T00:00:00.000Z',
      }),
    });
    await replica.insert('local_materials', <String, Object?>{
      'id': 70,
      'barcode': 'PAR-70',
      'name': 'Brass Strip',
      'kind': 'parent',
      'created_at': '2026-12-01T00:00:00.000Z',
      'raw_payload_json': jsonEncode(<String, dynamic>{
        'id': 70,
        'barcode': 'PAR-70',
        'kind': 'parent',
        'name': 'Brass Strip',
        'type': 'Raw Material',
        'grade': 'C260',
        'thickness': '1mm',
        'supplier': 'MetalCo',
        'location': 'Bay 1',
        'unit': 'kg',
        'notes': '',
        'isParent': true,
        'onHand': 50.0,
        'reserved': 5.0,
        'availableToPromise': 45.0,
        'createdAt': '2026-12-01T00:00:00.000Z',
      }),
    });
    await replica.insert('local_inventory_sets', <String, Object?>{
      'id': 80,
      'name': 'Starter Kit',
      'raw_payload_json': jsonEncode(<String, dynamic>{
        'id': 80,
        'name': 'Starter Kit',
        'totalItemCount': 2,
        'createdAt': '2026-12-01T00:00:00.000Z',
        'updatedAt': '2026-12-01T00:00:00.000Z',
        'lines': <dynamic>[],
        'version': 3,
      }),
    });

    var clock = DateTime.utc(2026, 12, 9, 9);
    final client = MockClient((request) async {
      if (!reachable) throw const SocketException('offline');
      received.add(request);
      final key = '${request.method} ${request.url.path}';
      return switch (key) {
        'POST /api/clients' => jsonResponse(<String, dynamic>{'success': true, 'client': <String, dynamic>{'id': 501, 'name': 'New Co'}}, 201),
        'POST /api/items' => jsonResponse(<String, dynamic>{'success': true, 'item': <String, dynamic>{'id': 601, 'name': 'Part X'}}, 201),
        'POST /api/orders' => jsonResponse(<String, dynamic>{
          'success': true,
          'order': <String, dynamic>{
            'id': 701, 'orderNo': 'ORD-OFFLINE', 'clientId': 501, 'itemId': 601, 'quantity': 25, 'status': 'notStarted',
          },
        }, 201),
        'PUT /api/orders/701' => jsonResponse(<String, dynamic>{
          'success': true,
          'order': <String, dynamic>{
            'id': 701, 'orderNo': 'ORD-OFFLINE', 'clientId': 501, 'itemId': 601, 'quantity': 30, 'status': 'notStarted',
          },
        }),
        'PATCH /api/orders/701/lifecycle' => jsonResponse(<String, dynamic>{
          'success': true,
          'order': <String, dynamic>{
            'id': 701, 'orderNo': 'ORD-OFFLINE', 'clientId': 501, 'itemId': 601, 'quantity': 30, 'status': 'inProgress',
          },
        }),
        'POST /api/orders/701/po-documents' => jsonResponse(<String, dynamic>{'success': true, 'documents': <dynamic>[]}),
        'DELETE /api/orders/40' => refuseOrderDelete
            ? jsonResponse(<String, dynamic>{'success': false, 'error': 'Order has WIP.'}, 409)
            : jsonResponse(<String, dynamic>{'success': true, 'recoveredMovements': <dynamic>[]}),
        'POST /api/upload/generic' => jsonResponse(<String, dynamic>{
          'success': true,
          'intent': <String, dynamic>{
            'upload': <String, dynamic>{
              'uploadUrl': 'https://storage.test/k/set-photo',
              'headers': <String, dynamic>{},
              'objectKey': 'k/set-photo',
              'viewUrl': 'https://files.test/k/set-photo',
            },
          },
        }, 201),
        'PUT /k/set-photo' => http.Response('', 200),
        'POST /api/order-po-uploads/intent' => jsonResponse(<String, dynamic>{
          'success': true,
          'intent': poAlreadyUploaded
              ? <String, dynamic>{
                  'alreadyUploaded': true,
                  'document': <String, dynamic>{
                    'id': 9102,
                    'fileName': 'po.pdf',
                    'objectKey': 'k/po-existing',
                  },
                }
              : <String, dynamic>{
                  'alreadyUploaded': false,
                  'upload': <String, dynamic>{
                    'uploadSessionId': 'po-sess-1',
                    'uploadUrl': 'https://storage.test/k/po-doc',
                    'headers': <String, dynamic>{},
                    'objectKey': 'k/po-doc',
                  },
                },
        }, 201),
        'PUT /k/po-doc' => http.Response('', 200),
        'POST /api/order-po-uploads/complete' => jsonResponse(<String, dynamic>{
          'success': true,
          'document': <String, dynamic>{
            'id': 9101,
            'fileName': 'po.pdf',
            'objectKey': 'k/po-doc',
          },
        }),
        'POST /api/inventory/sets' => jsonResponse(<String, dynamic>{
          'success': true,
          'set': <String, dynamic>{
            'id': 801, 'name': 'Offline Kit', 'totalItemCount': 4,
            'photoUrl': 'https://files.test/k/set-photo', 'lines': <dynamic>[], 'version': 0,
            'createdAt': '2026-12-09T09:00:00.000Z', 'updatedAt': '2026-12-09T09:00:00.000Z',
          },
        }, 201),
        'DELETE /api/inventory/sets/801' => jsonResponse(<String, dynamic>{'success': true}),
        'PATCH /api/materials/PAR-70' => jsonResponse(<String, dynamic>{
          'success': true,
          'material': <String, dynamic>{'id': 70, 'barcode': 'PAR-70', 'name': 'Brass Coil', 'type': 'Raw Material', 'kind': 'parent'},
        }),
        'PATCH /api/materials/PAR-70/link-item' => jsonResponse(<String, dynamic>{
          'success': true,
          'material': <String, dynamic>{'id': 70, 'barcode': 'PAR-70', 'name': 'Brass Coil', 'linkedItemId': 601},
        }),
        'POST /api/inventory/movements' => jsonResponse(<String, dynamic>{'success': true, 'material': <String, dynamic>{'id': 70, 'barcode': 'PAR-70', 'onHand': 60.0}}),
        _ => throw UnimplementedError('Unexpected request: $key'),
      };
    });

    engine = OutboxSyncEngine(
      store: OutboxStore(outboxDb),
      client: client,
      uploadClient: client,
      baseUrl: 'http://srv',
      runners: const <String, OutboxRunner>{
        GenericUploadStep.operationType: GenericUploadStep.run,
        PoUploadStep.operationType: PoUploadStep.run,
      },
      now: () => clock = clock.add(const Duration(seconds: 1)),
    );
    overlay = PendingOverlay(store: () async => engine.store);
    orders = LocalFirstOrderRepository(
      remote: _OfflineOrderRepo(),
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      overlay: overlay,
      clock: () => clock,
    );
    inventory = LocalFirstInventoryRepository(
      remote: _OfflineInventoryRepo(),
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      overlay: overlay,
      clock: () => clock,
    );
  });

  tearDown(() async {
    engine.dispose();
    await replica.close();
    await outboxDb.close();
  });

  test('orders queue create/edit/lifecycle/delete offline, resolve {ref:}, and handle refused delete', () async {
    final clientEntry = await engine.record(
      operationType: 'clients.create',
      method: 'POST',
      endpoint: '/api/clients',
      body: const <String, dynamic>{'name': 'New Co'},
    );
    final itemEntry = await engine.record(
      operationType: 'items.create',
      method: 'POST',
      endpoint: '/api/items',
      body: const <String, dynamic>{'name': 'Part X'},
    );

    final created = await orders.createOrder(
      CreateOrderInput(
        orderNo: 'ORD-OFFLINE',
        clientId: clientEntry.tempId,
        clientName: 'New Co',
        poNumber: 'PO-9',
        clientCode: 'NC',
        itemId: itemEntry.tempId,
        itemName: 'Part X',
        variationLeafNodeId: 0,
        variationPathLabel: '',
        variationPathNodeIds: const <int>[],
        quantity: 25,
        status: OrderStatus.notStarted,
      ),
    );
    expect(created.id, isNegative);
    expect((await orders.getOrders()).any((o) => o.id == created.id), isTrue);

    // Narrowed openOrders() offline fallback uses replica + overlay.
    final open = await orders.getOrders(statuses: const <String>['inProgress', 'notStarted']);
    expect(open.map((o) => o.orderNo), containsAll(<String>['ORD-OFFLINE', 'ORD-40']));

    await orders.updateOrder(
      created.id,
      CreateOrderInput(
        orderNo: 'ORD-OFFLINE',
        clientId: clientEntry.tempId,
        clientName: 'New Co',
        poNumber: 'PO-9',
        clientCode: 'NC',
        itemId: itemEntry.tempId,
        itemName: 'Part X',
        variationLeafNodeId: 0,
        variationPathLabel: '',
        variationPathNodeIds: const <int>[],
        quantity: 30,
        status: OrderStatus.notStarted,
      ),
    );
    await orders.updateOrderLifecycle(
      UpdateOrderLifecycleInput(id: created.id, status: OrderStatus.inProgress),
    );
    await orders.linkPoDocuments(created.id, const <int>[12]);

    refuseOrderDelete = true;
    await orders.deleteOrder(40);
    expect((await orders.getOrders()).any((o) => o.id == 40), isFalse);

    reachable = true;
    await engine.flushNow();
    expect(
      [for (final r in received) '${r.method} ${r.url.path}'],
      const <String>[
        'POST /api/clients',
        'POST /api/items',
        'POST /api/orders',
        'PUT /api/orders/701',
        'PATCH /api/orders/701/lifecycle',
        'POST /api/orders/701/po-documents',
        'DELETE /api/orders/40',
      ],
    );
    final createBody = jsonDecode(
      received.firstWhere((r) => '${r.method} ${r.url.path}' == 'POST /api/orders').body,
    ) as Map<String, dynamic>;
    expect(createBody['clientId'], 501);
    expect(createBody['itemId'], 601);
    // Refused delete leaves ORD-40 visible again.
    expect((await orders.getOrders()).any((o) => o.id == 40), isTrue);
  });

  test('inventory sets with photo and material updates/movements queue, enforce set version, and drain cleanly', () async {
    // Version mismatch on local set refuses immediately with set_changed.
    await expectLater(
      inventory.saveSet(
        const SaveInventorySetInput(
          id: 80,
          name: 'Starter Kit',
          expectedVersion: 1,
          lines: <SaveInventorySetLineInput>[],
        ),
      ),
      throwsA(
        isA<InventoryApiException>().having((e) => e.code, 'code', 'set_changed'),
      ),
    );

    final itemEntry = await engine.record(
      operationType: 'items.create',
      method: 'POST',
      endpoint: '/api/items',
      body: const <String, dynamic>{'name': 'Part X'},
    );
    final photoRef = await GenericUploadStep.queue(
      engine,
      bytes: Uint8List.fromList(<int>[1, 2, 3]),
      fileName: 'kit.png',
      contentType: 'image/png',
      label: 'Set photo',
    );
    final savedSet = await inventory.saveSet(
      SaveInventorySetInput(
        name: 'Offline Kit',
        photoUrl: photoRef,
        lines: <SaveInventorySetLineInput>[
          SaveInventorySetLineInput(
            itemId: itemEntry.tempId,
            variationLeafNodeId: 0,
            quantity: 4,
            position: 0,
          ),
        ],
      ),
    );
    expect(savedSet.id, isNegative);
    expect(savedSet.photoUrl, photoRef);
    expect((await inventory.getSets()).any((s) => s.id == savedSet.id), isTrue);

    await inventory.updateMaterial(
      const UpdateMaterialInput(
        barcode: 'PAR-70',
        name: 'Brass Coil',
        type: 'Raw Material',
        grade: 'C260',
        thickness: '1mm',
        supplier: 'MetalCo',
        location: 'Bay 1',
      ),
    );
    await inventory.linkMaterialToItem('PAR-70', itemEntry.tempId);
    final detail = await inventory.createInventoryMovement(
      const CreateInventoryMovementInput(
        materialBarcode: 'PAR-70',
        movementType: InventoryMovementType.receive,
        qty: 10,
      ),
    );
    expect(detail.material.onHand, 60.0);
    // P5: an adjustment ADDS its quantity, as the server does; it showed the
    // quantity as the new total (5), the screen then jumping to 65.
    final adjusted = await inventory.createInventoryMovement(
      const CreateInventoryMovementInput(
        materialBarcode: 'PAR-70',
        movementType: InventoryMovementType.adjust,
        qty: 5,
      ),
    );
    expect(adjusted.material.onHand, 65.0);
    final moved = await inventory.createInventoryMovement(
      const CreateInventoryMovementInput(
        materialBarcode: 'PAR-70',
        movementType: InventoryMovementType.transfer,
        qty: 3,
        fromLocationId: 'MAIN',
        toLocationId: 'BAY-2',
      ),
    );
    expect(moved.material.onHand, 65.0, reason: 'a transfer leaves the total');

    // Offline getOverview falls back to local materials + sets.
    final overview = await inventory.getOverview();
    expect(overview.materials!.first.name, 'Brass Coil');
    expect(overview.materials!.first.onHand, 65.0);
    expect(overview.sets.any((s) => s.name == 'Offline Kit'), isTrue);

    await inventory.deleteSet(savedSet.id);
    expect((await inventory.getSets()).any((s) => s.id == savedSet.id), isFalse);

    reachable = true;
    await engine.flushNow();
    expect(
      [for (final r in received) '${r.method} ${r.url.path}'],
      const <String>[
        'POST /api/items',
        'POST /api/upload/generic',
        'PUT /k/set-photo',
        'POST /api/inventory/sets',
        'PATCH /api/materials/PAR-70',
        'PATCH /api/materials/PAR-70/link-item',
        'POST /api/inventory/movements',
        'POST /api/inventory/movements',
        'POST /api/inventory/movements',
        'DELETE /api/inventory/sets/801',
      ],
    );
    final setBody = jsonDecode(
      received.firstWhere((r) => '${r.method} ${r.url.path}' == 'POST /api/inventory/sets').body,
    ) as Map<String, dynamic>;
    expect(setBody['photoUrl'], 'https://files.test/k/set-photo');
    expect((setBody['lines'] as List).single['itemId'], 601);
  });

  CreateOrderInput poOrderInput(List<int> poDocumentIds) => CreateOrderInput(
    orderNo: 'ORD-PO',
    clientId: 10,
    clientName: 'Acme Corp',
    poNumber: 'PO-1',
    clientCode: 'AC',
    itemId: 20,
    itemName: 'Box',
    variationLeafNodeId: 0,
    variationPathLabel: '',
    variationPathNodeIds: const <int>[],
    quantity: 5,
    status: OrderStatus.notStarted,
    poDocumentIds: poDocumentIds,
  );

  test('PO documents queue via PoUploadStep and resolve {ref:} in createOrder and linkPoDocuments', () async {
    final poDocId = await PoUploadStep.queue(
      engine,
      bytes: Uint8List.fromList(<int>[10, 20, 30]),
      fileName: 'po-offline.pdf',
      contentType: 'application/pdf',
    );
    expect(poDocId, isNegative);
    expect(
      () => PoUploadStep.refuseWaitingDocuments(<int>[poDocId]),
      throwsStateError,
    );

    final created = await orders.createOrder(poOrderInput(<int>[poDocId]));
    await orders.linkPoDocuments(created.id, <int>[poDocId]);

    reachable = true;
    await engine.flushNow();

    expect(
      [for (final r in received) '${r.method} ${r.url.path}'],
      const <String>[
        'POST /api/order-po-uploads/intent',
        'PUT /k/po-doc',
        'POST /api/order-po-uploads/complete',
        'POST /api/orders',
        'POST /api/orders/701/po-documents',
      ],
    );
    final createBody = jsonDecode(
      received.firstWhere((r) => '${r.method} ${r.url.path}' == 'POST /api/orders').body,
    ) as Map<String, dynamic>;
    final linkBody = jsonDecode(
      received
          .firstWhere((r) => '${r.method} ${r.url.path}' == 'POST /api/orders/701/po-documents')
          .body,
    ) as Map<String, dynamic>;
    expect(createBody['poDocumentIds'], const <int>[9101]);
    expect(linkBody['documentIds'], const <int>[9101]);
  });

  test('PoUploadStep reuses existing document when intent answers alreadyUploaded', () async {
    poAlreadyUploaded = true;
    final poDocId = await PoUploadStep.queue(
      engine,
      bytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
      fileName: 'po.pdf',
      contentType: 'application/pdf',
    );
    await orders.createOrder(poOrderInput(<int>[poDocId]));

    reachable = true;
    await engine.flushNow();

    expect(
      [for (final r in received) '${r.method} ${r.url.path}'],
      const <String>[
        'POST /api/order-po-uploads/intent',
        'POST /api/orders',
      ],
    );
    final createBody = jsonDecode(
      received.firstWhere((r) => '${r.method} ${r.url.path}' == 'POST /api/orders').body,
    ) as Map<String, dynamic>;
    expect(createBody['poDocumentIds'], const <int>[9102]);
  });

  test('GenericUploadStep asObjectKey resolves paper-file-key and refuses waiting fallback', () async {
    final urlRef = await GenericUploadStep.queue(
      engine,
      bytes: Uint8List.fromList(<int>[1, 2]),
      fileName: 'part.png',
      contentType: 'image/png',
      label: 'Part image',
    );
    final keyRef = await GenericUploadStep.queue(
      engine,
      bytes: Uint8List.fromList(<int>[3, 4]),
      fileName: 'part.step',
      contentType: 'application/octet-stream',
      label: 'CAD file',
      asObjectKey: true,
    );
    expect(urlRef, startsWith('paper-file:'));
    expect(keyRef, startsWith('paper-file-key:'));
    expect(OutboxSyncEngine.isLocalFile(keyRef), isTrue);
    expect(
      () => GenericUploadStep.refuseWaitingFiles(<String?>[keyRef]),
      throwsStateError,
    );

    await engine.record(
      operationType: 'items.create',
      method: 'POST',
      endpoint: '/api/items',
      body: <String, dynamic>{
        'name': 'Bracket',
        'photoUrl': urlRef,
        'cadFileKey': keyRef,
        'attachments': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'CAD Spec', 'objectKey': keyRef, 'fileName': 'part.step'},
        ],
      },
    );

    reachable = true;
    await engine.flushNow();

    final itemBody = jsonDecode(
      received.firstWhere((r) => '${r.method} ${r.url.path}' == 'POST /api/items').body,
    ) as Map<String, dynamic>;
    expect(itemBody['photoUrl'], 'https://files.test/k/set-photo');
    expect(itemBody['cadFileKey'], 'k/set-photo');
    expect(
      ((itemBody['attachments'] as List).single as Map)['objectKey'],
      'k/set-photo',
    );
  });
}
