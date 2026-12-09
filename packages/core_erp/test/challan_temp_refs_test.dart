import 'dart:convert';
import 'dart:io';

import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/features/delivery_challans/data/delivery_challan_repository.dart';
import 'package:core_erp/features/delivery_challans/data/local_first_challan_repository.dart';
import 'package:core_erp/features/delivery_challans/domain/delivery_challan.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// P2: a challan for a vendor, order or client made on this computer and not
// sent yet kept that party (it was dropped, since toJson keeps only server
// ids). P4: "Pending upload" is a label, never sent as the challan's number.

class _NoList implements ChallanRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Database db;
  late OutboxSyncEngine engine;
  late LocalFirstChallanRepository repository;
  late List<Map<String, dynamic>> challanBodies;
  var reachable = false;

  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final statement in OutboxStore.schemaStatements) {
      await db.execute(statement);
    }
    challanBodies = <Map<String, dynamic>>[];
    reachable = false;
    final client = MockClient((request) async {
      if (!reachable) throw const SocketException('offline');
      final path = request.url.path;
      if (path == '/api/vendors') {
        return http.Response(jsonEncode({'success': true, 'vendor': {'id': 77}}), 201);
      }
      if (path == '/api/orders') {
        return http.Response(jsonEncode({'success': true, 'order': {'id': 55}}), 201);
      }
      if (path == '/api/clients') {
        return http.Response(jsonEncode({'success': true, 'client': {'id': 33}}), 201);
      }
      challanBodies.add((jsonDecode(request.body) as Map).cast<String, dynamic>());
      return http.Response(
        jsonEncode({'success': true, 'data': {'id': 41, 'type': 'reception', 'challanNo': 'RC-0041', 'status': 'draft'}}),
        201,
      );
    });
    engine = OutboxSyncEngine(store: OutboxStore(db), client: client, baseUrl: 'http://srv');
    final overlay = PendingOverlay(store: () async => engine.store);
    repository = LocalFirstChallanRepository(
      remote: _NoList(),
      replica: () async => null,
      isHydrated: () => false,
      outbox: () => engine,
      overlay: overlay,
    );
  });

  tearDown(() async {
    engine.dispose();
    await db.close();
  });

  Future<int> queued(String endpoint, String table) async {
    final entry = await engine.record(
      operationType: '$table.create',
      method: 'POST',
      endpoint: endpoint,
      body: <String, dynamic>{'name': 'New'},
      preview: (tempId) => OutboxPreview.upsert(
        table: table,
        key: tempId,
        row: <String, dynamic>{'id': tempId, 'name': 'New'},
        label: 'Create',
      ),
    );
    return entry.tempId;
  }

  ChallanDraftInput draft({int orderId = 0, int vendorId = 0, int? owner, String no = ''}) =>
      ChallanDraftInput(
        type: ChallanType.reception, challanNo: no, orderId: orderId, orderIds: const <int>[],
        vendorId: vendorId, materialOwnerClientId: owner,
        date: DateTime(2026, 12, 9), location: '', sourceReference: '', notes: '', maintainStocks: true,
        customerName: '', customerGstin: '', vendorName: 'New', vendorGstin: '', items: const [],
      );

  test('a challan for an unsent vendor, order and client goes to the ones the server made (P2)', () async {
    final vendor = await queued('/api/vendors', 'local_vendors');
    final order = await queued('/api/orders', 'local_orders');
    final client = await queued('/api/clients', 'local_clients');
    await repository.createChallan(draft(orderId: order, vendorId: vendor, owner: client));

    reachable = true;
    await engine.flushNow();
    await engine.drain();
    expect(challanBodies, hasLength(1));
    expect(challanBodies.single['vendor_id'], 77);
    expect(challanBodies.single['order_id'], 55);
    expect(challanBodies.single['material_owner_client_id'], 33);
  });

  test('"Pending upload" is shown, never sent as the number (P4)', () async {
    final created = await repository.createChallan(draft());
    expect(created.challanNo, kPendingChallanNo);
    // The editor hands back what it was shown.
    await repository.updateChallan(created.id, draft(no: created.challanNo));

    reachable = true;
    await engine.flushNow();
    await engine.drain();
    expect(challanBodies, hasLength(2));
    expect(challanBodies.map((b) => b['challan_no']), everyElement(''));
    expect(realChallanNo(' RC-9 '), 'RC-9');
    expect(realChallanNo(kPendingChallanNo), '');
  });
}
