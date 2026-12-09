import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:mime/mime.dart';

import '../media/file_cache.dart';
import '../sync/asset_upload_step.dart';
import '../sync/outbox.dart';
import '../sync/outbox_session.dart';
import '../sync/queued_save.dart';
import 'photo_shrink.dart';
import 'socket_service.dart';

/// What a photo can belong to. The server's `uploaded_assets.entity_type`.
abstract final class PhotoOwner {
  static const item = 'item';
  static const die = 'die';
  static const machine = 'machine';
  static const client = 'client';
  static const person = 'party_contact';

  /// A client's contractor. It keeps documents, not a photo slot of its own.
  static const subContractor = 'sub_contractor';

  static String uploadTypeOf(String owner) => switch (owner) {
    item => 'ITEM_IMAGE',
    die => 'DIE_IMAGE',
    machine => 'MACHINE_IMAGE',
    _ => 'PARTY_IMAGE',
  };
}

/// A record's photo: the asset, and a signed URL that is good for a few
/// minutes. The URL is minted on every read rather than stored on the record —
/// a stored presigned URL is what made the old photo fields go blank in days.
@immutable
class EntityPhoto {
  const EntityPhoto({
    required this.assetId,
    required this.url,
    required this.fetchedAt,
    this.thumbUrl,
    this.count = 1,
  });

  final int assetId;
  final String url;
  final DateTime fetchedAt;

  /// The small copy, for a slot in a list. Null for a photo stored before
  /// thumbnails: [url] is shown instead.
  final String? thumbUrl;

  /// How many photos the record keeps — a part keeps several views.
  final int count;

  /// What a small slot shows.
  String get smallUrl => thumbUrl ?? url;
}

/// One of a part's photos, as the gallery shows it. The links are permanent
/// (each leads to a fresh signed URL), so a picture fetched once is kept by
/// the image cache however often the gallery opens.
@immutable
class PartPhoto {
  const PartPhoto({
    required this.id,
    required this.thumbUrl,
    required this.viewUrl,
    this.isPrimary = false,
    this.position,
    this.width,
    this.height,
  });

  factory PartPhoto.fromJson(Map<String, dynamic> json) => PartPhoto(
    id: (json['id'] as num).toInt(),
    thumbUrl: json['thumbUrl'] as String? ?? json['viewUrl'] as String? ?? '',
    viewUrl: json['viewUrl'] as String? ?? '',
    isPrimary: json['isPrimary'] == true,
    position: (json['position'] as num?)?.toInt(),
    width: (json['width'] as num?)?.toInt(),
    height: (json['height'] as num?)?.toInt(),
  );

  final int id;
  final String thumbUrl;
  final String viewUrl;
  final bool isPrimary;
  final int? position;
  final int? width;
  final int? height;

  Map<String, dynamic> toJson() => {
    'id': id,
    'thumbUrl': thumbUrl,
    'viewUrl': viewUrl,
    'isPrimary': isPrimary,
    'position': ?position,
    'width': ?width,
    'height': ?height,
  };

  PartPhoto copyWith({bool? isPrimary, int? position}) => PartPhoto(
    id: id,
    thumbUrl: thumbUrl,
    viewUrl: viewUrl,
    isPrimary: isPrimary ?? this.isPrimary,
    position: position ?? this.position,
    width: width,
    height: height,
  );
}

/// How many photos a part keeps. The server holds the same line.
const int maxPartPhotos = 5;

/// The server's asset store, for photos of parts, dies, machines, companies
/// and people.
class EntityPhotoRepository {
  EntityPhotoRepository({
    required this.baseUrl,
    http.Client? client,
    http.Client? uploadClient,
    this.useMockResponses = false,
    OutboxSyncEngine? Function()? outbox,
  }) : _client = client ?? http.Client(),
       _uploadClient = uploadClient ?? http.Client(),
       _outbox = outbox ?? (() => OutboxSession.instance.engine);

  final String baseUrl;
  final bool useMockResponses;

  /// The queue photos go out by (Docs/architecture/18-local-first-writes.md);
  /// none (demo mode, the phone before sign-in, tests) — they go straight to
  /// the server and the click waits.
  final OutboxSyncEngine? Function() _outbox;

  /// The queue, when photos go out by it.
  OutboxSyncEngine? get queue => useMockResponses ? null : _outbox();

  /// Signed in: talks to the API.
  final http.Client _client;

  /// Not signed in: the PUT goes to a presigned URL, and a bearer token on it
  /// would break an S3 signature.
  final http.Client _uploadClient;

  final Map<String, ({int assetId, String url})> _mock = {};
  int _mockIds = 1;

  /// Demo mode's photos of each part, in order.
  final Map<String, List<PartPhoto>> _mockGallery = {};

  /// Demo mode's picture, for every upload in the app.
  static const _mockUrl =
      'https://images.unsplash.com/photo-1550439062-609e1531270e?auto=format&fit=crop&q=80';

  /// The primary photo of each of [ids], by id. Ids without one are absent.
  Future<Map<String, EntityPhoto>> primaryPhotos(
    String owner,
    List<String> ids,
  ) async {
    final now = DateTime.now();
    if (useMockResponses) {
      return {
        for (final id in ids)
          if (_mock['$owner:$id'] case final found?)
            id: EntityPhoto(
              assetId: found.assetId,
              url: found.url,
              fetchedAt: now,
            ),
      };
    }
    final payload = await _post('/api/assets/primary', {
      'entityType': owner,
      'entityIds': [for (final id in ids) int.tryParse(id) ?? id],
    });
    final photos = payload['photos'] as Map<String, dynamic>? ?? const {};
    return {
      for (final entry in photos.entries)
        if (entry.value is Map<String, dynamic> &&
            (entry.value['readUrl'] as String?)?.isNotEmpty == true)
          entry.key: EntityPhoto(
            assetId: (entry.value['assetId'] as num).toInt(),
            url: entry.value['readUrl'] as String,
            thumbUrl: entry.value['thumbReadUrl'] as String?,
            count: (entry.value['count'] as num?)?.toInt() ?? 1,
            fetchedAt: now,
          ),
    };
  }

  /// The records with a gallery of photos: a part's views, and a die's
  /// (2026-11-24). Others keep one shown photo.
  static bool keepsGallery(String owner) =>
      owner == PhotoOwner.item || owner == PhotoOwner.die || owner == PhotoOwner.machine;

  static String _galleryPath(String owner, String id) => switch (owner) {
    PhotoOwner.die => '/api/dies/$id/photos',
    PhotoOwner.machine => '/api/machines/$id/photos',
    _ => '/api/items/$id/photos',
  };

  /// The mock's gallery key: a part's by its id alone, as it always was.
  static String _galleryKey(String owner, String id) =>
      owner == PhotoOwner.item ? id : '$owner:$id';

  /// [itemId]'s photos (a part's, or [owner]'s), first to last — one request
  /// for the whole gallery.
  Future<List<PartPhoto>> partPhotos(String itemId, {String owner = PhotoOwner.item}) async {
    if (useMockResponses) return List.of(_mockGallery[_galleryKey(owner, itemId)] ?? const []);
    final payload = await _send('GET', _galleryPath(owner, itemId), null);
    return [
      for (final row in payload['photos'] as List<dynamic>? ?? const [])
        if (row is Map<String, dynamic>) PartPhoto.fromJson(row),
    ];
  }

  /// The gallery's Save: the photos in [order], [primaryId] the main one.
  /// Answers the photos as the server now keeps them.
  Future<List<PartPhoto>> arrangePartPhotos(
    String itemId, {
    required List<int> order,
    int? primaryId,
    String owner = PhotoOwner.item,
  }) async {
    if (useMockResponses) {
      final photos = _mockGallery[_galleryKey(owner, itemId)] ?? const <PartPhoto>[];
      final byId = {for (final photo in photos) photo.id: photo};
      final ids = [...order, ...photos.map((p) => p.id).where((id) => !order.contains(id))];
      final primary = primaryId ?? photos.where((p) => p.isPrimary).firstOrNull?.id;
      final arranged = [
        for (final (index, id) in ids.indexed)
          if (byId[id] case final photo?)
            photo.copyWith(position: index + 1, isPrimary: id == primary),
      ];
      _mockGallery[_galleryKey(owner, itemId)] = arranged;
      if (arranged.where((p) => p.isPrimary).firstOrNull case final main?) {
        _mock['$owner:$itemId'] = (assetId: main.id, url: _mockUrl);
      }
      return List.of(arranged);
    }
    final payload = await _send('PUT', _galleryPath(owner, itemId), {
      'order': order,
      'primaryId': ?primaryId,
    });
    return [
      for (final row in payload['photos'] as List<dynamic>? ?? const [])
        if (row is Map<String, dynamic>) PartPhoto.fromJson(row),
    ];
  }

  /// The documents stored in demo mode, oldest first.
  @visibleForTesting
  final List<({String owner, String id, String title, int assetId})> mockDocuments = [];

  /// Stores [file] as [owner] [id]'s photo — the shown one, unless
  /// [isPrimary] is false (one more of a part's views).
  Future<EntityPhoto> upload(
    String owner,
    String id,
    XFile file, {
    bool isPrimary = true,
  }) async => _photoFrom(await store(owner, id, file, isPrimary: isPrimary));

  /// Stores [file] on [owner] [id] and answers the server's asset. Without
  /// [documentTitle] it is one of the record's photos — shrunk first, and
  /// sent with a thumbnail — and the shown one when [isPrimary]; with one it
  /// is a document of the company under that name — any kind of file, sent
  /// as it is, and never its picture.
  Future<Map<String, dynamic>> store(
    String owner,
    String id,
    XFile file, {
    String? documentTitle,
    bool isPrimary = true,
  }) async {
    final isDocument = documentTitle != null;
    if (useMockResponses) {
      final assetId = _mockIds++;
      if (isDocument) {
        mockDocuments.add((owner: owner, id: id, title: documentTitle, assetId: assetId));
        return {'id': assetId, 'documentTitle': documentTitle, 'fileName': file.name};
      }
      if (keepsGallery(owner)) {
        final gallery = _mockGallery[_galleryKey(owner, id)] ??= [];
        if (gallery.length >= maxPartPhotos) {
          throw EntityPhotoException(
            '${switch (owner) { PhotoOwner.die => 'A die', PhotoOwner.machine => 'A machine', _ => 'A part' }} keeps up to $maxPartPhotos photos — remove one first.',
            code: 'photo_limit',
          );
        }
        final main = isPrimary || gallery.isEmpty;
        if (main) {
          for (final (index, photo) in gallery.indexed) {
            gallery[index] = photo.copyWith(isPrimary: false);
          }
        }
        gallery.add(PartPhoto(
          id: assetId,
          thumbUrl: _mockUrl,
          viewUrl: _mockUrl,
          isPrimary: main,
          position: gallery.length + 1,
        ));
        if (!main) return {'id': assetId, 'readUrl': _mockUrl};
      }
      _mock['$owner:$id'] = (assetId: assetId, url: _mockUrl);
      return {'id': assetId, 'readUrl': _mockUrl};
    }
    final prepared = await _prepare(owner, id, file, documentTitle: documentTitle, isPrimary: isPrimary);
    final bytes = prepared.photo;
    final shrunk = prepared.thumb;
    final intent = await _post('/api/assets/upload-intent', prepared.intent);
    final body = intent['intent'] as Map<String, dynamic>? ?? const {};
    final existing = body['asset'] as Map<String, dynamic>?;
    if (body['alreadyUploaded'] == true && existing != null) {
      // The same document under the same name is the one already there; the
      // same picture as one more view is the view already there.
      if (isDocument || !isPrimary) return existing;
      // The same picture again: make it the shown one.
      final id = (existing['id'] as num).toInt();
      final primary = await _send('PATCH', '/api/assets/$id/primary', null);
      return primary['asset'] as Map<String, dynamic>? ?? existing;
    }
    final upload = body['upload'] as Map<String, dynamic>? ?? const {};
    final headers = {
      for (final entry
          in (upload['headers'] as Map<String, dynamic>? ?? const {}).entries)
        entry.key: '${entry.value}',
    };
    final put = await _uploadClient.put(
      Uri.parse(upload['uploadUrl'] as String? ?? ''),
      headers: headers,
      body: bytes,
    );
    if (put.statusCode < 200 || put.statusCode >= 300) {
      throw EntityPhotoException(_reason(put.body) ?? 'The upload was refused.');
    }
    final thumbSlot = upload['thumbnail'] as Map<String, dynamic>?;
    if (shrunk != null && thumbSlot != null) {
      final thumbPut = await _uploadClient.put(
        Uri.parse(thumbSlot['uploadUrl'] as String? ?? ''),
        headers: {
          for (final entry
              in (thumbSlot['headers'] as Map<String, dynamic>? ?? const {}).entries)
            entry.key: '${entry.value}',
        },
        body: shrunk,
      );
      if (thumbPut.statusCode < 200 || thumbPut.statusCode >= 300) {
        throw EntityPhotoException(_reason(thumbPut.body) ?? 'The thumbnail was refused.');
      }
    }
    final done = await _post('/api/assets/upload-complete', {
      'uploadSessionId': upload['uploadSessionId'],
      'objectKey': upload['objectKey'],
    });
    return done['asset'] as Map<String, dynamic>? ?? const {};
  }

  /// [file] as it is stored: a photo shrunk to what a screen needs with its
  /// small copy, a document as it is — and the intent the server is asked.
  Future<({Map<String, dynamic> intent, Uint8List photo, Uint8List? thumb})> _prepare(
    String owner,
    String id,
    XFile file, {
    String? documentTitle,
    bool isPrimary = true,
  }) async {
    final isDocument = documentTitle != null;
    var bytes = await file.readAsBytes();
    var contentType =
        lookupMimeType(file.name, headerBytes: bytes.take(24).toList()) ??
        'application/octet-stream';
    // A photo is shrunk to what a screen needs, with a small copy for lists:
    // a few hundred KB stored and sent instead of a phone's 3–8 MB.
    final shrunk = isDocument ? null : await shrinkPhoto(bytes, contentType: contentType);
    if (shrunk != null) {
      bytes = shrunk.photo;
      contentType = shrunk.contentType;
    }
    // Named for what it is, with an extension: a file handed over without a
    // name became a stored object nothing could tell was a picture.
    final named = file.name.trim();
    final extension =
        extensionFromMime(contentType) ?? (isDocument ? 'bin' : 'png');
    final stem = named.contains('.') ? named.substring(0, named.lastIndexOf('.')) : named;
    final fileName = named.isEmpty
        ? '${isDocument ? 'document' : 'photo'}.$extension'
        // A shrunk photo is a JPEG whatever it came as.
        : shrunk != null
        ? '${stem.isEmpty ? 'photo' : stem}.jpg'
        : (named.contains('.') ? named : '$named.$extension');
    return (
      intent: <String, dynamic>{
        'uploadType': isDocument ? 'PARTY_DOCUMENT' : PhotoOwner.uploadTypeOf(owner),
        'entityType': owner,
        'entityId': int.tryParse(id) ?? id,
        'fileName': fileName,
        'contentType': contentType,
        'sizeBytes': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
        if (isDocument)
          'documentTitle': documentTitle
        else
          'isPrimary': isPrimary,
        if (shrunk != null) ...{
          'thumbnail': {
            'sizeBytes': shrunk.thumb.length,
            'sha256': sha256.convert(shrunk.thumb).toString(),
          },
          'width': shrunk.width,
          'height': shrunk.height,
        },
      },
      photo: bytes,
      thumb: shrunk?.thumb,
    );
  }

  /// The replica-less table queued photo writes show on: the sync pill and
  /// the Action Center's Not saved list name them; no screen reads it.
  static const String queuedTable = 'uploaded_assets';

  static String _photoLabel(String owner) => switch (owner) {
    PhotoOwner.item => 'Part photo',
    PhotoOwner.die => 'Die photo',
    PhotoOwner.machine => 'Machine photo',
    PhotoOwner.client => 'Company logo',
    PhotoOwner.person => 'Person photo',
    _ => 'Photo',
  };

  /// [id] of a record as a request names it: a record saved here and not
  /// numbered yet goes by `{ref:}` until the server numbers it.
  Future<Object?> _ref(OutboxSyncEngine engine, String id) =>
      QueuedSave(engine).ref(int.tryParse(id) ?? id);

  /// Saves [file] as [owner] [id]'s photo on this computer; the queue sends
  /// it (Docs/architecture/18-local-first-writes.md). Null when there is no
  /// queue: then [store] sends it and the click waits.
  Future<QueuedPhoto?> queueUpload(
    String owner,
    String id,
    XFile file, {
    bool isPrimary = true,
    String? documentTitle,
  }) async {
    final engine = queue;
    if (engine == null) return null;
    final prepared = await _prepare(
      owner,
      id,
      file,
      isPrimary: isPrimary,
      documentTitle: documentTitle,
    );
    final intent = <String, dynamic>{
      ...prepared.intent,
      'entityId': await _ref(engine, id),
    };
    final small = prepared.thumb;
    final entry = await engine.record(
      operationType: AssetUploadStep.operationType,
      method: 'POST',
      endpoint: AssetUploadStep.endpoint,
      body: AssetUploadStep.body(intent),
      files: {'photo': prepared.photo, 'thumb': ?small},
      preview: (tempId) => OutboxPreview.upsert(
        table: queuedTable,
        key: tempId,
        row: {'id': tempId, 'entityType': owner, 'entityId': id},
        label: documentTitle == null ? _photoLabel(owner) : 'Document "$documentTitle"',
        answerIsRecord: false,
      ),
    );
    return QueuedPhoto(
      entryId: entry.id,
      tempId: entry.tempId,
      owner: owner,
      id: id,
      bytes: small ?? prepared.photo,
      isPrimary: isPrimary,
    );
  }

  /// Takes photo [assetId] off [owner] [id], by the queue — also one still
  /// waiting to go (a negative id: it is sent, then taken off, in order).
  Future<String?> queueRemove(String owner, String id, int assetId) async {
    final engine = queue;
    if (engine == null) return null;
    // A photo the server never got (waiting, or refused) is taken out of the
    // queue, not uploaded only to be deleted — a refused one would make the
    // removal refused too (L25). Not one being sent right now, nor one a
    // write still waiting names (an order of the gallery): those go, then
    // the removal after them.
    if (assetId < 0) {
      final upload = await engine.store.byTempId(assetId);
      if (upload != null &&
          (upload.status == OutboxStatus.pending ||
              upload.status == OutboxStatus.conflict) &&
          !await engine.store.isNamed(upload.id)) {
        await engine.discard(upload.id);
        return null;
      }
    }
    final entry = await engine.record(
      operationType: 'assets.delete',
      method: 'DELETE',
      endpoint: '/api/assets/${await engine.pathId(assetId)}',
      body: null,
      preview: (_) => OutboxPreview.delete(
        table: queuedTable,
        key: '$assetId',
        row: {'entityType': owner, 'entityId': id, 'assetId': assetId},
        label: '${_photoLabel(owner)} removed',
      ),
    );
    return entry.id;
  }

  /// A gallery's order and main photo, by the queue; ids of photos still
  /// waiting to go are filled in when it is sent.
  Future<String?> queueArrange(
    String owner,
    String id, {
    required List<int> order,
    int? primaryId,
  }) async {
    final engine = queue;
    if (engine == null) return null;
    final q = QueuedSave(engine);
    final entry = await engine.record(
      operationType: 'assets.arrange',
      method: 'PUT',
      endpoint: _galleryPath(owner, '${await _ref(engine, id)}'),
      body: {
        'order': await q.refs(order),
        'primaryId': ?await q.ref(primaryId),
      },
      preview: (_) => OutboxPreview.upsert(
        table: queuedTable,
        key: 'order:$owner:$id',
        row: {'entityType': owner, 'entityId': id},
        label: 'Order of ${_photoLabel(owner).toLowerCase()}s',
        answerIsRecord: false,
      ),
    );
    return entry.id;
  }

  /// The file a queued upload carries — a document opened before it is sent.
  Future<Uint8List?> queuedFile(String entryId) async =>
      queue?.store.file(entryId, 'photo');

  /// Renames document [assetId] (one still waiting to go too) by the queue.
  Future<String?> queueRename(String owner, String id, int assetId, String title) async {
    final engine = queue;
    if (engine == null) return null;
    final entry = await engine.record(
      operationType: 'assets.rename',
      method: 'PATCH',
      endpoint: '/api/assets/${await engine.pathId(assetId)}/title',
      body: {'title': title},
      preview: (_) => OutboxPreview.upsert(
        table: queuedTable,
        key: 'title:$assetId',
        row: {
          'entityType': owner,
          'entityId': id,
          'assetId': assetId,
          'title': title,
        },
        label: 'Document renamed to "$title"',
        answerIsRecord: false,
      ),
    );
    return entry.id;
  }

  /// The photos waiting in the queue, oldest first, each under the record
  /// it is for — by the server's id once that record has one. Refused ones
  /// too, marked.
  Future<List<QueuedPhoto>> queuedPhotos({
    Map<String, Uint8List> bytesSeen = const {},
    bool documents = false,
  }) async {
    final engine = queue;
    if (engine == null) return const [];
    final store = engine.store;
    final out = <QueuedPhoto>[];
    for (final e in await store.unsettled(operationType: AssetUploadStep.operationType)) {
      Map<String, dynamic> intent;
      try {
        intent = ((jsonDecode(e.payloadJson) as Map)['intent'] as Map).cast<String, dynamic>();
      } catch (_) {
        continue;
      }
      // Documents are listed as documents, photos as photos.
      if ((intent['documentTitle'] != null) != documents) continue;
      final raw = intent['entityId'];
      String id = '$raw';
      final ref = RegExp(r'^\{ref:([^}]+)\}$').firstMatch(id);
      if (ref != null) {
        final parent = await store.entry(ref.group(1)!);
        if (parent == null) continue;
        id = '${parent.serverId ?? parent.tempId}';
      }
      // A document is listed by its name: its bytes are read when opened.
      final bytes = documents
          ? Uint8List(0)
          : bytesSeen[e.id] ??
                await store.file(e.id, 'thumb') ??
                await store.file(e.id, 'photo');
      if (bytes == null) continue;
      out.add(QueuedPhoto(
        entryId: e.id,
        tempId: e.tempId,
        owner: '${intent['entityType'] ?? ''}',
        id: id,
        bytes: bytes,
        isPrimary: intent['isPrimary'] == true,
        refused: e.status == OutboxStatus.conflict ? (e.lastError ?? 'Refused.') : null,
        documentTitle: intent['documentTitle'] as String?,
        fileName: intent['fileName'] as String?,
        contentType: intent['contentType'] as String?,
        sizeBytes: (intent['sizeBytes'] as num?)?.toInt(),
        createdAt: e.createdAt,
      ));
    }
    return out;
  }

  Future<void> remove(String owner, String id, int assetId) async {
    if (useMockResponses) {
      final gallery = _mockGallery[_galleryKey(owner, id)];
      if (keepsGallery(owner) && gallery != null) {
        final wasMain = gallery.any((p) => p.id == assetId && p.isPrimary);
        gallery.removeWhere((p) => p.id == assetId);
        for (final (index, photo) in gallery.indexed) {
          gallery[index] = photo.copyWith(
            position: index + 1,
            isPrimary: photo.isPrimary || (wasMain && index == 0),
          );
        }
        if (gallery.isNotEmpty) {
          _mock['$owner:$id'] = (assetId: gallery.firstWhere((p) => p.isPrimary).id, url: _mockUrl);
          return;
        }
      }
      _mock.remove('$owner:$id');
      return;
    }
    await _send('DELETE', '/api/assets/$assetId', null);
  }

  EntityPhoto _photoFrom(Map<String, dynamic> asset) {
    final url = asset['readUrl'] as String?;
    if (url == null || url.isEmpty) {
      throw const EntityPhotoException('The photo was stored but cannot be shown.');
    }
    return EntityPhoto(
      assetId: (asset['id'] as num).toInt(),
      url: url,
      fetchedAt: DateTime.now(),
    );
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) =>
      _send('POST', path, body);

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
      throw EntityPhotoException(
        payload['error'] as String? ??
            'The server answered ${response.statusCode}.',
        code: payload['code'] as String?,
      );
    }
    return payload;
  }

  static String? _reason(String body) {
    try {
      return (jsonDecode(body) as Map<String, dynamic>)['error'] as String?;
    } catch (_) {
      return null;
    }
  }
}

/// A photo saved on this computer that the queue has not sent yet — shown
/// from its own bytes until the server holds it.
@immutable
class QueuedPhoto {
  const QueuedPhoto({
    required this.entryId,
    required this.tempId,
    required this.owner,
    required this.id,
    required this.bytes,
    required this.isPrimary,
    this.refused,
    this.documentTitle,
    this.fileName,
    this.contentType,
    this.sizeBytes,
    this.createdAt,
  });

  final String entryId;

  /// A document's name, file and kind; null for a photo.
  final String? documentTitle;
  final String? fileName;
  final String? contentType;
  final int? sizeBytes;
  final DateTime? createdAt;

  /// The id the photo goes by until the server numbers it (a negative one).
  final int tempId;
  final String owner;
  final String id;

  /// Its small copy (or the photo, when it has none).
  final Uint8List bytes;
  final bool isPrimary;

  /// Why the server refused it; null while it waits.
  final String? refused;
}

/// A photo in an open gallery: one the part keeps, or one picked on this PC
/// and held here until Save.
sealed class GalleryPhoto {
  const GalleryPhoto();
}

/// A photo saved on this computer, in an open gallery: waiting for the queue.
final class QueuedGalleryPhoto extends GalleryPhoto {
  const QueuedGalleryPhoto(this.photo);
  final QueuedPhoto photo;
}

final class StoredGalleryPhoto extends GalleryPhoto {
  const StoredGalleryPhoto(this.photo, {this.fromPhone = false});
  final PartPhoto photo;

  /// It arrived from the phone while the gallery was open.
  final bool fromPhone;
}

final class StagedGalleryPhoto extends GalleryPhoto {
  StagedGalleryPhoto(this.file, this.bytes);
  final XFile file;

  /// Shown from memory: nothing is uploaded until Save.
  final Uint8List bytes;
}

class EntityPhotoException implements Exception {
  const EntityPhotoException(this.message, {this.code});
  final String message;

  /// The server's reason, when it gave one: `photo_limit`.
  final String? code;

  @override
  String toString() => message;
}

/// Every photo on screen, fetched in batches and kept fresh.
///
/// A thumbnail asks for its own photo with [request]; the asks of one frame
/// go to the server as ONE request per kind of record — a table of fifty
/// parts is one round trip, not fifty. A signed URL lives five minutes, so a
/// photo older than [maxAge] is asked for again.
///
/// A photo stored anywhere else — the phone, another desktop — arrives as the
/// server's `asset_changed`, which drops that record here so its slot asks
/// again. Before it, a photo taken on the phone stayed invisible for up to
/// [maxAge].
class EntityPhotosProvider extends ChangeNotifier {
  EntityPhotosProvider({
    required EntityPhotoRepository repository,
    this.maxAge = const Duration(minutes: 4),
    bool listen = true,
    Stream<void>? queueChanges,
  }) : _repository = repository,
       _listening = listen {
    if (listen) SocketService.instance.on('asset_changed', _onAssetChanged);
    final changes = queueChanges ?? (listen ? OutboxSession.instance.changes : null);
    _queueSub = changes?.listen((_) => unawaited(reloadQueued()));
    if (changes != null) unawaited(reloadQueued());
  }

  final EntityPhotoRepository _repository;
  final Duration maxAge;
  final bool _listening;
  StreamSubscription<void>? _queueSub;

  // ── Photos saved on this computer, waiting for the queue (doc 18) ──

  List<QueuedPhoto> _queued = const [];

  /// Queue entries made here for each record's photos (an upload, a
  /// removal, an order): when one leaves the queue, the record is asked
  /// about again.
  final Map<String, String> _waitingOn = {};

  /// A photo just sent, shown from its bytes until the server's copy is read
  /// — no blank slot in between.
  final Map<String, QueuedPhoto> _landing = {};

  /// Thumbnails read from the queue once, by entry.
  final Map<String, Uint8List> _bytes = {};

  /// Removals recorded here and not sent yet, by entry: the photo they take
  /// off and the record it is on.
  final Map<String, ({String key, int assetId})> _removals = {};

  /// Photos of [owner] [id] whose removal waits in the queue: the server
  /// still has them, the screens leave them out.
  Set<int> removingFrom(String owner, String id) => {
    for (final r in _removals.values)
      if (r.key == _key(owner, id)) r.assetId,
  };

  Future<void> _queueRemove(String owner, String id, int assetId) async {
    final entry = await _repository.queueRemove(owner, id, assetId);
    if (entry == null) return;
    _waitFor(entry, owner, id);
    _removals[entry] = (key: _key(owner, id), assetId: assetId);
  }

  /// Whether photos go out by the queue (no waiting on the server).
  bool get queues => _repository.queue != null;

  /// [owner] [id]'s photos waiting in the queue, oldest first.
  List<QueuedPhoto> queuedFor(String owner, String id) {
    // One whose removal waits behind it stays off the screens (L25): the
    // queue re-reads the upload, which is still to go.
    final removing = removingFrom(owner, id);
    return [
      for (final q in _queued)
        if (q.owner == owner && q.id == id && !removing.contains(q.tempId)) q,
    ];
  }

  /// The photo [owner] [id] shows while its own is waiting: the newest
  /// queued main photo, or one just sent whose stored copy is not read yet.
  QueuedPhoto? queuedPhotoOf(String owner, String id) {
    for (final q in queuedFor(owner, id).reversed) {
      if (q.isPrimary) return q;
    }
    return _landing[_key(owner, id)];
  }

  /// Re-reads what the queue holds; a record whose photo writes left it is
  /// asked about again.
  Future<void> reloadQueued() async {
    final List<QueuedPhoto> now;
    try {
      now = await _repository.queuedPhotos(bytesSeen: _bytes);
    } catch (_) {
      return;
    }
    if (_disposed) return;
    final before = {for (final q in _queued) q.entryId: q};
    for (final q in now) {
      _bytes[q.entryId] = q.bytes;
      // Also one queued before a restart: asked about once it is sent, under
      // the record's server id once it has one.
      _waitingOn[q.entryId] = _key(q.owner, q.id);
    }
    final still = {for (final q in now) q.entryId};
    final engine = _repository.queue;
    final unsettledEntries = engine == null
        ? const <OutboxEntry>[]
        : await engine.store.unsettled();
    final unsettled = {for (final e in unsettledEntries) e.id};
    final removalsBefore = _removals.length;
    final previousRemovalKeys = _removals.keys.toSet();
    for (final e in unsettledEntries) {
      if (e.operationType != 'assets.delete') continue;
      final row = e.preview?['row'];
      if (row is! Map) continue;
      final owner = '${row['entityType'] ?? ''}';
      final rawEntityId = '${row['entityId'] ?? ''}';
      final assetId = (row['assetId'] as num?)?.toInt() ?? int.tryParse(e.previewKey ?? '');
      if (owner.isEmpty || rawEntityId.isEmpty || assetId == null) continue;
      final entityId = await _resolveEntityId(engine!, rawEntityId);
      final k = _key(owner, entityId);
      _removals[e.id] = (key: k, assetId: assetId);
      _waitingOn[e.id] = k;
    }
    final sent = <String>{};
    for (final entry in _waitingOn.entries.toList()) {
      if (unsettled.contains(entry.key)) continue;
      _waitingOn.remove(entry.key);
      _removals.remove(entry.key);
      sent.add(entry.value);
      final gone = before[entry.key];
      // Sent: shown until its stored copy is read. Discarded (no longer in
      // the queue at all): never shown again (L25).
      final discarded = engine != null && await engine.store.entry(entry.key) == null;
      if (gone != null && gone.isPrimary && !discarded) _landing[entry.value] = gone;
    }
    for (final q in before.values) {
      if (!still.contains(q.entryId)) _bytes.remove(q.entryId);
    }
    final removalsChanged =
        removalsBefore != _removals.length ||
        !previousRemovalKeys.containsAll(_removals.keys) ||
        !_removals.keys.toSet().containsAll(previousRemovalKeys);
    final same = sent.isEmpty &&
        !removalsChanged &&
        now.length == _queued.length &&
        [for (var i = 0; i < now.length; i++) i].every(
          (i) => now[i].entryId == _queued[i].entryId &&
              now[i].id == _queued[i].id &&
              now[i].refused == _queued[i].refused,
        );
    _queued = now;
    if (same) return;
    for (final key in sent) {
      final at = key.indexOf(':');
      final owner = key.substring(0, at);
      final id = key.substring(at + 1);
      _checkedAt.remove(key);
      _revisions[key] = (_revisions[key] ?? 0) + 1;
      request(owner, id);
    }
    notifyListeners();
  }

  Future<String> _resolveEntityId(OutboxSyncEngine engine, String raw) async {
    final numeric = int.tryParse(raw);
    if (numeric == null || numeric >= 0) return raw;
    final serverId = (await engine.store.byTempId(numeric))?.serverId;
    return serverId == null ? raw : '$serverId';
  }

  void _waitFor(String? entryId, String owner, String id) {
    if (entryId != null) _waitingOn[entryId] = _key(owner, id);
  }

  void _onAssetChanged(dynamic data) {
    if (data is! Map) return;
    final owner = '${data['entityType'] ?? ''}';
    final id = '${data['entityId'] ?? ''}';
    if (owner.isEmpty || id.isEmpty) return;
    _bump(owner, id);
    forget(owner, id);
  }

  final Map<String, int> _revisions = {};

  /// Goes up each time [owner] [id]'s photos change anywhere — a shot from
  /// the phone, another desktop, a save here. An open gallery reads it to
  /// know when to look again.
  int revisionOf(String owner, String id) => _revisions[_key(owner, id)] ?? 0;

  void _bump(String owner, String id) {
    final key = _key(owner, id);
    _revisions[key] = (_revisions[key] ?? 0) + 1;
    if (!_disposed) notifyListeners();
  }

  /// [itemId]'s photos (a part's, or [owner]'s), first to last.
  Future<List<PartPhoto>> partPhotos(String itemId, {String owner = PhotoOwner.item}) async {
    // Saved here, not numbered yet: the server holds nothing of it.
    if ((int.tryParse(itemId) ?? 0) < 0) return const [];
    final photos = await _repository.partPhotos(itemId, owner: owner);
    unawaited(FileCache.instance.putJson(
      'photos:$owner:$itemId',
      [for (final p in photos) p.toJson()],
    ));
    return photos;
  }

  /// [itemId]'s photos as this computer last read them — for opening at
  /// once, before [partPhotos] answers. Null when never read here.
  Future<List<PartPhoto>?> keptPartPhotos(String itemId, {String owner = PhotoOwner.item}) async {
    final kept = await FileCache.instance.readJson('photos:$owner:$itemId');
    if (kept is! List) return null;
    return [
      for (final row in kept)
        if (row is Map<String, dynamic>) PartPhoto.fromJson(row),
    ];
  }

  /// The gallery's Save, in the order that keeps a part under its limit:
  /// [removed] first, then each new photo of [order] uploaded (shrunk, as one
  /// more view), then one request for the order and [main]. Answers why not,
  /// or null when all of it landed.
  Future<String?> saveGallery(
    String itemId, {
    required List<int> removed,
    required List<GalleryPhoto> order,
    required GalleryPhoto? main,
    String owner = PhotoOwner.item,
  }) async {
    final key = _key(owner, itemId);
    _busy.add(key);
    notifyListeners();
    // Saved on this computer and sent by the queue, in the same order: the
    // removals, each new photo, then the order and the main one (doc 18).
    final queued = _repository.queue != null;
    try {
      for (final assetId in removed) {
        if (queued) {
          await _queueRemove(owner, itemId, assetId);
          _queued = [for (final q in _queued) if (q.tempId != assetId) q];
        } else {
          await _repository.remove(owner, itemId, assetId);
        }
      }
      final ids = <int>[];
      int? mainId;
      for (final photo in order) {
        final int id;
        switch (photo) {
          case StoredGalleryPhoto(:final photo):
            id = photo.id;
          case QueuedGalleryPhoto(:final photo):
            id = photo.tempId;
          case StagedGalleryPhoto(:final file):
            final waiting = queued
                ? await _repository.queueUpload(owner, itemId, file, isPrimary: false)
                : null;
            if (waiting != null) {
              _queued = [..._queued, waiting];
              _bytes[waiting.entryId] = waiting.bytes;
              _waitFor(waiting.entryId, owner, itemId);
              id = waiting.tempId;
            } else {
              final asset = await _repository.store(owner, itemId, file, isPrimary: false);
              id = (asset['id'] as num).toInt();
            }
        }
        // The same picture picked twice is stored once.
        if (!ids.contains(id)) ids.add(id);
        if (identical(photo, main)) mainId = id;
      }
      if (ids.isNotEmpty) {
        if (queued) {
          _waitFor(
            await _repository.queueArrange(owner, itemId, order: ids, primaryId: mainId),
            owner,
            itemId,
          );
        } else {
          await _repository.arrangePartPhotos(itemId, order: ids, primaryId: mainId, owner: owner);
        }
      }
      return null;
    } catch (error) {
      return '$error';
    } finally {
      _busy.remove(key);
      _bump(owner, itemId);
      // Queued: asked about again once the queue has sent it.
      if (!queued) {
        _checkedAt.remove(key);
        request(owner, itemId);
      }
    }
  }

  /// Drops what is known about [owner] [id] and asks again, if anything on
  /// screen had asked about it.
  void forget(String owner, String id) {
    final key = _key(owner, id);
    if (_checkedAt.remove(key) == null) return;
    request(owner, id);
  }

  final Map<String, EntityPhoto> _photos = {};

  /// A signed read URL lives an hour; one is reused for most of it.
  static const _keepUrlFor = Duration(minutes: 50);

  /// When each record was last asked about, photo or not — so a record with
  /// no photo is not asked about again on every rebuild.
  final Map<String, DateTime> _checkedAt = {};
  final Map<String, Set<String>> _pending = {};
  final Set<String> _busy = {};
  bool _flushScheduled = false;
  bool _disposed = false;

  static String _key(String owner, String id) => '$owner:$id';

  EntityPhoto? photoOf(String owner, String id) => _photos[_key(owner, id)];

  bool isBusy(String owner, String id) => _busy.contains(_key(owner, id));

  // ── Which photo each record shows, kept on this computer (doc 18, Files):
  // at launch every slot draws from the disk at once; the server is asked
  // behind it, as before. ──

  static const String _indexKey = 'photo-index';
  bool _indexAsked = false;
  Timer? _indexSave;

  void _loadIndexOnce() {
    if (_indexAsked) return;
    _indexAsked = true;
    unawaited(() async {
      final kept = await FileCache.instance.readJson(_indexKey);
      if (_disposed || kept is! Map) return;
      var added = false;
      for (final e in kept.entries) {
        final v = e.value;
        if (v is! Map || _photos.containsKey('${e.key}')) continue;
        final assetId = (v['assetId'] as num?)?.toInt();
        final url = v['url'] as String?;
        if (assetId == null || url == null) continue;
        _photos['${e.key}'] = EntityPhoto(
          assetId: assetId,
          url: url,
          thumbUrl: v['thumbUrl'] as String?,
          count: (v['count'] as num?)?.toInt() ?? 1,
          // Its link is old: the next read mints a new one.
          fetchedAt: DateTime.fromMillisecondsSinceEpoch(0),
        );
        added = true;
      }
      if (added) notifyListeners();
    }());
  }

  void _saveIndexSoon() {
    // Nothing to keep it in (tests, before sign-in).
    if (!FileCache.instance.onDisk) return;
    _indexSave?.cancel();
    _indexSave = Timer(const Duration(seconds: 2), () {
      unawaited(FileCache.instance.putJson(_indexKey, {
        for (final e in _photos.entries)
          e.key: {
            'assetId': e.value.assetId,
            'url': e.value.url,
            'thumbUrl': e.value.thumbUrl,
            'count': e.value.count,
          },
      }));
    });
  }

  /// Asks for [owner] [id]'s photo unless it is known and fresh. Cheap: call
  /// it from build.
  void request(String owner, String id) {
    _loadIndexOnce();
    final checked = _checkedAt[_key(owner, id)];
    if (checked != null && DateTime.now().difference(checked) < maxAge) return;
    (_pending[owner] ??= <String>{}).add(id);
    if (_flushScheduled) return;
    _flushScheduled = true;
    scheduleMicrotask(_flush);
  }

  Future<void> _flush() async {
    _flushScheduled = false;
    final batches = Map.of(_pending);
    _pending.clear();
    var changed = false;
    for (final entry in batches.entries) {
      final ids = entry.value.toList();
      final now = DateTime.now();
      for (final id in ids) {
        _checkedAt[_key(entry.key, id)] = now;
      }
      try {
        // A record saved here and not numbered yet: nothing to ask about.
        final asked = [for (final id in ids) if ((int.tryParse(id) ?? 0) >= 0) id];
        if (asked.isEmpty) continue;
        final found = await _repository.primaryPhotos(entry.key, asked);
        for (final id in asked) {
          final key = _key(entry.key, id);
          changed |= _landing.remove(key) != null;
          final photo = found[id];
          final old = _photos[key];
          if (photo == null) {
            changed |= _photos.remove(key) != null;
          } else if (old != null &&
              old.assetId == photo.assetId &&
              now.difference(old.fetchedAt) < _keepUrlFor) {
            // The same photo: its URL is kept while it still works, so the
            // image cache answers and nothing is downloaded again.
            if (old.count != photo.count) {
              _photos[key] = EntityPhoto(
                assetId: old.assetId,
                url: old.url,
                thumbUrl: old.thumbUrl,
                count: photo.count,
                fetchedAt: old.fetchedAt,
              );
              changed = true;
            }
          } else {
            _photos[key] = photo;
            changed = true;
          }
        }
      } catch (_) {
        // Not shown is the honest answer to "could not ask"; asked again
        // once [maxAge] passes.
      }
    }
    if (changed && !_disposed) {
      notifyListeners();
      _saveIndexSoon();
    }
  }

  /// Stores [file] as the photo. Answers why not, or null when it landed.
  Future<String?> upload(String owner, String id, XFile file) async {
    final key = _key(owner, id);
    _busy.add(key);
    notifyListeners();
    try {
      // Saved on this computer and shown at once; the queue sends it.
      final waiting = await _repository.queueUpload(owner, id, file);
      if (waiting != null) {
        _queued = [..._queued, waiting];
        _bytes[waiting.entryId] = waiting.bytes;
        _waitFor(waiting.entryId, owner, id);
        _bump(owner, id);
        return null;
      }
      final photo = await _repository.upload(owner, id, file);
      // Shown at once, but its URL is the upload's short one (minutes):
      // dated as old, so the batch asked for next replaces it with an
      // hour-long one instead of reusing it until it breaks.
      _photos[key] = EntityPhoto(
        assetId: photo.assetId,
        url: photo.url,
        thumbUrl: photo.thumbUrl,
        count: photo.count,
        fetchedAt: DateTime.fromMillisecondsSinceEpoch(0),
      );
      _checkedAt.remove(key);
      request(owner, id);
      return null;
    } catch (error) {
      return '$error';
    } finally {
      _busy.remove(key);
      if (!_disposed) notifyListeners();
    }
  }

  Future<String?> remove(String owner, String id) async {
    final key = _key(owner, id);
    final waiting = queuedPhotoOf(owner, id);
    final photo = _photos[key];
    final assetId = waiting?.tempId ?? photo?.assetId;
    if (assetId == null) return null;
    _busy.add(key);
    notifyListeners();
    try {
      if (_repository.queue != null) {
        await _queueRemove(owner, id, assetId);
        _queued = [for (final q in _queued) if (q.tempId != assetId) q];
        _landing.remove(key);
        if (waiting == null) _photos.remove(key);
        // Not asked about until the removal is sent: the server still has it.
        _checkedAt[key] = DateTime.now();
        _bump(owner, id);
        return null;
      }
      await _repository.remove(owner, id, photo!.assetId);
      _photos.remove(key);
      // The server may promote an older photo; ask again.
      _checkedAt.remove(key);
      request(owner, id);
      return null;
    } catch (error) {
      return '$error';
    } finally {
      _busy.remove(key);
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _queueSub?.cancel();
    _indexSave?.cancel();
    if (_listening) SocketService.instance.off('asset_changed', _onAssetChanged);
    super.dispose();
  }
}
