import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/core/services/entity_photos.dart';
import 'package:core_erp/core/sync/asset_upload_step.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/widgets/mini_photo.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Docs/architecture/18-local-first-writes.md: a photo is saved on this
// computer and shown at once; the queue sends it — intent, the bytes to
// storage, complete — when the server can be reached. A Save never waits on
// an upload, and a dropped link never loses one.

Uint8List _jpeg() => img.encodeJpg(
  img.Image(width: 1600, height: 1200)..clear(img.ColorRgb8(90, 120, 200)),
);

/// The Paper server's asset routes, and storage behind presigned URLs.
class _Server {
  bool reachable = false;
  int storageRefusals = 0;
  bool limitReached = false;
  int nextAsset = 70;
  final List<String> calls = [];
  final List<Map<String, dynamic>> intents = [];
  final Map<String, Uint8List> stored = {};
  Object? arranged;

  /// sha256 → asset, as the server finds a photo it already holds.
  final Map<String, Map<String, dynamic>> bySha = {};
  final Map<String, Map<String, dynamic>> sessions = {};

  http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

  late final MockClient api = MockClient((request) async {
    if (!reachable) throw const SocketException('Network is unreachable');
    final path = request.url.path;
    calls.add('${request.method} $path');
    // The server's JSON parser takes objects and arrays only.
    final body = request.body.isEmpty
        ? const <String, dynamic>{}
        : jsonDecode(request.body) as Map<String, dynamic>;
    if (request.method == 'DELETE') expect(request.body, isEmpty);
    if (path == '/api/assets/upload-intent') {
      intents.add(body);
      if (limitReached) {
        return _json({'success': false, 'error': 'A part keeps up to 5 photos.', 'code': 'photo_limit'}, 409);
      }
      final known = bySha['${body['sha256']}'];
      if (known != null) {
        return _json({'success': true, 'intent': {'alreadyUploaded': true, 'asset': known}});
      }
      final session = 's${sessions.length + 1}';
      sessions[session] = body;
      return _json({
        'success': true,
        'intent': {
          'alreadyUploaded': false,
          'upload': {
            'uploadSessionId': session,
            'objectKey': 'k/$session',
            'uploadUrl': 'https://storage.test/k/$session',
            'headers': {'Content-Type': body['contentType']},
            if (body['thumbnail'] != null)
              'thumbnail': {'uploadUrl': 'https://storage.test/k/$session-thumb', 'headers': <String, String>{}},
          },
        },
      }, 201);
    }
    if (path == '/api/assets/upload-complete') {
      final intent = sessions['${body['uploadSessionId']}']!;
      final asset = {'id': nextAsset++, 'entityType': intent['entityType'], 'entityId': intent['entityId']};
      bySha['${intent['sha256']}'] = asset;
      return _json({'success': true, 'asset': asset}, 201);
    }
    if (request.method == 'PATCH' && path.endsWith('/primary')) {
      return _json({'success': true, 'asset': {'id': int.parse(path.split('/')[3]), 'isPrimary': true}});
    }
    if (request.method == 'PUT') arranged = body;
    if (request.method == 'DELETE' || request.method == 'PUT') {
      return _json({'success': true, 'body': body});
    }
    return _json({'success': false, 'error': 'no route'}, 404);
  });

  late final MockClient storage = MockClient((request) async {
    if (!reachable) throw const SocketException('Network is unreachable');
    calls.add('PUT storage ${request.url.path}');
    if (storageRefusals > 0) {
      storageRefusals--;
      return http.Response('expired', 403);
    }
    stored[request.url.path] = request.bodyBytes;
    return http.Response('', 200);
  });
}

void main() {
  late Database db;
  late OutboxSyncEngine engine;
  late _Server server;
  late EntityPhotoRepository repo;

  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final statement in OutboxStore.schemaStatements) {
      await db.execute(statement);
    }
    server = _Server();
    engine = OutboxSyncEngine(
      store: OutboxStore(db),
      client: server.api,
      uploadClient: server.storage,
      baseUrl: 'http://srv',
      runners: const {AssetUploadStep.operationType: AssetUploadStep.run},
    );
    repo = EntityPhotoRepository(
      baseUrl: 'http://srv',
      client: server.api,
      uploadClient: server.storage,
      outbox: () => engine,
    );
  });

  tearDown(() async {
    engine.dispose();
    await db.close();
  });

  XFile photo() => XFile.fromData(_jpeg(), name: 'front.png', mimeType: 'image/png');

  Future<int> filesKept() async =>
      (await db.rawQuery('SELECT COUNT(*) AS n FROM client_outbox_files')).first['n']! as int;

  test('a photo saves on this computer with the line down, and goes out '
      'whole — intent, photo, small copy, complete — when it is back', () async {
    final queued = await repo.queueUpload(PhotoOwner.item, '7', photo());
    expect(queued, isNotNull);
    expect(queued!.tempId, isNegative);
    expect(queued.bytes, isNotEmpty, reason: 'shown from its small copy');
    expect(await filesKept(), 2, reason: 'the photo and its small copy');
    expect(server.calls, isEmpty);

    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, [
      'POST /api/assets/upload-intent',
      'PUT storage /k/s1',
      'PUT storage /k/s1-thumb',
      'POST /api/assets/upload-complete',
    ]);
    expect(server.intents.single['entityId'], 7);
    expect(server.intents.single['isPrimary'], isTrue);
    final entry = (await engine.store.entry(queued.entryId))!;
    expect(entry.status, OutboxStatus.synced);
    expect(entry.serverId, 70, reason: 'the asset id, for a removal or order that names it');
    expect(await filesKept(), 0, reason: 'bytes go once they are stored');
  });

  test('storage refusing the bytes (a link that expired) tries again later, '
      'from a fresh intent; it is not a refusal', () async {
    await repo.queueUpload(PhotoOwner.item, '7', photo());
    server
      ..reachable = true
      ..storageRefusals = 1;
    await engine.flushNow();
    final first = (await engine.store.unsettled()).single;
    expect(first.status, OutboxStatus.pending);
    expect(first.lastError, contains('Storage did not take'));

    await engine.flushNow();
    expect((await engine.store.unsettled()), isEmpty);
    expect(server.intents, hasLength(2));
  });

  test('an answer lost after it was stored: the next try finds the photo '
      'by its fingerprint and makes it the main one again', () async {
    await repo.queueUpload(PhotoOwner.item, '7', photo());
    server.reachable = true;
    await engine.flushNow();
    // Sent again (as after a lost answer): the server already holds it.
    final again = await repo.queueUpload(PhotoOwner.item, '7', photo());
    await engine.flushNow();
    expect(server.calls.last, 'PATCH /api/assets/70/primary');
    expect((await engine.store.entry(again!.entryId))!.serverId, 70);
  });

  test('a refusal (photo limit) is a person\'s decision, and keeps the bytes '
      'for Send again', () async {
    await repo.queueUpload(PhotoOwner.item, '7', photo());
    server
      ..reachable = true
      ..limitReached = true;
    await engine.flushNow();
    final refused = (await engine.store.unsettled()).single;
    expect(refused.status, OutboxStatus.conflict);
    expect(refused.lastError, contains('5 photos'));
    expect(await filesKept(), 2);
    final shown = await repo.queuedPhotos();
    expect(shown.single.refused, contains('5 photos'));
  });

  test('a part saved here gets its photo: the photo waits for the part, '
      'and names the server\'s number', () async {
    final part = await engine.record(
      operationType: 'items.create',
      method: 'POST',
      endpoint: '/api/items',
      body: {'name': 'Hinge'},
    );
    final queued = await repo.queueUpload(PhotoOwner.item, '${part.tempId}', photo());
    expect((await repo.queuedPhotos()).single.id, '${part.tempId}');
    expect(queued, isNotNull);

    // The part's answer numbers it 501.
    await engine.store.update(part.id, {'status': OutboxStatus.synced, 'server_id': 501});
    expect((await repo.queuedPhotos()).single.id, '501',
        reason: 'shown under the part\'s server id once it has one');
    server.reachable = true;
    await engine.flushNow();
    expect(server.intents.single['entityId'], 501);
  });

  test('a gallery Save queues removals, new photos and the order — the '
      'order naming the new photos by the ids the server gives them', () async {
    final provider = EntityPhotosProvider(repository: repo, listen: false);
    addTearDown(provider.dispose);
    final error = await provider.saveGallery(
      '7',
      removed: const [40],
      order: [
        StoredGalleryPhoto(const PartPhoto(id: 41, thumbUrl: 't', viewUrl: 'v')),
        StagedGalleryPhoto(photo(), _jpeg()),
      ],
      main: null,
    );
    expect(error, isNull);
    expect(provider.removingFrom(PhotoOwner.item, '7'), {40},
        reason: 'the server still has it; the screens leave it out');
    expect(provider.queuedFor(PhotoOwner.item, '7'), hasLength(1));

    server.reachable = true;
    await engine.flushNow();
    expect(server.calls.first, 'DELETE /api/assets/40');
    expect(server.calls.last, 'PUT /api/items/7/photos');
    expect(server.arranged, {'order': [41, 70]},
        reason: 'the new photo named by the asset id the server gave it');
    final unsettled = await engine.store.unsettled();
    expect(unsettled, isEmpty);
    await provider.reloadQueued();
    expect(provider.removingFrom(PhotoOwner.item, '7'), isEmpty);
    expect(provider.queuedFor(PhotoOwner.item, '7'), isEmpty);
  });

  test('removing a photo the server never got takes it out of the queue — '
      'it stays gone, nothing is uploaded or deleted (L25)', () async {
    final provider = EntityPhotosProvider(repository: repo, listen: false);
    addTearDown(provider.dispose);
    expect(await provider.upload(PhotoOwner.client, '9', photo()), isNull);
    await engine.drain(); // line down: it waits
    expect(provider.queuedPhotoOf(PhotoOwner.client, '9'), isNotNull);

    expect(await provider.remove(PhotoOwner.client, '9'), isNull);
    await provider.reloadQueued();
    expect(provider.queuedPhotoOf(PhotoOwner.client, '9'), isNull);
    expect(await engine.store.unsettled(), isEmpty);
    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, isEmpty);
  });

  test('a refused photo removed is gone too — no second refusal (L25)',
      () async {
    final provider = EntityPhotosProvider(repository: repo, listen: false);
    addTearDown(provider.dispose);
    server
      ..reachable = true
      ..limitReached = true;
    expect(await provider.upload(PhotoOwner.client, '9', photo()), isNull);
    await engine.flushNow();
    await provider.reloadQueued();
    expect(provider.queuedPhotoOf(PhotoOwner.client, '9')?.refused, isNotNull);

    expect(await provider.remove(PhotoOwner.client, '9'), isNull);
    await provider.reloadQueued();
    expect(provider.queuedPhotoOf(PhotoOwner.client, '9'), isNull);
    expect(await engine.store.unsettled(), isEmpty);
  });

  test('a waiting photo an order still names goes, then its removal — and '
      'it stays off the screens meanwhile (L25)', () async {
    final provider = EntityPhotosProvider(repository: repo, listen: false);
    addTearDown(provider.dispose);
    await provider.saveGallery(
      '7',
      removed: const [],
      order: [StagedGalleryPhoto(photo(), _jpeg())],
      main: null,
    );
    await provider.reloadQueued();
    final waiting = provider.queuedFor(PhotoOwner.item, '7').single;

    await provider.saveGallery('7', removed: [waiting.tempId], order: const [], main: null);
    await provider.reloadQueued();
    expect(provider.queuedFor(PhotoOwner.item, '7'), isEmpty);

    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, contains('DELETE /api/assets/70'));
    expect(await engine.store.unsettled(), isEmpty);
  });

  testWidgets('the photo slot shows a photo saved here at once, from its '
      'bytes, with the clock', (tester) async {
    late EntityPhotosProvider provider;
    await tester.runAsync(() async {
      provider = EntityPhotosProvider(repository: repo, listen: false);
      expect(await provider.upload(PhotoOwner.client, '9', photo()), isNull);
      await engine.drain(); // its first try (line down) is over
    });
    addTearDown(provider.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: provider,
        child: const MaterialApp(
          home: Scaffold(
            body: MiniPhoto(owner: PhotoOwner.client, id: '9', what: 'logo'),
          ),
        ),
      ),
    );
    final queued = provider.queuedPhotoOf(PhotoOwner.client, '9')!;
    expect(find.byKey(ValueKey<String>('photo-queued-${queued.entryId}')), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Image &&
            (w.image is MemoryImage ||
                (w.image is ResizeImage &&
                    (w.image as ResizeImage).imageProvider is MemoryImage)),
      ),
      findsOneWidget,
    );
  });

  test('without a queue (demo, the phone before sign-in) a photo goes '
      'straight to the server as before', () async {
    final direct = EntityPhotoRepository(
      baseUrl: 'http://srv',
      client: server.api,
      uploadClient: server.storage,
      outbox: () => null,
    );
    expect(direct.queue, isNull);
    expect(await direct.queueUpload(PhotoOwner.item, '7', photo()), isNull);
  });
}
