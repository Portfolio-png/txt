import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../../core/sync/outbox.dart';
import '../../../../core/sync/pending_overlay.dart';
import '../../../../core/sync/po_upload_step.dart';
import '../../../../core/sync/queued_save.dart';
import '../../../../core/sync/replica_reader.dart';
import '../../domain/order_entry.dart';
import '../../domain/order_fulfilment.dart';
import '../../domain/order_history.dart';
import '../../domain/order_inputs.dart';
import '../../domain/order_production_report.dart';
import '../../domain/order_trace.dart';
import '../../domain/po_document.dart';
import '../models/order_api_models.dart';
import 'order_repository.dart';

/// Serves the order list from the local replica and queues order mutations via
/// [OutboxSyncEngine.record] (Docs/architecture/18-local-first-writes.md,
/// Phase 4).
class LocalFirstOrderRepository implements OrderRepository {
  LocalFirstOrderRepository({
    required OrderRepository remote,
    required Future<Database?> Function() replica,
    required bool Function() isHydrated,
    OutboxSyncEngine? Function()? outbox,
    PendingOverlay? overlay,
    DateTime Function()? clock,
  }) : _remote = remote,
       _reader = ReplicaReader(
         replica: replica,
         isHydrated: isHydrated,
         overlay: overlay ?? PendingOverlay.instance,
       ),
       _outbox = outbox ?? (() => null),
       _clock = clock ?? DateTime.now;

  final OrderRepository _remote;
  final ReplicaReader _reader;
  final OutboxSyncEngine? Function() _outbox;
  final DateTime Function() _clock;
  static const String _table = 'local_order_items';

  @override
  Future<void> init() => _remote.init();

  @override
  Future<List<OrderEntry>> getOrders({
    String search = '',
    int? clientId,
    List<String> statuses = const <String>[],
    List<int> ids = const <int>[],
    int? limit,
    int offset = 0,
  }) async {
    final narrowed = search.trim().isNotEmpty ||
        (clientId != null && clientId > 0) ||
        statuses.isNotEmpty ||
        ids.isNotEmpty ||
        limit != null ||
        offset > 0;
    if (narrowed) {
      try {
        return await _remote.getOrders(
          search: search,
          clientId: clientId,
          statuses: statuses,
          ids: ids,
          limit: limit,
          offset: offset,
        );
      } catch (error) {
        if (!_isUnreachable(error) ||
            search.trim().isNotEmpty ||
            limit != null ||
            offset > 0) {
          rethrow;
        }
        final copy = await _reader.readAll<OrderEntry>(
          _table,
          orderBy: 'datetime(created_at) DESC, id DESC',
          fromJson: (json) => OrderDto.fromJson(json).toDomain(),
          overlaySort: (a, b) => b.createdAt.compareTo(a.createdAt),
        );
        if (copy == null) rethrow;
        return copy.where((o) {
          if (clientId != null && clientId > 0 && o.clientId != clientId) {
            return false;
          }
          if (statuses.isNotEmpty && !statuses.contains(o.status.name)) {
            return false;
          }
          if (ids.isNotEmpty && !ids.contains(o.id)) return false;
          return true;
        }).toList(growable: false);
      }
    }

    // `ORDER BY datetime(created_at) DESC, id DESC` — the id is the tiebreaker
    // and dropping it reorders rows created in the same second.
    final local = await _reader.readAll<OrderEntry>(
      _table,
      orderBy: 'datetime(created_at) DESC, id DESC',
      fromJson: (json) => OrderDto.fromJson(json).toDomain(),
      overlaySort: (a, b) => b.createdAt.compareTo(a.createdAt),
    );
    return local ?? _remote.getOrders();
  }

  static bool _isUnreachable(Object error) =>
      error is SocketException ||
      error is http.ClientException ||
      error is TimeoutException ||
      error is HandshakeException;

  Future<Map<String, dynamic>> _wireBody(
    QueuedSave q,
    String resolvedOrderNo,
    CreateOrderInput input,
  ) async {
    final requestInput = CreateOrderInput(
      orderNo: resolvedOrderNo,
      clientId: input.clientId,
      subContractorId: input.subContractorId,
      clientName: input.clientName,
      poNumber: input.poNumber,
      clientCode: input.clientCode,
      itemId: input.itemId,
      itemName: input.itemName,
      variationLeafNodeId: input.variationLeafNodeId,
      variationPathLabel: input.variationPathLabel,
      variationPathNodeIds: input.variationPathNodeIds,
      customVariationValues: input.customVariationValues,
      quantity: input.quantity,
      unitId: input.unitId,
      unitName: input.unitName,
      unitSymbol: input.unitSymbol,
      status: input.status,
      unitPrice: input.unitPrice,
      totalInvoicedQty: input.totalInvoicedQty,
      startDate: input.startDate,
      endDate: input.endDate,
      poDocumentIds: input.poDocumentIds,
      sourceSetId: input.sourceSetId,
      sourceSetName: input.sourceSetName,
      sourceSetMultiplier: input.sourceSetMultiplier,
    );
    final body = Map<String, dynamic>.from(
      CreateOrderRequest.fromInput(requestInput).toJson(),
    );
    body['clientId'] = await q.ref(body['clientId']);
    body['subContractorId'] = await q.ref(body['subContractorId']);
    body['itemId'] = await q.ref(body['itemId']);
    body['unitId'] = await q.ref(body['unitId']);
    body['sourceSetId'] = await q.ref(body['sourceSetId']);
    if (input.poDocumentIds.isNotEmpty) {
      body['poDocumentIds'] = await q.refs(input.poDocumentIds);
    }
    return body;
  }

  static Map<String, dynamic> _rowFromInput(
    int id,
    String resolvedOrderNo,
    CreateOrderInput input,
    String stamp, {
    Map<String, dynamic>? existing,
  }) => <String, dynamic>{
    ...?existing,
    'id': id,
    'orderNo': resolvedOrderNo,
    'clientId': input.clientId,
    'subContractorId': input.subContractorId,
    'clientName': input.clientName.trim(),
    'poNumber': input.poNumber.trim(),
    'clientCode': input.clientCode.trim(),
    'itemId': input.itemId,
    'itemName': input.itemName.trim(),
    'variationLeafNodeId': input.variationLeafNodeId,
    'variationPathLabel': input.variationPathLabel.trim(),
    'variationPathNodeIds': input.variationPathNodeIds,
    'customVariationValues': input.customVariationValues,
    'quantity': input.quantity,
    'unitId': input.unitId,
    'unitName': input.unitName.trim(),
    'unitSymbol': input.unitSymbol.trim(),
    'unitPrice': input.unitPrice,
    'totalInvoicedQty': input.totalInvoicedQty,
    'totalDeliveredQty': existing?['totalDeliveredQty'] ?? 0,
    'status': input.status.name,
    'createdAt': existing?['createdAt'] ?? stamp,
    'startDate': input.startDate?.toIso8601String(),
    'endDate': input.endDate?.toIso8601String(),
    'sourceSetId': input.sourceSetId,
    'sourceSetName': input.sourceSetName.trim(),
    'sourceSetMultiplier': input.sourceSetMultiplier,
  };

  @override
  Future<OrderEntry> createOrder(CreateOrderInput input) async {
    final engine = _outbox();
    if (engine == null) {
      PoUploadStep.refuseWaitingDocuments(input.poDocumentIds);
      return _wrote(_remote.createOrder(input));
    }
    final q = QueuedSave(engine);
    final resolvedOrderNo = input.orderNo.trim().isNotEmpty
        ? input.orderNo.trim()
        : 'ORD-${_clock().millisecondsSinceEpoch}';
    final stamp = _clock().toUtc().toIso8601String();
    final saved = await q.save(
      table: _table,
      operationType: 'orders.save',
      method: 'POST',
      endpoint: '/api/orders',
      body: await _wireBody(q, resolvedOrderNo, input),
      row: (tempId) => _rowFromInput(tempId, resolvedOrderNo, input, stamp),
      label: 'Create order $resolvedOrderNo',
    );
    return OrderDto.fromJson(saved.row).toDomain();
  }

  @override
  Future<OrderEntry> updateOrder(int orderId, CreateOrderInput input) async {
    final engine = _outbox();
    if (engine == null) {
      PoUploadStep.refuseWaitingDocuments(input.poDocumentIds);
      return _wrote(_remote.updateOrder(orderId, input));
    }
    final q = QueuedSave(engine);
    final key = await q.keyOf(orderId) ?? orderId;
    final stored = await _reader.readOne<Map<String, dynamic>>(
      _table,
      keyColumn: 'id',
      key: key,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    final resolvedOrderNo = input.orderNo.trim().isNotEmpty
        ? input.orderNo.trim()
        : '${stored?['orderNo'] ?? 'ORD-${_clock().millisecondsSinceEpoch}'}';
    final stamp = _clock().toUtc().toIso8601String();
    final saved = await q.save(
      table: _table,
      operationType: 'orders.update',
      method: 'PUT',
      endpoint: '/api/orders/${await engine.pathId(orderId)}',
      body: await _wireBody(q, resolvedOrderNo, input),
      id: key,
      row: (_) => _rowFromInput(
        key,
        resolvedOrderNo,
        input,
        stamp,
        existing: stored,
      ),
      label: 'Save order $resolvedOrderNo',
    );
    return OrderDto.fromJson(saved.row).toDomain();
  }

  @override
  Future<List<OrderDeletionSummary>> deleteOrder(
    int orderId, {
    String? wipBarcode,
    double? wipQty,
  }) async {
    final engine = _outbox();
    if (engine == null) {
      return _wrote(
        _remote.deleteOrder(orderId, wipBarcode: wipBarcode, wipQty: wipQty),
      );
    }
    final q = QueuedSave(engine);
    final key = await q.keyOf(orderId) ?? orderId;
    final stored = await _reader.readOne<Map<String, dynamic>>(
      _table,
      keyColumn: 'id',
      key: key,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    final orderNo = '${stored?['orderNo'] ?? 'order'}';
    await engine.record(
      operationType: 'orders.delete',
      method: 'DELETE',
      endpoint: '/api/orders/${await engine.pathId(orderId)}',
      body: (wipBarcode == null && wipQty == null)
          ? null
          : <String, dynamic>{
              'wip_barcode': ?wipBarcode,
              'wip_qty': ?wipQty,
            },
      preview: (_) => OutboxPreview.delete(
        table: _table,
        key: key,
        label: 'Delete $orderNo',
      ),
    );
    return const <OrderDeletionSummary>[];
  }

  @override
  Future<OrderEntry> updateOrderLifecycle(UpdateOrderLifecycleInput input) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.updateOrderLifecycle(input));
    final q = QueuedSave(engine);
    final key = await q.keyOf(input.id) ?? input.id;
    final stored = await _reader.readOne<Map<String, dynamic>>(
      _table,
      keyColumn: 'id',
      key: key,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    final orderNo = '${stored?['orderNo'] ?? 'order'}';
    final saved = await q.save(
      table: _table,
      operationType: 'orders.lifecycle',
      method: 'PATCH',
      endpoint: '/api/orders/${await engine.pathId(input.id)}/lifecycle',
      body: UpdateOrderLifecycleRequest.fromInput(input).toJson(),
      id: key,
      row: (_) => <String, dynamic>{
        ...?stored,
        'id': key,
        'status': input.status.name,
        if (input.startDate != null)
          'startDate': input.startDate!.toIso8601String(),
        if (input.endDate != null) 'endDate': input.endDate!.toIso8601String(),
      },
      label: 'Update $orderNo status',
    );
    return OrderDto.fromJson(saved.row).toDomain();
  }

  @override
  Future<void> linkPoDocuments(int orderId, List<int> documentIds) async {
    final engine = _outbox();
    if (engine == null) {
      PoUploadStep.refuseWaitingDocuments(documentIds);
      return _wrote(_remote.linkPoDocuments(orderId, documentIds));
    }
    final q = QueuedSave(engine);
    final key = await q.keyOf(orderId) ?? orderId;
    final stored = await _reader.readOne<Map<String, dynamic>>(
      _table,
      keyColumn: 'id',
      key: key,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    await engine.record(
      operationType: 'orders.linkPoDocuments',
      method: 'POST',
      endpoint: '/api/orders/${await engine.pathId(orderId)}/po-documents',
      body: <String, dynamic>{'documentIds': await q.refs(documentIds)},
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: key,
        row: <String, dynamic>{...?stored, 'id': key},
        label: 'Attach PO documents',
        answerIsRecord: false,
      ),
    );
  }

  // --- everything below only the server can answer --------------------------

  @override
  Future<PoUploadIntent> createPoUploadIntent(PoUploadIntentInput input) =>
      _remote.createPoUploadIntent(input);

  @override
  Future<PoDocumentEntry> completePoUpload(CompletePoUploadInput input) =>
      _remote.completePoUpload(input);

  @override
  Future<List<PoDocumentEntry>> getPoDocuments(int orderId) =>
      _remote.getPoDocuments(orderId);

  @override
  Future<List<OrderActivityEntry>> getOrderActivity(int orderId) =>
      _remote.getOrderActivity(orderId);

  @override
  Future<List<OrderStatusHistoryEntry>> getOrderStatusHistory(int orderId) =>
      _remote.getOrderStatusHistory(orderId);

  @override
  Future<Uri> createPoDocumentReadUrl(int documentId) =>
      _remote.createPoDocumentReadUrl(documentId);

  @override
  Future<OrderProductionReport> getProductionReport(String orderNo) =>
      _remote.getProductionReport(orderNo);

  @override
  Future<List<OrderReturn>> getOrderReturns(String orderNo) =>
      _remote.getOrderReturns(orderNo);

  @override
  Future<OrderReturn> createOrderReturn(CreateOrderReturnInput input) =>
      _wrote(_remote.createOrderReturn(input));

  @override
  Future<OrderTrace> getOrderTrace(String orderNo) => _remote.getOrderTrace(orderNo);

  @override
  Future<List<OrderFulfilment>> getFulfilment() => _remote.getFulfilment();

  /// A write just went to the server: until the replica has applied it, reads
  /// of what it touched go to the network, or the refresh that follows a save
  /// shows the row as it was before.
  Future<T> _wrote<T>(Future<T> write) =>
      write.whenComplete(() {
        for (final table in const <String>[_table]) {
          _reader.wrote(table);
        }
      });
}
