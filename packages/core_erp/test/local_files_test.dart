import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/core/media/file_cache.dart';
import 'package:core_erp/core/media/paper_image.dart';
import 'package:core_erp/core/services/company_documents.dart';
import 'package:core_erp/core/sync/asset_upload_step.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Docs/architecture/18-local-first-writes.md, Files: a file is read from this
// computer when it is kept here — saved here, or opened here before — and
// downloaded once otherwise. Documents are saved, renamed and removed here
// and sent by the queue; the list shows the change at once.

Uint8List _png() => img.encodePng(
  img.Image(width: 8, height: 8)..clear(img.ColorRgb8(200, 60, 60)),
);

void main() {
  group('FileCache', () {
    late Directory dir;
    late int downloads;
    late FileCache cache;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('paper-file-cache-');
      downloads = 0;
      cache = FileCache(
        client: MockClient((request) async {
          downloads++;
          await Future<void>.delayed(const Duration(milliseconds: 5));
          if (request.url.path == '/missing') return http.Response('', 404);
          return http.Response.bytes(utf8.encode('bytes of ${request.url.path}'), 200);
        }),
      )..useDirectory(dir);
    });

    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    test('a signed link keys by the object, not its signature', () {
      const a = 'https://s3.test/k/1.jpg?X-Amz-Signature=aa&X-Amz-Expires=300';
      const b = 'https://s3.test/k/1.jpg?X-Amz-Signature=bb&X-Amz-Expires=600';
      expect(FileCache.keyOfUrl(a), FileCache.keyOfUrl(b));
      expect(FileCache.keyOfUrl(a), 'https://s3.test/k/1.jpg');
      expect(FileCache.keyOfUrl('https://x.test/a?page=2'), 'https://x.test/a?page=2',
          reason: 'an unsigned query is part of what is asked for');
      expect(FileCache.assetKey(7), 'asset:7');
      expect(FileCache.assetKey(7, thumb: true), 'asset:7:thumb');
    });

    test('the same file asked for twice at once is downloaded once, and '
        'kept for the next time', () async {
      final both = await Future.wait([
        cache.fetch('asset:1', 'https://s3.test/one'),
        cache.fetch('asset:1', 'https://s3.test/one'),
      ]);
      expect(downloads, 1);
      expect(both[0], both[1]);
      expect(cache.peek('asset:1'), isNotNull, reason: 'in memory, drawn at once');
      await cache.fetch('asset:1', 'https://s3.test/one');
      expect(downloads, 1);
    });

    test('kept on disk across a restart; a miss offline is null, not an error', () async {
      await cache.fetch('asset:2', 'https://s3.test/two');
      final restarted = FileCache(
        client: MockClient((_) async => throw const SocketException('offline')),
      )..useDirectory(dir);
      expect(restarted.peek('asset:2'), isNull, reason: 'memory starts empty');
      expect(utf8.decode((await restarted.read('asset:2'))!), 'bytes of /two');
      expect(await restarted.fetch('asset:3', 'https://s3.test/three'), isNull);
      expect(await cache.fetch('asset:4', 'https://s3.test/missing'), isNull);
    });

    test('a small record keeps as JSON; a file opens under its own name', () async {
      await cache.putJson('documents:client:6', [{'id': 1}]);
      expect(await cache.readJson('documents:client:6'), [{'id': 1}]);
      await cache.put('asset:9', Uint8List.fromList(utf8.encode('%PDF')));
      final file = await cache.asFile('asset:9', 'GST: certificate.pdf');
      expect(file, isNotNull);
      expect(file!.path, endsWith('GST_ certificate.pdf'));
      expect(await file.readAsString(), '%PDF');
      expect(await FileCache(client: MockClient((_) async => http.Response('', 500)))
          .asFile('asset:9', 'x.pdf'), isNull, reason: 'no disk: nothing to open by');
    });
  });

  group('PaperImage', () {
    setUp(() => FileCache.instance.useDirectory(null));

    testWidgets('a picture kept here draws in the first frame, with no download',
        (tester) async {
      await FileCache.instance.put('asset:31', _png());
      await tester.pumpWidget(
        MaterialApp(
          home: PaperImage(
            url: 'https://s3.test/never-asked',
            cacheKey: 'asset:31',
            width: 40,
            height: 40,
            placeholder: const Text('waiting'),
          ),
        ),
      );
      expect(find.byType(Image), findsOneWidget);
      expect(find.text('waiting'), findsNothing);
    });
  });

  group('documents through the queue', () {
    late Database db;
    late OutboxSyncEngine engine;
    late bool reachable;
    late List<String> calls;
    late List<Map<String, dynamic>> listed;
    late CompanyDocumentsProvider documents;

    http.Response json(Object body, [int status = 200]) =>
        http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

    setUp(() async {
      FileCache.instance.useDirectory(null);
      sqfliteFfiInit();
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      for (final statement in OutboxStore.schemaStatements) {
        await db.execute(statement);
      }
      reachable = false;
      calls = [];
      listed = [
        {
          'id': 40,
          'documentTitle': 'GST certificate',
          'fileName': 'gst.pdf',
          'contentType': 'application/pdf',
          'sizeBytes': 4,
          'uploadedAt': '2026-12-01T10:00:00Z',
        },
      ];
      final api = MockClient((request) async {
        if (!reachable) throw const SocketException('Network is unreachable');
        final path = request.url.path;
        calls.add('${request.method} $path');
        final body = request.body.isEmpty
            ? const <String, dynamic>{}
            : jsonDecode(request.body) as Map<String, dynamic>;
        if (path == '/api/assets/documents') return json({'success': true, 'documents': listed});
        if (path == '/api/assets/upload-intent') {
          return json({
            'success': true,
            'intent': {
              'alreadyUploaded': false,
              'upload': {
                'uploadSessionId': 's1',
                'objectKey': 'k/s1',
                'uploadUrl': 'https://storage.test/k/s1',
                'headers': {'Content-Type': body['contentType']},
              },
            },
          }, 201);
        }
        if (path == '/api/assets/upload-complete') {
          return json({'success': true, 'asset': {'id': 71}}, 201);
        }
        if (path.endsWith('/title')) {
          return json({'success': true, 'document': {...listed.first, 'documentTitle': body['title']}});
        }
        if (request.method == 'DELETE') return json({'success': true});
        if (path.endsWith('/read-url')) return json({'success': true, 'readUrl': 'https://storage.test/k/40'});
        return json({'success': false, 'error': 'no route'}, 404);
      });
      final storage = MockClient((request) async {
        if (!reachable) throw const SocketException('Network is unreachable');
        calls.add('${request.method} storage ${request.url.path}');
        return http.Response('%PDF-from-storage', 200);
      });
      FileCache.instance.useDirectory(null, client: storage);
      engine = OutboxSyncEngine(
        store: OutboxStore(db),
        client: api,
        uploadClient: storage,
        baseUrl: 'http://srv',
        runners: const {AssetUploadStep.operationType: AssetUploadStep.run},
      );
      documents = CompanyDocumentsProvider(
        repository: CompanyDocumentRepository(
          baseUrl: 'http://srv',
          client: api,
          uploadClient: storage,
          outbox: () => engine,
        ),
        listen: false,
      );
    });

    tearDown(() async {
      documents.dispose();
      await engine.drain();
      engine.dispose();
      await db.close();
    });

    XFile pdf() => XFile.fromData(
      Uint8List.fromList(utf8.encode('%PDF-1.7 udyam')),
      name: 'udyam.pdf',
      mimeType: 'application/pdf',
    );

    test('a document saved with the line down is listed at once, opens '
        'from this computer, and goes out when the line is back', () async {
      final failed = await documents.upload('client', '6', pdf(), 'Udyam');
      expect(failed, isNull);
      final shown = documents.documentsOf('client', '6')!;
      expect(shown.single.title, 'Udyam');
      expect(shown.single.isWaiting, isTrue);
      expect(calls, isEmpty);
      expect(utf8.decode((await documents.bytesOf(shown.single))!), '%PDF-1.7 udyam',
          reason: 'opened from the copy saved here, line down');

      reachable = true;
      await engine.flushNow();
      expect(calls, [
        'POST /api/assets/upload-intent',
        'PUT storage /k/s1',
        'POST /api/assets/upload-complete',
      ]);
      expect(utf8.decode((await FileCache.instance.read(FileCache.assetKey(71)))!), '%PDF-1.7 udyam',
          reason: 'kept under the asset: never downloaded back');
    });

    test('a rename and a removal show done at once and are sent in turn', () async {
      reachable = true;
      await documents.refresh('client', '6');
      final gst = documents.documentsOf('client', '6')!.single;
      reachable = false;

      expect(await documents.rename('client', '6', gst, 'GST'), isNull);
      expect(documents.documentsOf('client', '6')!.single.title, 'GST');
      expect(await documents.remove('client', '6', gst), isNull);
      expect(documents.documentsOf('client', '6'), isEmpty);

      reachable = true;
      calls.clear();
      await engine.flushNow();
      expect(calls, ['PATCH /api/assets/40/title', 'DELETE /api/assets/40']);
    });

    test('a document opened once opens again without the server', () async {
      reachable = true;
      await documents.refresh('client', '6');
      final gst = documents.documentsOf('client', '6')!.single;
      expect(utf8.decode((await documents.bytesOf(gst))!), '%PDF-from-storage');
      reachable = false;
      expect(utf8.decode((await documents.bytesOf(gst))!), '%PDF-from-storage');
    });

    test('the list read last is shown at once on the next open', () async {
      reachable = true;
      await documents.refresh('client', '6');
      reachable = false;
      final next = CompanyDocumentsProvider(
        repository: CompanyDocumentRepository(
          baseUrl: 'http://srv',
          client: MockClient((_) async => throw const SocketException('offline')),
        ),
        listen: false,
      );
      addTearDown(next.dispose);
      next.request('client', '6');
      await pumpEventQueue();
      expect(next.documentsOf('client', '6')!.single.title, 'GST certificate');
    });
  });
}
