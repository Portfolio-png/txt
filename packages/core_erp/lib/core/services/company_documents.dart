import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../media/file_cache.dart';
import '../sync/outbox.dart';
import '../sync/outbox_session.dart';
import 'entity_photos.dart';
import 'socket_service.dart';

/// The largest document the server keeps (backend `MAX_DOCUMENT_BYTES`).
const int maxCompanyDocumentBytes = 25 * 1024 * 1024;

/// A file a company keeps under a name the user gave it — a GST certificate,
/// a drawing, a rate card. Any kind of file (backend uploaded_assets.document_title).
@immutable
class CompanyDocument {
  const CompanyDocument({
    required this.id,
    required this.title,
    required this.fileName,
    required this.contentType,
    required this.sizeBytes,
    required this.uploadedAt,
    this.readUrl,
    this.queueEntry,
    this.refused,
  });

  factory CompanyDocument.fromJson(Map<String, dynamic> json) => CompanyDocument(
    id: (json['id'] as num).toInt(),
    title: json['documentTitle'] as String? ?? '',
    fileName: json['fileName'] as String? ?? '',
    contentType: json['contentType'] as String? ?? '',
    sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
    uploadedAt:
        DateTime.tryParse(json['uploadedAt'] as String? ?? '')?.toLocal() ??
        DateTime.now(),
    readUrl: json['readUrl'] as String?,
  );

  final int id;
  final String title;
  final String fileName;
  final String contentType;
  final int sizeBytes;
  final DateTime uploadedAt;

  /// Good for a few minutes after the list was read; [CompanyDocumentRepository.readUrl]
  /// mints a fresh one to open it.
  final String? readUrl;

  /// Saved on this computer and waiting in the queue: the queue entry that
  /// carries it (Docs/architecture/18-local-first-writes.md). Its [id] is
  /// the temporary one until the server numbers it.
  final String? queueEntry;

  /// Why the server refused it, when it did.
  final String? refused;

  bool get isWaiting => queueEntry != null;

  Map<String, dynamic> toJson() => {
    'id': id,
    'documentTitle': title,
    'fileName': fileName,
    'contentType': contentType,
    'sizeBytes': sizeBytes,
    'uploadedAt': uploadedAt.toUtc().toIso8601String(),
  };

  bool get isImage => contentType.startsWith('image/');
  bool get isPdf => contentType == 'application/pdf';

  /// "PDF", "PNG", "XLSX" — from the file's own extension when it has one.
  String get kindLabel {
    final dot = fileName.lastIndexOf('.');
    if (dot > 0 && dot < fileName.length - 1) {
      return fileName.substring(dot + 1).toUpperCase();
    }
    if (isPdf) return 'PDF';
    final slash = contentType.indexOf('/');
    return slash >= 0 ? contentType.substring(slash + 1).toUpperCase() : 'File';
  }

  CompanyDocument renamed(String next) => CompanyDocument(
    id: id,
    title: next,
    fileName: fileName,
    contentType: contentType,
    sizeBytes: sizeBytes,
    uploadedAt: uploadedAt,
    readUrl: readUrl,
    queueEntry: queueEntry,
    refused: refused,
  );
}

/// A file picked for a company that is not saved yet. The editor uploads it
/// right after the company is created ([CompanyDocumentsProvider.uploadHeld]).
@immutable
class HeldCompanyDocument {
  const HeldCompanyDocument({
    required this.file,
    required this.title,
    required this.sizeBytes,
  });

  final XFile file;
  final String title;
  final int sizeBytes;
}

/// "820 KB", "3.4 MB".
String formatDocumentSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
  final mb = bytes / (1024 * 1024);
  return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
}

/// The server's documents of a client or a contractor. Stored through the
/// same asset routes as photos ([EntityPhotoRepository.store]).
class CompanyDocumentRepository {
  CompanyDocumentRepository({
    required this.baseUrl,
    http.Client? client,
    http.Client? uploadClient,
    this.useMockResponses = false,
    OutboxSyncEngine? Function()? outbox,
  }) : _client = client ?? http.Client(),
       _store = EntityPhotoRepository(
         baseUrl: baseUrl,
         client: client,
         uploadClient: uploadClient,
         outbox: outbox,
       );

  final String baseUrl;
  final bool useMockResponses;
  final http.Client _client;
  final EntityPhotoRepository _store;

  /// The asset store documents go through — and its queue, when there is
  /// one (demo mode has none).
  EntityPhotoRepository get assets => _store;
  bool get queues => !useMockResponses && _store.queue != null;

  final Map<String, List<CompanyDocument>> _mock = {};
  int _mockIds = 1;

  /// Newest first.
  Future<List<CompanyDocument>> list(String owner, String id) async {
    if (useMockResponses) return List.of(_mock['$owner:$id'] ?? const []);
    final payload = await _send(
      'GET',
      '/api/assets/documents?entityType=${Uri.encodeQueryComponent(owner)}'
          '&entityId=${Uri.encodeQueryComponent(id)}',
      null,
    );
    return [
      for (final row in payload['documents'] as List<dynamic>? ?? const [])
        if (row is Map<String, dynamic>) CompanyDocument.fromJson(row),
    ];
  }

  Future<CompanyDocument> upload(
    String owner,
    String id,
    XFile file,
    String title,
  ) async {
    if (useMockResponses) {
      final document = CompanyDocument(
        id: _mockIds++,
        title: title,
        fileName: file.name,
        contentType: file.mimeType ?? 'application/octet-stream',
        sizeBytes: await file.length(),
        uploadedAt: DateTime.now(),
      );
      (_mock['$owner:$id'] ??= []).insert(0, document);
      return document;
    }
    return CompanyDocument.fromJson(
      await _store.store(owner, id, file, documentTitle: title),
    );
  }

  Future<CompanyDocument> rename(int documentId, String title) async {
    if (useMockResponses) {
      for (final list in _mock.values) {
        final at = list.indexWhere((d) => d.id == documentId);
        if (at >= 0) return list[at] = list[at].renamed(title);
      }
      throw const CompanyDocumentException('Document not found.');
    }
    final payload = await _send('PATCH', '/api/assets/$documentId/title', {
      'title': title,
    });
    return CompanyDocument.fromJson(payload['document'] as Map<String, dynamic>);
  }

  Future<void> remove(int documentId) async {
    if (useMockResponses) {
      for (final list in _mock.values) {
        list.removeWhere((d) => d.id == documentId);
      }
      return;
    }
    await _send('DELETE', '/api/assets/$documentId', null);
  }

  /// A link to the file that works for a few minutes, without signing in —
  /// what a browser or a PDF viewer is handed.
  Future<String> readUrl(int documentId) async {
    if (useMockResponses) {
      throw const CompanyDocumentException('Demo documents cannot be opened.');
    }
    final payload = await _send('POST', '/api/assets/$documentId/read-url', const {});
    final url = payload['readUrl'] as String?;
    if (url == null || url.isEmpty) {
      throw const CompanyDocumentException('The document cannot be opened.');
    }
    return url;
  }

  Future<Map<String, dynamic>> _send(
    String method,
    String path,
    Map<String, dynamic>? body,
  ) async {
    final request = http.Request(method, Uri.parse('$baseUrl$path'))
      ..headers['Content-Type'] = 'application/json';
    if (body != null) request.body = jsonEncode(body);
    final response = await http.Response.fromStream(await _client.send(request));
    Map<String, dynamic> payload;
    try {
      payload = jsonDecode(response.body) as Map<String, dynamic>;
    } catch (_) {
      payload = const {};
    }
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] == false) {
      throw CompanyDocumentException(
        payload['error'] as String? ?? 'The server answered ${response.statusCode}.',
      );
    }
    return payload;
  }
}

class CompanyDocumentException implements Exception {
  const CompanyDocumentException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Every company's documents on screen, read once and kept current.
///
/// A box asks with [request] from build; a document stored anywhere else —
/// the phone, another desktop — arrives as the server's `asset_changed`,
/// which reads that company again.
class CompanyDocumentsProvider extends ChangeNotifier {
  CompanyDocumentsProvider({
    required CompanyDocumentRepository repository,
    bool listen = true,
    Stream<void>? queueChanges,
  }) : _repository = repository,
       _listening = listen {
    if (listen) {
      SocketService.instance.on('asset_changed', _onAssetChanged);
      SocketService.instance.on('realtime:reconnected', _onReconnected);
    }
    final changes = queueChanges ?? (listen ? OutboxSession.instance.changes : null);
    _queueSub = changes?.listen((_) => unawaited(reloadQueued()));
    if (changes != null) unawaited(reloadQueued());
  }

  StreamSubscription<void>? _queueSub;

  // ── Saved on this computer, waiting for the queue (doc 18) ──

  List<QueuedPhoto> _queued = const [];

  /// Renames and removals recorded here and not sent yet, by queue entry.
  final Map<String, ({String key, int id, String? title})> _changes = {};

  /// Re-reads the queue; a company whose document writes left it is read
  /// again from the server.
  Future<void> reloadQueued() async {
    if (!_repository.queues) return;
    final List<QueuedPhoto> now;
    try {
      now = await _repository.assets.queuedPhotos(documents: true);
    } catch (_) {
      return;
    }
    if (_disposed) return;
    final engine = _repository.assets.queue;
    final unsettledEntries = engine == null
        ? const <OutboxEntry>[]
        : await engine.store.unsettled();
    final unsettled = {for (final e in unsettledEntries) e.id};
    final beforeChangeKeys = {..._changes.keys};
    for (final e in unsettledEntries) {
      if (e.operationType != 'assets.rename' &&
          e.operationType != 'assets.delete') {
        continue;
      }
      final row = e.preview?['row'];
      if (row is! Map) continue;
      final owner = '${row['entityType'] ?? ''}';
      final rawEntityId = '${row['entityId'] ?? ''}';
      if (owner.isEmpty || rawEntityId.isEmpty) continue;
      final rawKey = e.previewKey ?? '';
      final assetId =
          (row['assetId'] as num?)?.toInt() ??
          int.tryParse(rawKey.replaceFirst('title:', ''));
      if (assetId == null) continue;
      final numericEntity = int.tryParse(rawEntityId);
      final entityId =
          numericEntity != null && numericEntity < 0
              ? '${(await engine!.store.byTempId(numericEntity))?.serverId ?? rawEntityId}'
              : rawEntityId;
      final title =
          e.operationType == 'assets.rename' ? row['title'] as String? : null;
      _changes[e.id] = (key: _key(owner, entityId), id: assetId, title: title);
    }
    final touched = <String>{
      for (final q in _queued)
        if (!now.any((n) => n.entryId == q.entryId)) _key(q.owner, q.id),
    };
    for (final entry in _changes.entries.toList()) {
      if (unsettled.contains(entry.key)) continue;
      _changes.remove(entry.key);
      touched.add(entry.value.key);
    }
    _queued = now;
    if (beforeChangeKeys.length == _changes.length &&
        beforeChangeKeys.containsAll(_changes.keys) &&
        touched.isEmpty &&
        now.isEmpty &&
        _queued.isEmpty) {
      return;
    }
    for (final key in touched) {
      final cut = key.indexOf(':');
      unawaited(refresh(key.substring(0, cut), key.substring(cut + 1)));
    }
    notifyListeners();
  }

  final CompanyDocumentRepository _repository;
  final bool _listening;
  final Map<String, List<CompanyDocument>> _documents = {};
  final Set<String> _loading = {};
  final Set<String> _busy = {};
  final Map<String, String> _errors = {};
  bool _disposed = false;

  CompanyDocumentRepository get repository => _repository;

  static String _key(String owner, String id) => '$owner:$id';

  /// Null until read. Documents saved on this computer and not sent yet come
  /// first, marked; renames and removals waiting in the queue are shown done.
  List<CompanyDocument>? documentsOf(String owner, String id) {
    final key = _key(owner, id);
    final read = _documents[key];
    final waiting = [
      for (final q in _queued.reversed)
        if (q.owner == owner && q.id == id)
          CompanyDocument(
            id: q.tempId,
            title: q.documentTitle ?? '',
            fileName: q.fileName ?? '',
            contentType: q.contentType ?? '',
            sizeBytes: q.sizeBytes ?? 0,
            uploadedAt: q.createdAt?.toLocal() ?? DateTime.now(),
            queueEntry: q.entryId,
            refused: q.refused,
          ),
    ];
    if (read == null && waiting.isEmpty) return null;
    final changes = [for (final c in _changes.values) if (c.key == key) c];
    final removed = {for (final c in changes) if (c.title == null) c.id};
    final titles = {for (final c in changes) if (c.title != null) c.id: c.title!};
    return [
      for (final d in [...waiting, ...?read])
        if (!removed.contains(d.id))
          titles[d.id] == null ? d : d.renamed(titles[d.id]!),
    ];
  }

  /// Why the last read failed, if it did.
  String? errorOf(String owner, String id) => _errors[_key(owner, id)];

  /// True while a file is going up or a document is being changed.
  bool isBusy(String owner, String id) => _busy.contains(_key(owner, id));

  /// Reads [owner] [id]'s documents unless they are known. Cheap: call it
  /// from build.
  void request(String owner, String id) {
    final key = _key(owner, id);
    if (_documents.containsKey(key) || _loading.contains(key)) return;
    scheduleMicrotask(() async {
      // At once from what this computer last read; the server after.
      final kept = await FileCache.instance.readJson('documents:$key');
      if (!_disposed && kept is List && !_documents.containsKey(key)) {
        _documents[key] = [
          for (final row in kept)
            if (row is Map<String, dynamic>) CompanyDocument.fromJson(row),
        ];
        notifyListeners();
      }
      await refresh(owner, id);
    });
  }

  Future<void> refresh(String owner, String id) async {
    final key = _key(owner, id);
    if (_loading.contains(key)) return;
    _loading.add(key);
    try {
      final documents = await _repository.list(owner, id);
      if (_disposed) return;
      _documents[key] = documents;
      _errors.remove(key);
      unawaited(FileCache.instance.putJson(
        'documents:$key',
        [for (final d in documents) d.toJson()],
      ));
    } catch (error) {
      if (_disposed) return;
      _errors[key] = '$error';
      _documents[key] ??= const [];
    } finally {
      _loading.remove(key);
      if (!_disposed) notifyListeners();
    }
  }

  void _onAssetChanged(dynamic data) {
    if (data is! Map) return;
    final owner = '${data['entityType'] ?? ''}';
    final id = '${data['entityId'] ?? ''}';
    if (_documents.containsKey(_key(owner, id))) unawaited(refresh(owner, id));
  }

  void _onReconnected(dynamic _) {
    for (final key in _documents.keys.toList()) {
      final cut = key.indexOf(':');
      unawaited(refresh(key.substring(0, cut), key.substring(cut + 1)));
    }
  }

  /// Files [file] under [title]. Answers why not, or null when it landed.
  Future<String?> upload(String owner, String id, XFile file, String title) =>
      _change(owner, id, () async {
        // Saved on this computer and listed at once; the queue sends it.
        if (_repository.queues) {
          final waiting = await _repository.assets.queueUpload(
            owner,
            id,
            file,
            documentTitle: title,
          );
          if (waiting != null) {
            await reloadQueued();
            return;
          }
        }
        final document = await _repository.upload(owner, id, file, title);
        final key = _key(owner, id);
        final current = _documents[key] ?? const [];
        _documents[key] = [
          document,
          for (final d in current)
            if (d.id != document.id) d,
        ];
      });

  /// Uploads what was held while [owner] [id] did not exist yet. Answers one
  /// line per file that did not make it; empty when all landed.
  Future<List<String>> uploadHeld(
    String owner,
    String id,
    List<HeldCompanyDocument> held,
  ) async {
    final failures = <String>[];
    for (final document in held) {
      final failed = await upload(owner, id, document.file, document.title);
      if (failed != null) failures.add('"${document.title}": $failed');
    }
    return failures;
  }

  Future<String?> rename(String owner, String id, CompanyDocument document, String title) =>
      _change(owner, id, () async {
        if (_repository.queues) {
          final entry = await _repository.assets.queueRename(owner, id, document.id, title);
          if (entry != null) {
            _changes[entry] = (key: _key(owner, id), id: document.id, title: title);
            return;
          }
        }
        final next = await _repository.rename(document.id, title);
        final key = _key(owner, id);
        _documents[key] = [
          for (final d in _documents[key] ?? const <CompanyDocument>[])
            d.id == document.id ? d.renamed(next.title) : d,
        ];
      });

  Future<String?> remove(String owner, String id, CompanyDocument document) =>
      _change(owner, id, () async {
        if (_repository.queues) {
          final entry = await _repository.assets.queueRemove(owner, id, document.id);
          if (entry != null) {
            _changes[entry] = (key: _key(owner, id), id: document.id, title: null);
            return;
          }
        }
        await _repository.remove(document.id);
        final key = _key(owner, id);
        _documents[key] = [
          for (final d in _documents[key] ?? const <CompanyDocument>[])
            if (d.id != document.id) d,
        ];
      });

  Future<String?> _change(String owner, String id, Future<void> Function() call) async {
    final key = _key(owner, id);
    _busy.add(key);
    notifyListeners();
    try {
      await call();
      return null;
    } catch (error) {
      return '$error';
    } finally {
      _busy.remove(key);
      if (!_disposed) notifyListeners();
    }
  }

  /// [document]'s bytes, from this computer when kept here (one saved here
  /// and not sent, or one opened before) — else downloaded once and kept.
  /// Null when it cannot be had (offline, never opened here).
  Future<Uint8List?> bytesOf(CompanyDocument document) async {
    final entry = document.queueEntry;
    if (entry != null) return _repository.assets.queuedFile(entry);
    final key = FileCache.assetKey(document.id);
    final kept = await FileCache.instance.read(key);
    if (kept != null) return kept;
    final url = await _repository.readUrl(document.id);
    return FileCache.instance.fetch(key, url);
  }

  @override
  void dispose() {
    _disposed = true;
    _queueSub?.cancel();
    if (_listening) {
      SocketService.instance.off('asset_changed', _onAssetChanged);
      SocketService.instance.off('realtime:reconnected', _onReconnected);
    }
    super.dispose();
  }
}
