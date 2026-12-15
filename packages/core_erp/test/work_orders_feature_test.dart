import 'dart:convert';
import 'dart:io';

import 'package:core_erp/core/database/local_database_helper.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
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

  test('pieces handed out with no connection wait in the queue', () async {
    sqfliteFfiInit();
    final replicaDb = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    for (final t in LocalDatabaseHelper.additiveTables) {
      for (final s in t.statements) {
        await replicaDb.execute(s);
      }
    }
    await replicaDb.insert('local_work_orders', <String, Object?>{
      'id': 21,
      'wo_no': 'WO-2026-0021',
      'order_item_id': 9,
      'status': 'queued',
      'updated_at': '2026-12-13T10:00:00Z',
      'raw_payload_json': jsonEncode(<String, dynamic>{
        'id': 21,
        'woNo': 'WO-2026-0021',
        'orderItemId': 9,
        'orderNo': 'ORD-9',
        'itemId': 4,
        'itemName': 'Flange',
        'machines': <Object>[],
        'targetQty': 200,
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
    final offline = MockClient(
      (_) async => throw const SocketException('offline'),
    );
    final engine = OutboxSyncEngine(
      store: store,
      client: offline,
      baseUrl: 'http://localhost:8080',
    );
    final repo = LocalFirstWorkOrderRepository(
      remote: ApiWorkOrderRepository(client: offline, useMockResponses: false),
      replica: () async => replicaDb,
      isHydrated: () => true,
      outbox: () => engine,
      overlay: PendingOverlay(store: () async => store),
    );

    await repo.setMachinePieces(
      21,
      machineId: 1,
      machineName: 'VMC 1',
      quantity: 120,
    );
    // The second starts from the first, though neither has been sent.
    final both = await repo.setMachinePieces(
      21,
      machineId: 2,
      machineName: 'VMC 2',
      quantity: 80,
    );
    expect(both.leftToHandOut, 0);
    expect(
      (await repo.listWorkOrders()).single.machines.map((m) => m.quantity),
      [120, 80],
    );
    // Scrap weighed while the server is away waits too, with when it was
    // weighed, and is on the part meanwhile.
    final weighed = await repo.addScrap(
      21,
      const ScrapEntry(
        id: 0,
        weightMg: 6400000,
        machineId: 2,
        machineName: 'VMC 2',
        occurredAt: '2026-12-14T10:00:00.000Z',
      ),
    );
    expect(weighed.scrapMgOn(2), 6400000);
    expect((await repo.listWorkOrders()).single.scrapMg, 6400000);

    // What the server would turn down is not queued.
    await expectLater(
      repo.setMachinePieces(
        21,
        machineId: 1,
        machineName: 'VMC 1',
        quantity: 121,
      ),
      throwsStateError,
    );
    final waiting = await store.unsettled();
    expect(waiting.map((e) => '${e.method} ${e.endpoint}'), [
      'PUT /api/work-orders/21/machines/1',
      'PUT /api/work-orders/21/machines/2',
      'POST /api/work-orders/21/scrap',
    ]);
    expect(waiting.map((e) => e.payloadJson), [
      '{"quantity":120}',
      '{"quantity":80}',
      '{"weightMg":6400000,"machineId":2,'
          '"occurredAt":"2026-12-14T10:00:00.000Z"}',
    ]);

    engine.dispose();
    await replicaDb.close();
    await store.db.close();
  });

  group('pieces handed out to machines', () {
    const job = WorkOrderRecord(
      id: 1,
      woNo: 'WO-1',
      orderItemId: 9,
      orderNo: 'ORD-1',
      itemId: 4,
      itemName: 'housing',
      targetQty: 200,
    );

    test('a part is shared between machines, never more than is left', () {
      final one = job.withMachinePieces(1, machineName: 'VMC 1', quantity: 120);
      expect(one.leftToHandOut, 80);
      expect(one.machineId, 1, reason: 'one machine: the job is on it');

      final two = one.withMachinePieces(2, machineName: 'VMC 2', quantity: 80);
      expect(two.leftToHandOut, 0);
      expect(two.machineId, isNull, reason: 'shared: no single machine');
      expect(two.machineName, 'VMC 1, VMC 2');

      expect(
        () => one.withMachinePieces(2, machineName: 'VMC 2', quantity: 81),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Only 80 more pieces of housing are left to hand out.',
          ),
        ),
      );
      // Saying the same number twice is saying it once.
      expect(
        two
            .withMachinePieces(2, machineName: 'VMC 2', quantity: 80)
            .machines
            .map((m) => m.quantity),
        [120, 80],
      );
    });

    test('made pieces stay with their machine when the rest is taken back', () {
      final running = job
          .withMachinePieces(1, machineName: 'VMC 1', quantity: 120)
          .withProgress(machineId: 1, completedDelta: 40, scrapDelta: 2);
      expect(running.completedQty, 40);
      expect(running.status, WorkOrderStatus.inProgress);
      expect(running.leftToHandOut, 80);

      expect(
        () => running.withMachinePieces(1, machineName: 'VMC 1', quantity: 39),
        throwsStateError,
      );
      final back = running.withMachinePieces(
        1,
        machineName: 'VMC 1',
        quantity: 40,
      );
      expect(back.leftToHandOut, 160);
      expect(back.machines.single.isDone, isTrue);

      final none = job
          .withMachinePieces(1, machineName: 'VMC 1', quantity: 120)
          .withMachinePieces(1, machineName: 'VMC 1', quantity: 0);
      expect(none.machines, isEmpty);
      expect(none.machineId, isNull);
      expect(none.leftToHandOut, 200);
    });

    test('a shared part has to say which machine made the pieces', () {
      final shared = job
          .withMachinePieces(1, machineName: 'VMC 1', quantity: 120)
          .withMachinePieces(2, machineName: 'VMC 2', quantity: 80);
      expect(() => shared.withProgress(completedDelta: 1), throwsStateError);

      final started = shared.withProgress(
        machineId: 2,
        status: WorkOrderStatus.inProgress,
      );
      expect(started.status, WorkOrderStatus.inProgress);
      expect(started.heldBy(1)!.status, WorkOrderStatus.queued);

      final done = shared
          .withProgress(machineId: 1, completedDelta: 120)
          .withProgress(machineId: 2, completedDelta: 80);
      expect(done.status, WorkOrderStatus.done);
      expect(done.machines.every((m) => m.isDone), isTrue);
    });

    test('who holds what survives being kept on this computer; a job kept '
        'from before reads as all on its one machine', () {
      final kept = WorkOrderRecord.fromJson(
        jsonDecode(
              jsonEncode(
                job
                    .withMachinePieces(1, machineName: 'VMC 1', quantity: 120)
                    .withProgress(machineId: 1, completedDelta: 5)
                    .toJson(),
              ),
            )
            as Map<String, dynamic>,
      );
      expect(kept.machines.single.quantity, 120);
      expect(kept.machines.single.completedQty, 5);

      final older = WorkOrderRecord.fromJson(<String, dynamic>{
        ...job.toJson()..remove('machines'),
        'machineId': 3,
        'machineName': 'VMC 3',
        'completedQty': 10,
      });
      expect(older.machines.single.quantity, 200);
      expect(older.machines.single.completedQty, 10);
      expect(older.leftToHandOut, 0);
    });
  });

  testWidgets('All jobs lists each part, and records one more piece', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repo = ApiWorkOrderRepository(useMockResponses: true);
    final made = (await repo.createFromOrder(55)).single;
    final provider = WorkOrdersProvider(repository: repo);

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: provider,
        child: const MaterialApp(
          home: WorkOrdersScreen(
            machines: <OrderMachine>[OrderMachine(id: 1, name: 'HAAS VF-2')],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('All jobs'));
    await tester.pumpAndSettle();

    final card = find.byKey(ValueKey<String>('job_${made.id}'));
    await tester.tap(
      find.descendant(of: card, matching: find.text('+1 made')),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: card, matching: find.text('1 of 5 pcs made')),
      findsOneWidget,
    );
  });
}
