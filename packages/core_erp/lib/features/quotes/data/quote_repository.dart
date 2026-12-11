import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../core/media/file_cache.dart';
import '../../../core/sync/generic_upload_step.dart';
import '../../../core/sync/outbox.dart';
import '../../../core/sync/pending_overlay.dart';
import '../../../core/sync/queued_save.dart';
import '../../../core/sync/replica_reader.dart';
import '../domain/quote_models.dart';

abstract class QuoteRepository {
  Future<List<QuoteRecord>> getQuotes({
    String search = '',
    String status = '',
    int? clientId,
  });

  Future<QuoteRecord?> getQuote(int id);

  Future<QuoteRecord> createQuote(QuoteSaveInput input);

  Future<QuoteRecord> updateQuote(int id, QuoteSaveInput input);

  Future<QuoteRecord> updateStatus(int id, QuoteStatus status);

  Future<QuoteConvertResult> convertToOrder(
    int id, {
    String? orderNo,
    String? poNumber,
  });

  Future<void> deleteQuote(int id);

  Future<String> uploadCadFile({
    required Uint8List bytes,
    required String fileName,
    required String contentType,
  });

  Future<Uint8List?> fetchCadBytes({required String objectKey});
}

class ApiQuoteRepository implements QuoteRepository {
  ApiQuoteRepository({
    http.Client? client,
    this.baseUrl = 'http://localhost:8080',
    this.useMockResponses = true,
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final String baseUrl;
  final bool useMockResponses;

  static final List<QuoteRecord> _mockQuotes = <QuoteRecord>[];
  static final Map<String, Uint8List> _mockFiles = <String, Uint8List>{};
  static int _mockNextId = 1;

  String get _root => baseUrl.replaceFirst(RegExp(r'/$'), '');

  Map<String, dynamic> _decodeJson(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return decoded.cast<String, dynamic>();
    throw const FormatException('Unexpected JSON payload from quotes API');
  }

  String _extractError(http.Response response, String fallback) {
    try {
      final map = _decodeJson(response.body);
      final err = map['error'];
      if (err is String && err.trim().isNotEmpty) return err;
    } catch (_) {}
    return fallback;
  }

  @override
  Future<List<QuoteRecord>> getQuotes({
    String search = '',
    String status = '',
    int? clientId,
  }) async {
    if (useMockResponses) {
      return _mockQuotes.where((q) {
        if (status.isNotEmpty && q.status.apiValue != status) return false;
        if (clientId != null && clientId > 0 && q.clientId != clientId) {
          return false;
        }
        final needle = search.trim().toLowerCase();
        if (needle.isNotEmpty) {
          final hit = q.quoteNo.toLowerCase().contains(needle) ||
              q.clientName.toLowerCase().contains(needle) ||
              q.lines.any(
                (l) =>
                    l.title.toLowerCase().contains(needle) ||
                    l.cadFileName.toLowerCase().contains(needle),
              );
          if (!hit) return false;
        }
        return true;
      }).toList(growable: false);
    }

    final query = <String, String>{};
    if (search.trim().isNotEmpty) query['search'] = search.trim();
    if (status.trim().isNotEmpty) query['status'] = status.trim();
    if (clientId != null && clientId > 0) query['clientId'] = '$clientId';
    final uri = Uri.parse('$_root/api/quotes').replace(
      queryParameters: query.isEmpty ? null : query,
    );
    final res = await _client.get(uri);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'Failed to load quotes (${res.statusCode})'));
    }
    final map = _decodeJson(res.body);
    final list = map['quotes'];
    if (list is! List) return const <QuoteRecord>[];
    return list
        .whereType<Map>()
        .map((e) => QuoteRecord.fromJson(e.cast<String, dynamic>()))
        .toList(growable: false);
  }

  @override
  Future<QuoteRecord?> getQuote(int id) async {
    if (useMockResponses) {
      return _mockQuotes.where((q) => q.id == id).firstOrNull;
    }
    final res = await _client.get(Uri.parse('$_root/api/quotes/$id'));
    if (res.statusCode == 404) return null;
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'Failed to load quote ($id)'));
    }
    final map = _decodeJson(res.body);
    final raw = map['quote'];
    if (raw is! Map) return null;
    return QuoteRecord.fromJson(raw.cast<String, dynamic>());
  }

  Map<String, dynamic> _inputBody(QuoteSaveInput input) => <String, dynamic>{
    'clientId': input.clientId,
    if (input.status != null) 'status': input.status!.apiValue,
    'validUntil': input.validUntil,
    'currency': input.currency,
    'notes': input.notes,
    'lines': input.lines
        .asMap()
        .entries
        .map((e) => e.value.copyWith(seq: e.key + 1).toJson())
        .toList(growable: false),
  };

  @override
  Future<QuoteRecord> createQuote(QuoteSaveInput input) async {
    if (useMockResponses) {
      final id = _mockNextId++;
      final now = DateTime.now().toUtc().toIso8601String();
      final record = QuoteRecord(
        id: id,
        quoteNo: 'QT-DEMO-${id.toString().padLeft(4, '0')}',
        clientId: input.clientId,
        clientName: input.clientName,
        status: input.status ?? QuoteStatus.draft,
        validUntil: input.validUntil,
        currency: input.currency,
        notes: input.notes,
        totalAmount: input.totalAmount,
        lineCount: input.lines.length,
        lines: input.lines
            .asMap()
            .entries
            .map(
              (e) => e.value.copyWith(
                id: id * 100 + e.key + 1,
                quoteId: id,
                seq: e.key + 1,
                lineTotal: e.value.computedTotal,
              ),
            )
            .toList(growable: false),
        createdAt: now,
        updatedAt: now,
      );
      _mockQuotes.insert(0, record);
      return record;
    }

    final res = await _client.post(
      Uri.parse('$_root/api/quotes'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(_inputBody(input)),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'Failed to create quote (${res.statusCode})'));
    }
    final map = _decodeJson(res.body);
    return QuoteRecord.fromJson((map['quote'] as Map).cast<String, dynamic>());
  }

  @override
  Future<QuoteRecord> updateQuote(int id, QuoteSaveInput input) async {
    if (useMockResponses) {
      final idx = _mockQuotes.indexWhere((q) => q.id == id);
      if (idx < 0) throw StateError('Quote not found');
      final prev = _mockQuotes[idx];
      final now = DateTime.now().toUtc().toIso8601String();
      final updated = QuoteRecord(
        id: prev.id,
        quoteNo: prev.quoteNo,
        clientId: input.clientId,
        clientName: input.clientName,
        status: input.status ?? prev.status,
        validUntil: input.validUntil,
        currency: input.currency,
        notes: input.notes,
        totalAmount: input.totalAmount,
        lineCount: input.lines.length,
        lines: input.lines
            .asMap()
            .entries
            .map(
              (e) => e.value.copyWith(
                id: prev.id * 100 + e.key + 1,
                quoteId: prev.id,
                seq: e.key + 1,
                lineTotal: e.value.computedTotal,
              ),
            )
            .toList(growable: false),
        createdAt: prev.createdAt,
        updatedAt: now,
      );
      _mockQuotes[idx] = updated;
      return updated;
    }

    final res = await _client.put(
      Uri.parse('$_root/api/quotes/$id'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(_inputBody(input)),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'Failed to update quote (${res.statusCode})'));
    }
    final map = _decodeJson(res.body);
    return QuoteRecord.fromJson((map['quote'] as Map).cast<String, dynamic>());
  }

  @override
  Future<QuoteRecord> updateStatus(int id, QuoteStatus status) async {
    if (useMockResponses) {
      final idx = _mockQuotes.indexWhere((q) => q.id == id);
      if (idx < 0) throw StateError('Quote not found');
      final prev = _mockQuotes[idx];
      final next = QuoteRecord(
        id: prev.id,
        quoteNo: prev.quoteNo,
        clientId: prev.clientId,
        clientName: prev.clientName,
        status: status,
        validUntil: prev.validUntil,
        currency: prev.currency,
        notes: prev.notes,
        convertedOrderNo: prev.convertedOrderNo,
        convertedAt: prev.convertedAt,
        totalAmount: prev.totalAmount,
        lineCount: prev.lineCount,
        lines: prev.lines,
        createdAt: prev.createdAt,
        updatedAt: DateTime.now().toUtc().toIso8601String(),
      );
      _mockQuotes[idx] = next;
      return next;
    }

    final res = await _client.patch(
      Uri.parse('$_root/api/quotes/$id/status'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{'status': status.apiValue}),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'Failed to change quote status (${res.statusCode})'));
    }
    final map = _decodeJson(res.body);
    return QuoteRecord.fromJson((map['quote'] as Map).cast<String, dynamic>());
  }

  @override
  Future<QuoteConvertResult> convertToOrder(
    int id, {
    String? orderNo,
    String? poNumber,
  }) async {
    if (useMockResponses) {
      final idx = _mockQuotes.indexWhere((q) => q.id == id);
      if (idx < 0) throw StateError('Quote not found');
      final prev = _mockQuotes[idx];
      final resolvedOrderNo = prev.convertedOrderNo ?? (orderNo ?? 'ORD-QT-${prev.id}');
      final already = prev.isConverted;
      final next = QuoteRecord(
        id: prev.id,
        quoteNo: prev.quoteNo,
        clientId: prev.clientId,
        clientName: prev.clientName,
        status: QuoteStatus.converted,
        validUntil: prev.validUntil,
        currency: prev.currency,
        notes: prev.notes,
        convertedOrderNo: resolvedOrderNo,
        convertedAt: prev.convertedAt ?? DateTime.now().toUtc().toIso8601String(),
        totalAmount: prev.totalAmount,
        lineCount: prev.lineCount,
        lines: prev.lines,
        createdAt: prev.createdAt,
        updatedAt: DateTime.now().toUtc().toIso8601String(),
      );
      _mockQuotes[idx] = next;
      return QuoteConvertResult(
        quote: next,
        orderNos: <String>[resolvedOrderNo],
        alreadyConverted: already,
      );
    }

    final res = await _client.post(
      Uri.parse('$_root/api/quotes/$id/convert-to-order'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{
        if (orderNo != null && orderNo.trim().isNotEmpty) 'orderNo': orderNo.trim(),
        if (poNumber != null && poNumber.trim().isNotEmpty) 'poNumber': poNumber.trim(),
      }),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'Failed to convert quote (${res.statusCode})'));
    }
    final map = _decodeJson(res.body);
    final rawQuote = (map['quote'] as Map).cast<String, dynamic>();
    final rawOrders = map['orders'] is List ? map['orders'] as List : const [];
    final orderNos = rawOrders
        .whereType<Map>()
        .map((o) => '${o['orderNo'] ?? ''}')
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList(growable: false);
    return QuoteConvertResult(
      quote: QuoteRecord.fromJson(rawQuote),
      orderNos: orderNos,
      alreadyConverted: map['alreadyConverted'] == true,
    );
  }

  @override
  Future<void> deleteQuote(int id) async {
    if (useMockResponses) {
      _mockQuotes.removeWhere((q) => q.id == id);
      return;
    }
    final res = await _client.delete(Uri.parse('$_root/api/quotes/$id'));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'Failed to delete quote (${res.statusCode})'));
    }
  }

  @override
  Future<String> uploadCadFile({
    required Uint8List bytes,
    required String fileName,
    required String contentType,
  }) async {
    if (useMockResponses) {
      final key = 'generic/demo/${DateTime.now().microsecondsSinceEpoch}_$fileName';
      _mockFiles[key] = bytes;
      await FileCache.instance.put('cad:$key', bytes);
      return key;
    }

    final intentRes = await _client.post(
      Uri.parse('$_root/api/upload/generic'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{
        'fileName': fileName,
        'contentType': contentType,
        'sizeBytes': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
      }),
    );
    if (intentRes.statusCode < 200 || intentRes.statusCode >= 300) {
      throw StateError(_extractError(intentRes, 'CAD upload intent failed'));
    }
    final intentMap = _decodeJson(intentRes.body);
    final upload = ((intentMap['intent'] as Map)['upload'] as Map).cast<String, dynamic>();
    final uploadUrl = '${upload['uploadUrl']}';
    final objectKey = '${upload['objectKey']}';
    final rawHeaders = upload['headers'];
    final putHeaders = <String, String>{
      if (rawHeaders is Map)
        for (final entry in rawHeaders.entries) '${entry.key}': '${entry.value}',
    };

    // Presigned S3 URLs must NOT receive app Authorization headers; the repo's
    // _client may wrap AuthenticatedHttpClient, so use a bare client only when
    // targeting another origin, or put through plain http.Client for presigned.
    final targetUri = Uri.parse(uploadUrl);
    final serverOrigin = Uri.parse(_root).origin;
    final putClient = targetUri.origin == serverOrigin ? _client : http.Client();
    try {
      final putRes = await putClient.put(
        targetUri,
        headers: putHeaders,
        body: bytes,
      );
      if (putRes.statusCode < 200 || putRes.statusCode >= 300) {
        throw StateError('CAD storage upload failed (${putRes.statusCode})');
      }
    } finally {
      if (!identical(putClient, _client)) putClient.close();
    }

    await FileCache.instance.put('cad:$objectKey', bytes);
    return objectKey;
  }

  @override
  Future<Uint8List?> fetchCadBytes({required String objectKey}) async {
    final trimmed = objectKey.trim();
    if (trimmed.isEmpty) return null;
    if (useMockResponses) {
      return _mockFiles[trimmed] ?? FileCache.instance.read('cad:$trimmed');
    }

    final cached = await FileCache.instance.read('cad:$trimmed');
    if (cached != null && cached.isNotEmpty) return cached;

    final res = await _client.post(
      Uri.parse('$_root/api/assets/object-read-url'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{'objectKey': trimmed}),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'Could not get CAD read link'));
    }
    final map = _decodeJson(res.body);
    final readUrl = '${map['readUrl'] ?? ''}';
    if (readUrl.isEmpty) return null;
    return FileCache.instance.fetch('cad:$trimmed', readUrl);
  }
}

class LocalFirstQuoteRepository implements QuoteRepository {
  LocalFirstQuoteRepository({
    required QuoteRepository remote,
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

  final QuoteRepository _remote;
  final ReplicaReader _reader;
  final OutboxSyncEngine? Function() _outbox;
  final DateTime Function() _clock;
  static const String _table = 'local_quotes';

  static bool _isUnreachable(Object error) =>
      error is SocketException ||
      error is http.ClientException ||
      error is TimeoutException ||
      error is HandshakeException;

  @override
  Future<List<QuoteRecord>> getQuotes({
    String search = '',
    String status = '',
    int? clientId,
  }) async {
    final local = await _reader.readAll<QuoteRecord>(
      _table,
      orderBy: 'datetime(updated_at) DESC, id DESC',
      fromJson: QuoteRecord.fromJson,
      overlaySort: (a, b) => b.updatedAt.compareTo(a.updatedAt),
    );
    if (local != null) {
      return local.where((q) {
        if (status.isNotEmpty && q.status.apiValue != status) return false;
        if (clientId != null && clientId > 0 && q.clientId != clientId) {
          return false;
        }
        final needle = search.trim().toLowerCase();
        if (needle.isNotEmpty) {
          return q.quoteNo.toLowerCase().contains(needle) ||
              q.clientName.toLowerCase().contains(needle) ||
              q.lines.any(
                (l) =>
                    l.title.toLowerCase().contains(needle) ||
                    l.cadFileName.toLowerCase().contains(needle),
              );
        }
        return true;
      }).toList(growable: false);
    }
    return _remote.getQuotes(search: search, status: status, clientId: clientId);
  }

  @override
  Future<QuoteRecord?> getQuote(int id) async {
    final local = await _reader.readOne<QuoteRecord>(
      _table,
      key: id,
      keyColumn: 'id',
      fromJson: QuoteRecord.fromJson,
    );
    if (local != null) return local;
    return _remote.getQuote(id);
  }

  Future<Map<String, dynamic>> _wireBody(
    QueuedSave q,
    QuoteSaveInput input,
  ) async {
    final wiredLines = <Map<String, dynamic>>[];
    for (var i = 0; i < input.lines.length; i++) {
      final line = input.lines[i].copyWith(seq: i + 1);
      final machineRef = await q.ref(line.machineId);
      final steps = <Map<String, dynamic>>[];
      for (var j = 0; j < line.routeSteps.length; j++) {
        final s = line.routeSteps[j];
        steps.add(<String, dynamic>{
          ...s.toJson(),
          'seq': j + 1,
          'machineId': await q.ref(s.machineId),
        });
      }
      final lineJson = line.toJson(machineIdRef: machineRef);
      lineJson['routeSteps'] = steps;
      wiredLines.add(lineJson);
    }
    return <String, dynamic>{
      'clientId': await q.ref(input.clientId),
      if (input.status != null) 'status': input.status!.apiValue,
      'validUntil': input.validUntil,
      'currency': input.currency,
      'notes': input.notes,
      'lines': wiredLines,
    };
  }

  static Map<String, dynamic> _rowFromInput(
    int id,
    QuoteSaveInput input,
    String stamp, {
    QuoteRecord? existing,
  }) => <String, dynamic>{
    'id': id,
    'quoteNo': existing?.quoteNo ?? 'QT-PENDING',
    'clientId': input.clientId,
    'clientName': input.clientName,
    'status': (input.status ?? existing?.status ?? QuoteStatus.draft).apiValue,
    'validUntil': input.validUntil,
    'currency': input.currency,
    'notes': input.notes,
    'convertedOrderNo': existing?.convertedOrderNo,
    'convertedAt': existing?.convertedAt,
    'totalAmount': input.totalAmount,
    'lineCount': input.lines.length,
    'lines': input.lines
        .asMap()
        .entries
        .map(
          (e) => e.value
              .copyWith(seq: e.key + 1, lineTotal: e.value.computedTotal)
              .toJson(),
        )
        .toList(growable: false),
    'createdAt': existing?.createdAt ?? stamp,
    'updatedAt': stamp,
  };

  @override
  Future<QuoteRecord> createQuote(QuoteSaveInput input) async {
    final engine = _outbox();
    if (engine == null) {
      return _remote.createQuote(input);
    }
    final q = QueuedSave(engine);
    final stamp = _clock().toUtc().toIso8601String();
    final body = await _wireBody(q, input);
    final saved = await q.save(
      table: _table,
      operationType: 'quotes.create',
      method: 'POST',
      endpoint: '/api/quotes',
      body: body,
      row: (tempId) => _rowFromInput(tempId, input, stamp),
      label: 'Quote for ${input.clientName}',
    );
    return QuoteRecord.fromJson(saved.row);
  }

  @override
  Future<QuoteRecord> updateQuote(int id, QuoteSaveInput input) async {
    final engine = _outbox();
    if (engine == null) {
      return _remote.updateQuote(id, input);
    }
    final q = QueuedSave(engine);
    final known = await q.keyOf(id);
    if (known != null && known < 0) {
      final existing = await getQuote(known);
      final stamp = _clock().toUtc().toIso8601String();
      final body = await _wireBody(q, input);
      final targetRef = await q.ref(known);
      final saved = await q.save(
        id: known,
        table: _table,
        operationType: 'quotes.save',
        method: 'PUT',
        endpoint: '/api/quotes/$targetRef',
        body: body,
        row: (tempId) => _rowFromInput(
          tempId,
          input,
          stamp,
          existing: existing,
        ),
        label: existing?.quoteNo ?? 'Quote $known',
      );
      return QuoteRecord.fromJson(saved.row);
    }

    // Server-backed edits run online cleanly, or fall back to outbox when offline.
    try {
      final updated = await _remote.updateQuote(known ?? id, input);
      _reader.wrote(_table);
      return updated;
    } catch (error) {
      if (!_isUnreachable(error)) rethrow;
    }

    final existing = await getQuote(known ?? id);
    final stamp = _clock().toUtc().toIso8601String();
    final body = await _wireBody(q, input);
    final targetId = known ?? id;
    final saved = await q.save(
      id: targetId,
      table: _table,
      operationType: 'quotes.save',
      method: 'PUT',
      endpoint: '/api/quotes/$targetId',
      body: body,
      row: (_) => _rowFromInput(targetId, input, stamp, existing: existing),
      label: existing?.quoteNo ?? 'Quote $targetId',
    );
    return QuoteRecord.fromJson(saved.row);
  }

  @override
  Future<QuoteRecord> updateStatus(int id, QuoteStatus status) async {
    final engine = _outbox();
    final q = engine == null ? null : QueuedSave(engine);
    final targetId = q == null ? id : (await q.keyOf(id)) ?? id;
    if (engine != null && q != null && targetId < 0) {
      final existing = await getQuote(targetId);
      final row = _overlayRow(existing, targetId, status: status);
      final targetRef = await q.ref(targetId);
      await engine.record(
        operationType: 'quotes.status',
        method: 'PATCH',
        endpoint: '/api/quotes/$targetRef/status',
        body: <String, dynamic>{'status': status.apiValue},
        preview: (_) => OutboxPreview.upsert(
          table: _table,
          key: targetId,
          row: row,
          label: 'Mark ${existing?.quoteNo ?? 'Quote'} ${status.label}',
        ),
      );
      return QuoteRecord.fromJson(row);
    }

    try {
      final updated = await _remote.updateStatus(targetId, status);
      _reader.wrote(_table);
      return updated;
    } catch (error) {
      if (engine == null || !_isUnreachable(error)) rethrow;
    }

    final existing = await getQuote(targetId);
    final row = _overlayRow(existing, targetId, status: status);
    await engine.record(
      operationType: 'quotes.status',
      method: 'PATCH',
      endpoint: '/api/quotes/$targetId/status',
      body: <String, dynamic>{'status': status.apiValue},
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: targetId,
        row: row,
        label: 'Mark ${existing?.quoteNo ?? 'Quote'} ${status.label}',
      ),
    );
    return QuoteRecord.fromJson(row);
  }

  @override
  Future<QuoteConvertResult> convertToOrder(
    int id, {
    String? orderNo,
    String? poNumber,
  }) async {
    final engine = _outbox();
    final targetId = engine == null ? id : (await QueuedSave(engine).keyOf(id)) ?? id;
    if (targetId < 0) {
      throw StateError(
        'This quote is still waiting to sync to the server. Try converting again in a moment.',
      );
    }
    final result = await _remote.convertToOrder(
      targetId,
      orderNo: orderNo,
      poNumber: poNumber,
    );
    _reader.wrote(_table);
    _reader.wrote('local_order_items');
    _reader.wrote('local_items');
    return result;
  }

  @override
  Future<void> deleteQuote(int id) async {
    final engine = _outbox();
    if (engine == null) {
      return _remote.deleteQuote(id);
    }
    final q = QueuedSave(engine);
    final known = await q.keyOf(id);
    final targetId = known ?? id;
    if (targetId < 0) {
      final createEntry = await engine.store.byTempId(targetId);
      if (createEntry != null &&
          ((createEntry.status == OutboxStatus.pending &&
                  createEntry.retryCount == 0) ||
              createEntry.status == OutboxStatus.conflict) &&
          !await engine.store.isNamed(createEntry.id)) {
        await engine.discard(createEntry.id);
        return;
      }
      final targetRef = await q.ref(targetId);
      await engine.record(
        operationType: 'quotes.delete',
        method: 'DELETE',
        endpoint: '/api/quotes/$targetRef',
        body: const <String, dynamic>{},
        preview: (_) => OutboxPreview.delete(
          table: _table,
          key: targetId,
          label: 'Delete quote #$targetId',
        ),
      );
      return;
    }
    try {
      await _remote.deleteQuote(targetId);
      _reader.wrote(_table);
      return;
    } catch (error) {
      if (!_isUnreachable(error)) rethrow;
    }
    await engine.record(
      operationType: 'quotes.delete',
      method: 'DELETE',
      endpoint: '/api/quotes/$targetId',
      body: const <String, dynamic>{},
      preview: (_) => OutboxPreview.delete(
        table: _table,
        key: targetId,
        label: 'Delete quote #$targetId',
      ),
    );
  }

  @override
  Future<String> uploadCadFile({
    required Uint8List bytes,
    required String fileName,
    required String contentType,
  }) async {
    final engine = _outbox();
    if (engine == null) {
      return _remote.uploadCadFile(
        bytes: bytes,
        fileName: fileName,
        contentType: contentType,
      );
    }
    final ref = await GenericUploadStep.queue(
      engine,
      bytes: bytes,
      fileName: fileName,
      contentType: contentType,
      label: 'CAD file',
      asObjectKey: true,
    );
    await FileCache.instance.put('cad:$ref', bytes);
    return ref;
  }

  @override
  Future<Uint8List?> fetchCadBytes({required String objectKey}) async {
    final trimmed = objectKey.trim();
    if (trimmed.isEmpty) return null;
    if (OutboxSyncEngine.isLocalFile(trimmed)) {
      final direct = await FileCache.instance.read('cad:$trimmed');
      if (direct != null && direct.isNotEmpty) return direct;
      final id = trimmed
          .replaceFirst('paper-file-key:', '')
          .replaceFirst('paper-file:', '');
      return FileCache.instance.read(OutboxSyncEngine.localFile(id));
    }
    return _remote.fetchCadBytes(objectKey: trimmed);
  }

  Map<String, dynamic> _overlayRow(
    QuoteRecord? existing,
    int id, {
    required QuoteStatus status,
  }) => <String, dynamic>{
    'id': id,
    'quoteNo': existing?.quoteNo ?? 'QT-PENDING',
    'clientId': existing?.clientId ?? 0,
    'clientName': existing?.clientName ?? '',
    'status': status.apiValue,
    'validUntil': existing?.validUntil,
    'currency': existing?.currency ?? 'INR',
    'notes': existing?.notes ?? '',
    'convertedOrderNo': existing?.convertedOrderNo,
    'convertedAt': existing?.convertedAt,
    'totalAmount': existing?.totalAmount ?? 0,
    'lineCount': existing?.lineCount ?? 0,
    'lines': existing?.lines.map((l) => l.toJson()).toList() ?? const [],
    'createdAt': existing?.createdAt ?? _clock().toUtc().toIso8601String(),
    'updatedAt': _clock().toUtc().toIso8601String(),
  };
}
