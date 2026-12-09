import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../media/file_cache.dart';
import 'outbox.dart';

/// A photo saved on this computer and sent by the queue
/// (Docs/architecture/18-local-first-writes.md): one queue entry whose body is
/// the upload intent and whose bytes (`photo`, and `thumb` for its small copy)
/// are kept with it. At send time this runs the steps a direct upload runs —
/// intent, the bytes to storage, complete — so the storage URL is always
/// fresh. Going again from the start is safe: the server knows a photo it
/// already holds by its fingerprint and answers with it.
abstract final class AssetUploadStep {
  static const String operationType = 'assets.upload';
  static const String endpoint = '/api/assets/upload-intent';

  /// What the queue's entry body holds: the intent as the server takes it.
  static Map<String, dynamic> body(Map<String, dynamic> intent) => {'intent': intent};

  static Future<http.Response> run(OutboxRun run) async {
    final body = run.body;
    final intentBody = body is Map ? body['intent'] : null;
    if (intentBody is! Map) return _refused('This upload has no details.');
    final photo = await run.file('photo');
    if (photo == null) {
      return _refused('The photo kept on this computer is missing.');
    }

    final asked = await run.send('POST', run.endpoint, intentBody);
    if (!_ok(asked)) return asked;
    final intent = _json(asked.body)['intent'];
    if (intent is! Map) return _again('The server did not say where to store the photo.');

    final existing = intent['asset'];
    if (intent['alreadyUploaded'] == true && existing is Map) {
      await _keep(existing, photo, await run.file('thumb'));
      // Stored already — on an earlier try whose answer was lost, or the same
      // picture again. As the shown photo, it becomes that.
      final shown = intentBody['isPrimary'] == true && intentBody['documentTitle'] == null;
      if (!shown) return _done(existing);
      final primary = await run.send('PATCH', '/api/assets/${existing['id']}/primary', null);
      if (!_ok(primary)) return primary;
      final asset = _json(primary.body)['asset'];
      return _done(asset is Map ? asset : existing);
    }

    final upload = intent['upload'];
    if (upload is! Map) return _again('The server did not say where to store the photo.');
    final stored = await run.upload(
      Uri.parse('${upload['uploadUrl'] ?? ''}'),
      _headers(upload['headers']),
      photo,
    );
    if (!_ok(stored)) return _again('Storage did not take the photo (${stored.statusCode}).');
    final thumbSlot = upload['thumbnail'];
    final thumb = await run.file('thumb');
    if (thumbSlot is Map && thumb != null) {
      final small = await run.upload(
        Uri.parse('${thumbSlot['uploadUrl'] ?? ''}'),
        _headers(thumbSlot['headers']),
        thumb,
      );
      if (!_ok(small)) return _again('Storage did not take the small copy (${small.statusCode}).');
    }

    final session = '${upload['uploadSessionId'] ?? ''}';
    final complete = await run.send(
      'POST',
      '/api/assets/upload-complete',
      {'uploadSessionId': upload['uploadSessionId'], 'objectKey': upload['objectKey']},
      key: '${run.entry.id}:$session',
    );
    // The session ran out (slow link) or is gone: start again.
    if (complete.statusCode == 404 || complete.statusCode == 410) {
      return _again('The upload ran out of time; it goes again.');
    }
    if (_ok(complete)) {
      final asset = _json(complete.body)['asset'];
      if (asset is Map) await _keep(asset, photo, thumb);
    }
    return complete;
  }

  /// What was sent stays on this computer under the asset's id: opened
  /// here, it is never downloaded back (FileCache).
  static Future<void> _keep(Map<dynamic, dynamic> asset, List<int> photo, List<int>? thumb) async {
    final id = OutboxSyncEngine.idIn(asset);
    if (id == null) return;
    await FileCache.instance.put(FileCache.assetKey(id), Uint8List.fromList(photo));
    if (thumb != null) {
      await FileCache.instance.put(FileCache.assetKey(id, thumb: true), Uint8List.fromList(thumb));
    }
  }

  static bool _ok(http.Response r) => r.statusCode >= 200 && r.statusCode < 300;

  static Map<String, dynamic> _json(String body) {
    try {
      final value = jsonDecode(body);
      return value is Map<String, dynamic> ? value : const {};
    } catch (_) {
      return const {};
    }
  }

  static Map<String, String> _headers(Object? raw) => {
    if (raw is Map)
      for (final e in raw.entries) '${e.key}': '${e.value}',
  };

  static http.Response _done(Map<dynamic, dynamic> asset) =>
      http.Response(jsonEncode({'success': true, 'asset': asset}), 200);

  /// Not this write's fault: the whole write goes again later.
  static http.Response _again(String why) =>
      http.Response(jsonEncode({'success': false, 'error': why}), 503);

  /// Cannot be sent as it is: a person decides.
  static http.Response _refused(String why) => http.Response(
    jsonEncode({'success': false, 'error': why, 'code': 'upload_unusable'}),
    422,
  );
}
