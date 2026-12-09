import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'outbox.dart';

/// A customer purchase-order file saved on this computer and sent by the queue
/// (Docs/architecture/18-local-first-writes.md, Files).
///
/// The queue entry receives a negative temporary document id that can be passed
/// into [OrderRepository.createOrder], [OrderRepository.updateOrder], or
/// [OrderRepository.linkPoDocuments] immediately via `{ref:}` placeholders.
/// At send time this runner requests a fresh upload intent, PUTs the bytes to
/// storage if not already uploaded by hash, and completes the upload session,
/// answering with `{document: {id, ...}}` so dependent order writes receive the
/// real server document id.
abstract final class PoUploadStep {
  static const String operationType = 'orders.poUpload';
  static const String endpoint = '/api/order-po-uploads/intent';
  static const String queuedTable = 'uploaded_files';

  /// Records [bytes] in the queue and returns a temporary negative document id.
  static Future<int> queue(
    OutboxSyncEngine engine, {
    required Uint8List bytes,
    required String fileName,
    required String contentType,
    String? fileSha256,
    String label = 'PO document',
  }) async {
    final digest = fileSha256 ?? sha256.convert(bytes).toString();
    final entry = await engine.record(
      operationType: operationType,
      method: 'POST',
      endpoint: endpoint,
      body: <String, dynamic>{
        'uploadType': 'ORDER_PO',
        'fileName': fileName,
        'contentType': contentType,
        'sizeBytes': bytes.length,
        'sha256': digest,
      },
      files: {'file': bytes},
      preview: (tempId) => OutboxPreview.upsert(
        table: queuedTable,
        key: tempId,
        row: <String, dynamic>{'id': tempId, 'fileName': fileName},
        label: '$label $fileName',
        answerIsRecord: false,
      ),
    );
    return entry.tempId;
  }

  /// For an order write going straight to the server (no active queue): a PO
  /// document still waiting with a negative local id cannot be sent raw.
  static void refuseWaitingDocuments(Iterable<int> documentIds) {
    if (documentIds.any((id) => id < 0)) {
      throw StateError(
        'A PO document picked here is still being saved on this computer — '
        'save again in a moment.',
      );
    }
  }

  static Future<http.Response> run(OutboxRun run) async {
    final body = run.body;
    if (body is! Map) return _refused('This PO upload has no details.');
    final bytes = await run.file('file');
    if (bytes == null) {
      return _refused('The PO document kept on this computer is missing.');
    }

    final asked = await run.send('POST', run.endpoint, body);
    if (asked.statusCode < 200 || asked.statusCode >= 300) return asked;
    final intent = _json(asked.body)['intent'];
    if (intent is! Map) {
      return _again('The server did not say where to store the PO document.');
    }

    final existing = intent['document'];
    if (intent['alreadyUploaded'] == true && existing is Map) {
      return http.Response(
        jsonEncode({'success': true, 'document': existing}),
        200,
      );
    }

    final upload = intent['upload'];
    if (upload is! Map || '${upload['uploadUrl'] ?? ''}'.isEmpty) {
      return _again('The server did not say where to store the PO document.');
    }
    final stored = await run.upload(
      Uri.parse('${upload['uploadUrl']}'),
      {
        if (upload['headers'] is Map)
          for (final e in (upload['headers'] as Map).entries)
            '${e.key}': '${e.value}',
      },
      bytes,
    );
    if (stored.statusCode < 200 || stored.statusCode >= 300) {
      return _again(
        'Storage did not take the PO document (${stored.statusCode}).',
      );
    }

    final session = '${upload['uploadSessionId'] ?? ''}';
    final complete = await run.send(
      'POST',
      '/api/order-po-uploads/complete',
      <String, dynamic>{
        'uploadSessionId': upload['uploadSessionId'],
        'objectKey': upload['objectKey'],
      },
      key: '${run.entry.id}:$session',
    );
    if (complete.statusCode == 404 || complete.statusCode == 410) {
      return _again('The upload ran out of time; it goes again.');
    }
    return complete;
  }

  static Map<String, dynamic> _json(String body) {
    try {
      final value = jsonDecode(body);
      return value is Map<String, dynamic> ? value : const {};
    } catch (_) {
      return const {};
    }
  }

  static http.Response _again(String why) =>
      http.Response(jsonEncode({'success': false, 'error': why}), 503);

  static http.Response _refused(String why) => http.Response(
    jsonEncode({'success': false, 'error': why, 'code': 'upload_unusable'}),
    422,
  );
}
