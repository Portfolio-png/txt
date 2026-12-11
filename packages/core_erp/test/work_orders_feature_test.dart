import 'dart:convert';
import 'dart:io';

import 'package:core_erp/core/database/local_database_helper.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/features/quotes/domain/quote_models.dart';
import 'package:core_erp/features/work_orders/data/work_order_repository.dart';
import 'package:core_erp/features/work_orders/domain/work_order_models.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/features/work_orders/presentation/screens/work_orders_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('ApiWorkOrderRepository demo lifecycle: queue -> progress -> dispatch', () async {
    final repo = ApiWorkOrderRepository(useMockResponses: true);
    final created = await repo.createFromOrder(7);
    expect(created, hasLength(1));
    final wo = created.single;
    expect(wo.targetQty, 5);
    expect(wo.status, WorkOrderStatus.queued);

    final assigned = await repo.assignMachine(wo.id, machineId: 2, machineName: 'HAAS VF-2');
    expect(assigned.machineId, 2);
    expect(assigned.machineName, 'HAAS VF-2');

    final inProg = await repo.recordProgress(wo.id, completedDelta: 3, scrapDelta: 1);
    expect(inProg.completedQty, 3);
    expect(inProg.scrapQty, 1);
    expect(inProg.status, WorkOrderStatus.inProgress);

    final done = await repo.recordProgress(wo.id, completedDelta: 2);
    expect(done.completedQty, 5);
    expect(done.status, WorkOrderStatus.done);

    final d1 = await repo.dispatchWorkOrder(wo.id);
    expect(d1.alreadyDispatched, isFalse);
    expect(d1.workOrder.status, WorkOrderStatus.dispatched);
    expect(d1.challanId, isNotNull);

    final d2 = await repo.dispatchWorkOrder(wo.id);
    expect(d2.alreadyDispatched, isTrue);
    expect(d2.challanId, d1.challanId);
  });

  test('LocalFirstWorkOrderRepository queues progress offline and drains cleanly', () async {
    sqfliteFfiInit();
    final replicaDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in LocalDatabaseHelper.schemaStatements) {
      await replicaDb.execute(s);
    }
    for (final t in LocalDatabaseHelper.additiveTables) {
      for (final s in t.statements) {
        await replicaDb.execute(s);
      }
    }
    await replicaDb.insert('local_work_orders', <String, Object?>{
      'id': 11,
      'wo_no': 'WO-2026-0011',
      'order_item_id': 9,
      'machine_id': 3,
      'status': 'queued',
      'updated_at': '2026-12-10T10:00:00Z',
      'raw_payload_json': jsonEncode(<String, dynamic>{
        'id': 11,
        'woNo': 'WO-2026-0011',
        'orderItemId': 9,
        'orderNo': 'ORD-9',
        'itemId': 4,
        'itemName': 'Flange',
        'machineId': 3,
        'machineName': 'VMC-3',
        'targetQty': 4,
        'completedQty': 0,
        'status': 'queued',
      }),
    });

    final dir = await Directory.systemTemp.createTemp('wo_outbox_test_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final store = await OutboxStore.openAt(
      '${dir.path}/outbox.db',
      factory: databaseFactoryFfi,
    );

    final offlineClient = MockClient((req) async {
      throw const SocketException('offline');
    });
    final offlineEngine = OutboxSyncEngine(
      store: store,
      client: offlineClient,
      baseUrl: 'http://localhost:8080',
    );

    final repo = LocalFirstWorkOrderRepository(
      remote: ApiWorkOrderRepository(client: offlineClient, useMockResponses: false),
      replica: () async => replicaDb,
      isHydrated: () => true,
      outbox: () => offlineEngine,
    );

    final updated = await repo.recordProgress(11, completedDelta: 4);
    expect(updated.completedQty, 4);
    expect(updated.status, WorkOrderStatus.done);

    final unsettled = await store.unsettled();
    expect(unsettled, hasLength(1));
    expect(unsettled.single.operationType, 'work_orders.progress');

    offlineEngine.dispose();
    await replicaDb.close();
    await store.db.close();
  });

  testWidgets('WorkOrdersScreen renders machine queue and logs +1 piece', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repo = ApiWorkOrderRepository(useMockResponses: true);
    await repo.createFromOrder(55);
    final provider = WorkOrdersProvider(repository: repo);

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: provider,
        child: const MaterialApp(
          home: WorkOrdersScreen(
            machines: <QuoteMachineOption>[
              QuoteMachineOption(id: 1, name: 'HAAS VF-2'),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('CNC Work Orders'), findsOneWidget);
    expect(find.text('+1 Pc'), findsWidgets);
    await tester.tap(find.text('+1 Pc').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('1 / 5 pcs'), findsOneWidget);
  });
}
