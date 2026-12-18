import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../media/file_cache.dart';
import 'outbox.dart';
import 'upload_progress.dart';

/// A file saved inside a record (a company's logo, a contact photo) picked on
/// this computer and sent by the queue (Docs/architecture/18-local-first-writes.md,
/// Files). The record's field carries [OutboxSyncEngine.localFile] until then
/// and is drawn from this computer's copy; the record's own save, recorded
/// after this entry, goes out with the file's link in its place.
///
/// At send time: ask the server where to store it (`/api/upload/generic`),
/// PUT the bytes there, answer `{url}` — the link that never expires. Going
/// again from the start is safe: each try gets a fresh place, and the record
/// names only the one that worked.
abstract final class GenericUploadStep {
  static const String operationType = 'uploads.generic';
  static const String endpoint = '/api/upload/generic';

  /// Which table the sync pill and the Action Center name it under.
  static const String queuedTable = 'uploaded_files';

  /// Saves [bytes] here and queues them; answers what the record's field
  /// carries meanwhile.
  static Future<String> queue(
    OutboxSyncEngine engine, {
    required Uint8List bytes,
    required String fileName,
    required String contentType,
    String label = 'Picture',
    bool asObjectKey = false,
  }) async {
    final entry = await engine.record(
      operationType: operationType,
      method: 'POST',
      endpoint: endpoint,
      body: <String, dynamic>{
        'fileName': fileName,
        'contentType': contentType,
        'sizeBytes': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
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
    // A bar on the file follows it from here (upload_progress.dart).
    UploadProgress.instance.queued(entry.id, bytes.length);
    final local = OutboxSyncEngine.localFile(entry.id);
    // Drawn at once, and after a restart, from this computer.
    await FileCache.instance.put(local, bytes);
    return asObjectKey ? OutboxSyncEngine.localFileKey(entry.id) : local;
  }

  /// For a save that goes straight to the server (the copy not ready): a
  /// file still waiting here would reach it as its placeholder text, so the
  /// save is refused instead, saying why.
  static void refuseWaitingFiles(Iterable<String?> fields) {
    if (fields.any((f) => f != null && OutboxSyncEngine.isLocalFile(f))) {
      throw StateError(
        'A picture picked here is still being saved on this computer — '
        'save again in a moment.',
      );
    }
  }

  static Future<http.Response> run(OutboxRun run) async {
    final body = run.body;
    if (body is! Map) return _refused('This upload has no details.');
    final bytes = await run.file('file');
    if (bytes == null) {
      return _refused('The file kept on this computer is missing.');
    }

    final asked = await run.send('POST', run.endpoint, body);
    if (asked.statusCode < 200 || asked.statusCode >= 300) return asked;
    final answer = _json(asked.body);
    final intent = answer['intent'];
    final upload = intent is Map ? intent['upload'] : null;
    if (upload is! Map || '${upload['uploadUrl'] ?? ''}'.isEmpty) {
      return _again('The server did not say where to store the file.');
    }
    final link =
        upload['viewUrl'] as String? ??
        intent['readUrl'] as String? ??
        upload['readUrl'] as String?;
    if (link == null || link.isEmpty) {
      return _again('The server did not give the file a link.');
    }

    final stored = await run.upload(
      Uri.parse('${upload['uploadUrl']}'),
      {
        if (upload['headers'] is Map)
          for (final e in (upload['headers'] as Map).entries) '${e.key}': '${e.value}',
      },
      bytes,
    );
    if (stored.statusCode < 200 || stored.statusCode >= 300) {
      return _again('Storage did not take the file (${stored.statusCode}).');
    }
    // Opened here, it is never downloaded back.
    await FileCache.instance.put(FileCache.keyOfUrl(link), bytes);
    return http.Response(
      jsonEncode({'success': true, 'url': link, 'objectKey': upload['objectKey']}),
      200,
    );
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
