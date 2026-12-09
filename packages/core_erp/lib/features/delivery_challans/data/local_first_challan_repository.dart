import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/features/delivery_challans/domain/models/cancel_challan_options.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../app/reports/domain/reconciliation_report.dart';
import '../../../core/sync/outbox.dart';
import '../../../core/sync/pending_overlay.dart';
import '../../../core/sync/queued_save.dart';
import '../../../core/sync/replica_reader.dart';
import '../domain/challan_template.dart';
import '../domain/delivery_challan.dart';
import 'delivery_challan_repository.dart';

/// Serves the challan list from the local replica and queues challan writes
/// via [OutboxSyncEngine.record] (Docs/architecture/18-local-first-writes.md,
/// Bug L2).
class LocalFirstChallanRepository implements ChallanRepository {
  LocalFirstChallanRepository({
    required ChallanRepository remote,
    required Future<Database?> Function() replica,
    required bool Function() isHydrated,
    OutboxSyncEngine? Function()? outbox,
    int? Function()? currentUserId,
    PendingOverlay? overlay,
    DateTime Function()? clock,
  }) : _remote = remote,
       _overlay = overlay ?? PendingOverlay.instance,
       _reader = ReplicaReader(
         replica: replica,
         isHydrated: isHydrated,
         overlay: overlay ?? PendingOverlay.instance,
       ),
       _outbox = outbox ?? (() => null),
       _currentUserId = currentUserId ?? (() => null),
       _clock = clock ?? DateTime.now;

  final ChallanRepository _remote;
  final PendingOverlay _overlay;
  final ReplicaReader _reader;

  /// The user's outbox (core/sync/outbox.dart). With one, challan writes
  /// finish on this computer at once and send in the background via [record].
  /// Without one (demo, tests), writes go straight to the server as before.
  final OutboxSyncEngine? Function() _outbox;
  String? _outboxWarning;

  /// The signed-in user, so "mine only" can be answered from the replica when
  /// the server cannot be reached (B53). Null: that fallback is not offered.
  final int? Function() _currentUserId;
  final DateTime Function() _clock;
  static const String _table = 'local_delivery_challans';

  @override
  Future<List<DeliveryChallan>> getChallans({
    ChallanType? type,
    DeliveryChallanStatus? status,
    String search = '',
    DateTime? dateFrom,
    DateTime? dateTo,
    int? orderId,
    int? itemId,
    int? variationLeafNodeId,
    bool mineOnly = false,
  }) async {
    final narrowed = type != null ||
        status != null ||
        search.trim().isNotEmpty ||
        dateFrom != null ||
        dateTo != null ||
        orderId != null ||
        itemId != null ||
        variationLeafNodeId != null ||
        mineOnly;
    final onlyType = status == null && search.trim().isEmpty && dateFrom == null && dateTo == null &&
        orderId == null && itemId == null && variationLeafNodeId == null;

    if (!narrowed) {
      final overlayRows = await _overlay.rowsFor(_table);
      final local = await _reader.readAll<DeliveryChallan>(
        _table,
        orderBy: 'date(challan_date) DESC, id DESC',
        fromJson: DeliveryChallan.fromJson,
        overlaySort: (a, b) {
          final byDate = b.date.compareTo(a.date);
          return byDate != 0 ? byDate : b.id.compareTo(a.id);
        },
      );
      if (local != null) {
        return local
            .map((c) => _withOverlayMeta(c, overlayRows['${c.id}']))
            .toList(growable: false);
      }
      final remoteList = await _remote.getChallans();
      return _mergeWithPending(remoteList, overlayRows, type: null);
    }

    final overlayRows = onlyType ? await _overlay.rowsFor(_table) : const <String, PendingRow>{};
    try {
      final rest = await _remote.getChallans(
        type: type, status: status, search: search, dateFrom: dateFrom, dateTo: dateTo,
        orderId: orderId, itemId: itemId, variationLeafNodeId: variationLeafNodeId, mineOnly: mineOnly,
      );
      return onlyType ? _mergeWithPending(rest, overlayRows, type: type) : rest;
    } catch (error) {
      final copy = onlyType && _isUnreachable(error) ? await _fromCopy(type: type, mineOnly: mineOnly) : null;
      if (copy != null) {
        return _mergeWithPending(copy, overlayRows, type: type);
      }
      final pending = onlyType ? _pendingFromOverlay(overlayRows, type: type) : const <DeliveryChallan>[];
      if (pending.isNotEmpty) {
        return pending;
      }
      rethrow;
    }
  }

  static bool _isUnreachable(Object error) =>
      error is SocketException ||
      error is http.ClientException ||
      error is TimeoutException ||
      error is HandshakeException;

  /// The replica's challans, filtered here by type and creator as the server
  /// would (`dc.created_by = req.user.id`), in the server's order. Null when
  /// there is no copy to read, or "mine" was asked with no user to match.
  Future<List<DeliveryChallan>?> _fromCopy({ChallanType? type, required bool mineOnly}) async {
    final me = _currentUserId();
    if (mineOnly && me == null) return null;
    final db = await _reader.available();
    if (db == null) return null;
    final rows = await db.query(
      _table,
      columns: const <String>['raw_payload_json'],
      orderBy: 'date(challan_date) DESC, id DESC',
    );
    final overlayRows = await _overlay.rowsFor(_table);
    final out = <DeliveryChallan>[];
    for (final row in rows) {
      try {
        final raw = jsonDecode('${row['raw_payload_json']}');
        if (raw is! Map<String, dynamic>) continue;
        final id = raw['id'];
        final mine = id == null ? null : overlayRows['$id'];
        final effective = (mine != null && !mine.deleted && mine.row != null)
            ? mine.row!
            : raw;
        if (mine != null && mine.deleted && mine.state != PendingState.refused) {
          continue;
        }
        if (mineOnly) {
          final by = effective['created_by'] ?? effective['createdBy'];
          if ((by is num ? by.toInt() : int.tryParse('$by')) != me) continue;
        }
        final challan = DeliveryChallan.fromJson(effective);
        if (type != null && challan.type != type) continue;
        out.add(_withOverlayMeta(challan, mine));
      } catch (_) {
        continue; // One unreadable row does not hide the rest.
      }
    }
    return out;
  }

  static DeliveryChallan _withOverlayMeta(DeliveryChallan challan, PendingRow? row) {
    if (row == null) return challan;
    final state = switch (row.state) {
      PendingState.waiting => 'pending',
      PendingState.refused => 'conflict',
      PendingState.saved => null,
    };
    return challan.copyWith(
      outboxId: row.entryId,
      outboxState: state,
      outboxError: row.error,
    );
  }

  static List<DeliveryChallan> _pendingFromOverlay(
    Map<String, PendingRow> overlayRows, {
    ChallanType? type,
  }) {
    final out = <DeliveryChallan>[];
    for (final row in overlayRows.values) {
      if (row.deleted || row.row == null) continue;
      if (row.state == PendingState.saved) continue;
      final challan = _withOverlayMeta(DeliveryChallan.fromJson(row.row!), row);
      if (type != null && challan.type != type) continue;
      out.add(challan);
    }
    out.sort((a, b) => a.id.compareTo(b.id));
    return out;
  }

  static List<DeliveryChallan> _mergeWithPending(
    List<DeliveryChallan> base,
    Map<String, PendingRow> overlayRows, {
    ChallanType? type,
  }) {
    if (overlayRows.isEmpty) return base;
    final out = <DeliveryChallan>[];
    final seenIds = <int>{};
    for (final challan in base) {
      seenIds.add(challan.id);
      final mine = overlayRows['${challan.id}'];
      if (mine == null) {
        out.add(challan);
      } else if (mine.deleted && mine.state != PendingState.refused) {
        continue;
      } else if (!mine.deleted && mine.row != null) {
        final next = _withOverlayMeta(DeliveryChallan.fromJson(mine.row!), mine);
        if (type == null || next.type == type) out.add(next);
      } else {
        out.add(_withOverlayMeta(challan, mine));
      }
    }
    final prepended = <DeliveryChallan>[];
    for (final row in overlayRows.values) {
      if (row.deleted || row.row == null) continue;
      if (row.state == PendingState.saved) continue;
      final next = _withOverlayMeta(DeliveryChallan.fromJson(row.row!), row);
      if (seenIds.contains(next.id)) continue;
      if (type != null && next.type != type) continue;
      prepended.add(next);
    }
    prepended.sort((a, b) => a.id.compareTo(b.id));
    return prepended.isEmpty ? out : <DeliveryChallan>[...prepended, ...out];
  }

  @override
  String? get lastWarningMessage => _outboxWarning ?? _remote.lastWarningMessage;

  @override
  Future<void> init() => _remote.init();

  @override
  Future<CompanyProfile> getCompanyProfile() => _remote.getCompanyProfile();

  @override
  Future<CompanyProfile> updateCompanyProfile(CompanyProfile profile) => _remote.updateCompanyProfile(profile);

  @override
  Future<List<DeliveryChallan>> getOrderChallans(int orderId) => _remote.getOrderChallans(orderId);

  @override
  Future<DeliveryChallan> getChallan(int id) async {
    final key = (id < 0 ? await _overlay.serverIdOf(id) : null) ?? id;
    if (key < 0) {
      final mine = (await _overlay.rowsFor(_table))['$key'];
      if (mine != null && !mine.deleted && mine.row != null) {
        return _withOverlayMeta(DeliveryChallan.fromJson(mine.row!), mine);
      }
      throw const ChallanApiException('That challan is no longer waiting to be sent.');
    }
    return _remote.getChallan(key);
  }

  Future<Map<String, dynamic>> _wireBody(
    QueuedSave q,
    DeliveryChallanDraftInput input,
  ) async {
    final body = Map<String, dynamic>.from(input.toJson());
    body['challan_no'] = realChallanNo(input.challanNo);
    // toJson keeps only server ids (> 0); an order, vendor or client made on
    // this computer and not sent yet goes by its temp id, which [QueuedSave.ref]
    // turns into the server's id at send time (P2). Dropped, the challan was
    // saved with no vendor/order/owner.
    if (input.orderId < 0) body['order_id'] = input.orderId;
    if (input.vendorId < 0) body['vendor_id'] = input.vendorId;
    final owner = input.materialOwnerClientId;
    if (owner != null && owner < 0) body['material_owner_client_id'] = owner;
    if (body['order_id'] != null) {
      body['order_id'] = await q.ref(body['order_id']);
    }
    if (body['order_ids'] is List) {
      body['order_ids'] = await q.refs(body['order_ids'] as List);
    }
    if (body['vendor_id'] != null) {
      body['vendor_id'] = await q.ref(body['vendor_id']);
    }
    if (body['material_owner_client_id'] != null) {
      body['material_owner_client_id'] =
          await q.ref(body['material_owner_client_id']);
    }
    if (body['items'] is List) {
      body['items'] = [
        for (final item in body['items'] as List)
          if (item is Map<String, dynamic>)
            <String, dynamic>{
              ...item,
              if (item['order_item_id'] != null)
                'order_item_id': await q.ref(item['order_item_id']),
              if (item['item_id'] != null)
                'item_id': await q.ref(item['item_id']),
            }
          else
            item,
      ];
    }
    return body;
  }

  Map<String, dynamic> _rowFromInput(
    int id,
    DeliveryChallanDraftInput input, {
    required String status,
    required String stamp,
    Map<String, dynamic>? existing,
  }) {
    final typed = realChallanNo(input.challanNo);
    final existingNo = realChallanNo(
        '${existing?['challanNo'] ?? existing?['challan_no'] ?? ''}');
    final challanNo = typed.isNotEmpty
        ? typed
        : (existingNo.isNotEmpty ? existingNo : kPendingChallanNo);
    final me = _currentUserId();
    return <String, dynamic>{
      ...?existing,
      'id': id,
      'type': input.type.name,
      'purpose': input.purpose.name,
      'internalPurpose': input.internalPurpose,
      'internalSubtype': input.internalSubtype,
      'orderId': input.orderId == 0 ? null : input.orderId,
      'orderIds': input.orderIds,
      'reportGroupCodes': input.reportGroupCodes,
      'clientId': input.materialOwnerClientId,
      'orderNo': input.orderNo,
      'vendorId': input.vendorId == 0 ? null : input.vendorId,
      'challanNo': challanNo,
      'challan_no': challanNo,
      'date': input.date.toIso8601String(),
      'location': input.location,
      'sourceReference': input.sourceReference,
      'poNumber': input.poNumber,
      'poDate': input.poDate?.toIso8601String(),
      'notes': input.notes,
      'maintainStocks': input.maintainStocks,
      'customerName': input.customerName,
      'customerGstin': input.customerGstin,
      'vendorName': input.vendorName,
      'vendorGstin': input.vendorGstin,
      'status': status,
      'items': input.items.map((item) => item.toJson()).toList(growable: false),
      'itemsCount': input.items.length,
      'lineCount': input.items.length,
      if (me != null) 'created_by': existing?['created_by'] ?? me,
      if (me != null) 'createdBy': existing?['createdBy'] ?? me,
      'createdAt': existing?['createdAt'] ?? stamp,
      'updatedAt': stamp,
    };
  }

  @override
  Future<DeliveryChallan> createChallan(DeliveryChallanDraftInput input) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.createChallan(input));
    final q = QueuedSave(engine);
    final stamp = _clock().toUtc().toIso8601String();
    final labelName = input.customerName.trim().isNotEmpty
        ? input.customerName.trim()
        : (input.vendorName.trim().isNotEmpty
              ? input.vendorName.trim()
              : input.type.name);
    final saved = await q.save(
      table: _table,
      operationType: 'create_challan',
      method: 'POST',
      endpoint: '/api/challans',
      body: await _wireBody(q, input),
      row: (tempId) => _rowFromInput(
        tempId,
        input,
        status: 'draft',
        stamp: stamp,
      ),
      label: 'Create ${input.type.name} challan ($labelName)',
    );
    return DeliveryChallan.fromJson(saved.row).copyWith(outboxState: 'pending');
  }

  @override
  Future<DeliveryChallan> updateChallan(
    int id,
    DeliveryChallanDraftInput input,
  ) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.updateChallan(id, input));
    final q = QueuedSave(engine);
    final key = await q.keyOf(id) ?? id;
    final stored = await _reader.readOne<Map<String, dynamic>>(
      _table,
      keyColumn: 'id',
      key: key,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    final stamp = _clock().toUtc().toIso8601String();
    final saved = await q.save(
      table: _table,
      operationType: 'update_challan',
      method: 'PUT',
      endpoint: '/api/challans/${await engine.pathId(id)}',
      body: await _wireBody(q, input),
      id: key,
      row: (_) => _rowFromInput(
        key,
        input,
        status: '${stored?['status'] ?? 'draft'}',
        stamp: stamp,
        existing: stored,
      ),
      label: 'Save ${input.challanNo.trim().isEmpty ? 'challan' : input.challanNo.trim()}',
    );
    return DeliveryChallan.fromJson(saved.row).copyWith(outboxState: 'pending');
  }

  Future<DeliveryChallan> _queueStatusAction(
    int id, {
    required String action,
    required String status,
    required String operationType,
    Object? body = const <String, dynamic>{},
  }) async {
    final engine = _outbox()!;
    final q = QueuedSave(engine);
    final key = await q.keyOf(id) ?? id;
    final stored = await _reader.readOne<Map<String, dynamic>>(
      _table,
      keyColumn: 'id',
      key: key,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    if (id < 0 && stored == null) {
      throw const ChallanApiException('That challan is no longer waiting to be sent.');
    }
    final stamp = _clock().toUtc().toIso8601String();
    final hasNo = stored != null &&
        (stored.containsKey('challanNo') || stored.containsKey('challan_no'));
    final nextRow = <String, dynamic>{
      ...?stored,
      'id': key,
      if (!hasNo) 'challanNo': kPendingChallanNo,
      'status': status,
      'updatedAt': stamp,
    };
    final entry = await engine.record(
      operationType: operationType,
      method: 'POST',
      endpoint: '/api/challans/${await engine.pathId(id)}/$action',
      body: body,
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: key,
        row: nextRow,
        label: '${action[0].toUpperCase()}${action.substring(1)} challan ${nextRow['challanNo'] ?? nextRow['challan_no'] ?? key}',
      ),
    );
    return DeliveryChallan.fromJson(nextRow).copyWith(
      outboxId: entry.id,
      outboxState: 'pending',
    );
  }

  @override
  Future<DeliveryChallan> issueChallan(int id) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.issueChallan(id));
    return _queueStatusAction(
      id,
      action: 'issue',
      status: 'issued',
      operationType: 'issue_challan',
    );
  }

  @override
  Future<DeliveryChallan> reconcileChallan(int id, ChallanReconcileInput input) =>
      _wrote(_remote.reconcileChallan(id, input));

  @override
  Future<DeliveryChallan> cancelChallan(int id, {String? actionType}) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.cancelChallan(id, actionType: actionType));
    return _queueStatusAction(
      id,
      action: 'cancel',
      status: 'cancelled',
      operationType: 'cancel_challan',
      body: actionType == null ? const <String, dynamic>{} : <String, dynamic>{'action': actionType},
    );
  }

  @override
  Future<CancelChallanOptions> getCancelOptions(int id) => _remote.getCancelOptions(id);

  @override
  Future<void> deleteChallan(int id) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.deleteChallan(id));
    final q = QueuedSave(engine);
    final key = await q.keyOf(id) ?? id;
    final stored = await _reader.readOne<Map<String, dynamic>>(
      _table,
      keyColumn: 'id',
      key: key,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    final name = '${stored?['challanNo'] ?? stored?['challan_no'] ?? 'challan'}';
    await engine.record(
      operationType: 'delete_challan',
      method: 'DELETE',
      endpoint: '/api/challans/${await engine.pathId(id)}',
      body: null,
      preview: (_) => OutboxPreview.delete(
        table: _table,
        key: key,
        label: 'Delete $name',
      ),
    );
  }

  @override
  Future<void> recordPrint(int id) => _remote.recordPrint(id);

  @override
  Future<DeliveryChallan> savePieceBarcodes(
    int challanId,
    List<Map<String, dynamic>> barcodes,
  ) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.savePieceBarcodes(challanId, barcodes));
    final q = QueuedSave(engine);
    final key = await q.keyOf(challanId) ?? challanId;
    final stored = await _reader.readOne<Map<String, dynamic>>(
      _table,
      keyColumn: 'id',
      key: key,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    final stamp = _clock().toUtc().toIso8601String();
    final nextRow = <String, dynamic>{
      ...?stored,
      'id': key,
      'updatedAt': stamp,
    };
    final entry = await engine.record(
      operationType: 'challans.pieceBarcodes',
      method: 'POST',
      endpoint: '/api/challans/${await engine.pathId(challanId)}/piece-barcodes',
      body: <String, dynamic>{'barcodes': barcodes},
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: key,
        row: nextRow,
        label: 'Save sheet barcodes',
      ),
    );
    return DeliveryChallan.fromJson(nextRow).copyWith(
      outboxId: entry.id,
      outboxState: 'pending',
    );
  }

  @override
  Future<Map<String, dynamic>?> lookupSheetBarcode(String code) => _remote.lookupSheetBarcode(code);

  @override
  Future<DeliveryChallan> updateChallanReportGroups(
    int id,
    List<String> reportGroupCodes,
  ) async {
    final engine = _outbox();
    if (engine == null) {
      return _wrote(_remote.updateChallanReportGroups(id, reportGroupCodes));
    }
    final normalized = reportGroupCodes
        .map((code) => code.trim().toUpperCase())
        .where((code) => code.isNotEmpty)
        .toSet()
        .toList(growable: false)
      ..sort();
    final q = QueuedSave(engine);
    final key = await q.keyOf(id) ?? id;
    final stored = await _reader.readOne<Map<String, dynamic>>(
      _table,
      keyColumn: 'id',
      key: key,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    final stamp = _clock().toUtc().toIso8601String();
    final nextRow = <String, dynamic>{
      ...?stored,
      'id': key,
      'reportGroupCodes': normalized,
      'updatedAt': stamp,
    };
    final entry = await engine.record(
      operationType: 'challans.reportGroups',
      method: 'PATCH',
      endpoint: '/api/challans/${await engine.pathId(id)}/report-groups',
      body: <String, dynamic>{'reportGroupCodes': normalized},
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: key,
        row: nextRow,
        label: 'Update challan report groups',
      ),
    );
    return DeliveryChallan.fromJson(nextRow).copyWith(
      outboxId: entry.id,
      outboxState: 'pending',
    );
  }

  @override
  Future<ReconciliationReportSnapshot> getReconciliationReport() => _remote.getReconciliationReport();

  @override
  Future<List<InvoiceHeader>> getInvoices() => _remote.getInvoices();

  @override
  Future<InvoiceHeader> getInvoice(int id) => _remote.getInvoice(id);

  @override
  Future<InvoiceHeader> updateInvoiceStatus(int id, String status) => _remote.updateInvoiceStatus(id, status);

  @override
  Future<InvoiceHeader> createInvoice(InvoiceDraftInput input) => _remote.createInvoice(input);

  @override
  Future<InvoiceHeader> updateInvoice(int id, InvoiceDraftInput input) => _remote.updateInvoice(id, input);

  @override
  Future<void> deleteInvoice(int id) => _remote.deleteInvoice(id);

  @override
  Future<Uint8List> fetchInvoicePdf(int invoiceId) => _remote.fetchInvoicePdf(invoiceId);

  @override
  Future<List<ConversionOverride>> getConversionOverrides() => _remote.getConversionOverrides();

  @override
  Future<ConversionOverride> saveConversionOverride(
    ConversionOverrideInput input,
  ) => _remote.saveConversionOverride(input);

  @override
  Future<List<WasteAuditRow>> getWasteAuditRows() => _remote.getWasteAuditRows();

  @override
  Future<ClientStatementReport> generateClientStatementReport({
    required String reportGroupCode,
    required List<String> challanNos,
    required List<String> receptionChallanNos,
  }) => _remote.generateClientStatementReport(reportGroupCode: reportGroupCode, challanNos: challanNos, receptionChallanNos: receptionChallanNos);

  @override
  Future<List<CompletedProductionRun>> getCompletedProductionRuns({
    String search = '',
    int limit = 25,
  }) => _remote.getCompletedProductionRuns(search: search, limit: limit);

  @override
  Future<List<ChallanTemplate>> getTemplates({
    ChallanTemplatePartyType? partyType,
    int? partyId,
    ChallanType? challanType,
    bool activeOnly = false,
  }) => _remote.getTemplates(partyType: partyType, partyId: partyId, challanType: challanType, activeOnly: activeOnly);

  @override
  Future<List<ChallanTemplateScan>> getTemplateScans({int limit = 24}) => _remote.getTemplateScans(limit: limit);

  @override
  Future<ChallanTemplate> createTemplate(ChallanTemplateInput input) => _remote.createTemplate(input);

  @override
  Future<ChallanTemplate> updateTemplate(int id, ChallanTemplateInput input) => _remote.updateTemplate(id, input);

  @override
  Future<void> deleteTemplate(int id) => _remote.deleteTemplate(id);

  @override
  Future<ChallanTemplateUploadTarget> createTemplateUploadIntent(
    ChallanTemplateUploadIntentInput input,
  ) => _remote.createTemplateUploadIntent(input);

  @override
  Future<ChallanTemplateBackground> completeTemplateUpload({
    required String uploadSessionId,
    required String objectKey,
  }) => _remote.completeTemplateUpload(uploadSessionId: uploadSessionId, objectKey: objectKey);

  @override
  Future<ChallanTemplateUploadTarget> createTemplateStampUploadIntent(
    ChallanTemplateUploadIntentInput input,
  ) => _remote.createTemplateStampUploadIntent(input);

  @override
  Future<ChallanTemplateBackground> completeTemplateStampUpload({
    required String uploadSessionId,
    required String objectKey,
  }) => _remote.completeTemplateStampUpload(uploadSessionId: uploadSessionId, objectKey: objectKey);

  @override
  Uri templatePreviewUri({
    required int challanId,
    int? templateId,
    required String mode,
  }) => _remote.templatePreviewUri(challanId: challanId, templateId: templateId, mode: mode);

  @override
  Future<Uint8List> fetchTemplatePreviewPdf({
    required int challanId,
    int? templateId,
    required String mode,
  }) => _remote.fetchTemplatePreviewPdf(challanId: challanId, templateId: templateId, mode: mode);

  @override
  Uri templateTestPrintUri({
    required int templateId,
    required String mode,
    int? itemCount,
  }) => _remote.templateTestPrintUri(templateId: templateId, mode: mode, itemCount: itemCount);

  @override
  Future<Uint8List> fetchTemplateTestPrintPdf({
    required int templateId,
    required String mode,
    int? itemCount,
    List<ChallanTemplateMapping>? mappings,
  }) => _remote.fetchTemplateTestPrintPdf(templateId: templateId, mode: mode, itemCount: itemCount, mappings: mappings);

  /// A write just went to the server: until the replica has applied it, reads
  /// of what it touched go to the network, or the refresh that follows a save
  /// shows the row as it was before.
  Future<T> _wrote<T>(Future<T> write) =>
      write.whenComplete(() {
        for (final table in const <String>['local_delivery_challans', 'local_order_items', 'local_materials']) {
          _reader.wrote(table);
        }
      });
}
