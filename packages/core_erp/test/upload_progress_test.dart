import 'dart:convert';
import 'dart:typed_data';

import 'package:core_erp/core/media/file_cache.dart';
import 'package:core_erp/core/sync/generic_upload_step.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/upload_progress.dart';
import 'package:core_erp/core/widgets/upload_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Owner, 2026-12-16: "show the file upload as … a miniature loading bar that
// shows the file is being uploaded". The queue counts the bytes as they go;
// the bar on the file reads that count.

void main() {
  group('UploadProgress', () {
    test('a queued file is known by the key its record carries', () {
      final progress = UploadProgress();
      expect(UploadProgress.entryOfKey('paper-file-key:e1'), 'e1');
      expect(UploadProgress.entryOfKey('paper-file:e1'), 'e1');
      expect(UploadProgress.entryOfKey('generic/2026/a.stl'), isNull);
      expect(progress.ofKey('generic/2026/a.stl'), isNull, reason: 'there');
      expect(
        progress.ofKey('paper-file-key:e9')!.phase,
        UploadPhase.waiting,
        reason: 'queued before this run heard of it',
      );

      var heard = 0;
      progress.addListener(() => heard += 1);
      progress.queued('e1', 1000);
      progress.sending('e1', 0, 1000);
      progress.sending('e1', 4, 1000);
      progress.sending('e1', 9, 1000);
      expect(heard, 2, reason: 'heard once a percent');
      progress.sending('e1', 450, 1000);
      expect(progress.ofKey('paper-file-key:e1')!.percent, 45);
      progress.retrying('e1');
      expect(progress.ofEntry('e1')!.phase, UploadPhase.waiting);
      expect(progress.ofEntry('e1')!.total, 1000);
      progress.stored('e1');
      expect(progress.ofEntry('e1')!.fraction, 1);

      // The queue says "refused" of any entry; only a file is marked.
      progress.refused('a-challan', 'Insufficient stock');
      expect(progress.ofEntry('a-challan'), isNull);
    });
  });

  group('the queue counts a file as it goes', () {
    late Database db;
    late OutboxSyncEngine engine;
    late bool storageUp;
    late int intentStatus;
    late List<int> taken;

    setUp(() async {
      UploadProgress.instance.clear();
      FileCache.instance.useDirectory(null);
      sqfliteFfiInit();
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      for (final statement in OutboxStore.schemaStatements) {
        await db.execute(statement);
      }
      storageUp = true;
      intentStatus = 201;
      taken = <int>[];
      http.Response json(Object body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json'},
      );
      engine = OutboxSyncEngine(
        store: OutboxStore(db),
        client: MockClient((request) async {
          if (intentStatus != 201) {
            return json({
              'success': false,
              'error': 'That kind of file is not taken.',
            }, intentStatus);
          }
          return json({
            'success': true,
            'intent': {
              'upload': {
                'objectKey': 'generic/1/housing.step',
                'uploadUrl': 'https://storage.test/generic/1',
                'viewUrl': 'https://storage.test/view/1',
                'headers': {'Content-Type': 'model/step'},
              },
            },
          }, 201);
        }),
        uploadClient: MockClient.streaming((request, body) async {
          if (!storageUp) return http.StreamedResponse(Stream.value([]), 503);
          // Each piece as the connection takes it.
          await for (final piece in body) {
            taken.add(piece.length);
          }
          expect(request.contentLength, 200 * 1024, reason: 'said first');
          return http.StreamedResponse(Stream.value(utf8.encode('ok')), 200);
        }),
        baseUrl: 'http://srv',
        runners: const {GenericUploadStep.operationType: GenericUploadStep.run},
      );
    });

    tearDown(() async {
      await engine.drain();
      engine.dispose();
      await db.close();
    });

    Future<String> queue() async {
      final key = await GenericUploadStep.queue(
        engine,
        bytes: Uint8List(200 * 1024),
        fileName: 'housing.step',
        contentType: 'model/step',
        label: 'CAD file',
        asObjectKey: true,
      );
      return UploadProgress.entryOfKey(key)!;
    }

    test('waiting, then filling a piece at a time, then there', () async {
      final id = await queue();
      expect(UploadProgress.instance.ofEntry(id)!.phase, UploadPhase.waiting);
      final seen = <double>[];
      void listen() {
        final state = UploadProgress.instance.ofEntry(id)!;
        if (state.phase == UploadPhase.sending) seen.add(state.fraction!);
      }

      UploadProgress.instance.addListener(listen);
      addTearDown(() => UploadProgress.instance.removeListener(listen));
      await engine.flushNow();
      expect(taken, [65536, 65536, 65536, 8192]);
      expect(seen.first, 0);
      expect(seen, containsAllInOrder(<double>[0.32, 0.64, 0.96, 1]));
      expect(UploadProgress.instance.ofEntry(id)!.phase, UploadPhase.stored);
    });

    test('storage down: back to waiting, to go again', () async {
      storageUp = false;
      final id = await queue();
      await engine.flushNow();
      final state = UploadProgress.instance.ofEntry(id)!;
      expect(state.phase, UploadPhase.waiting);
      expect(state.total, 200 * 1024);
    });

    test('refused by the server: red, saying why', () async {
      intentStatus = 400;
      final id = await queue();
      await engine.flushNow();
      final state = UploadProgress.instance.ofEntry(id)!;
      expect(state.phase, UploadPhase.refused);
      expect(state.why, 'That kind of file is not taken.');
    });
  });

  group('UploadBar', () {
    Future<void> show(
      WidgetTester tester,
      UploadProgress progress,
      String key,
    ) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 200,
            child: UploadBar(
              fileKey: key,
              progress: progress,
              showPercent: true,
            ),
          ),
        ),
      ),
    );

    LinearProgressIndicator bar(WidgetTester tester) => tester
        .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator));

    testWidgets('a file on the server has no bar', (tester) async {
      await show(tester, UploadProgress(), 'generic/2026/a.stl');
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('it fills, says how far, goes green, and goes', (tester) async {
      final progress = UploadProgress()..queued('e1', 1000);
      await show(tester, progress, 'paper-file-key:e1');
      expect(bar(tester).value, 0, reason: 'an empty track while it waits');
      expect(find.byTooltip('Waiting to upload'), findsOneWidget);

      progress.sending('e1', 450, 1000);
      await tester.pump();
      expect(bar(tester).value, closeTo(0.45, 0.001));
      expect(find.text('45%'), findsOneWidget);
      expect(find.byTooltip('Uploading · 45%'), findsOneWidget);

      progress.stored('e1');
      await tester.pump();
      expect(bar(tester).value, 1);
      expect(find.byTooltip('Uploaded'), findsOneWidget);
      await tester.pump(UploadBar.linger);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('refused, it stays and says why', (tester) async {
      final progress = UploadProgress()..queued('e2', 10);
      progress.refused('e2', 'Storage is full');
      await show(tester, progress, 'paper-file-key:e2');
      expect(bar(tester).value, 1);
      expect(find.byTooltip('Storage is full'), findsOneWidget);
    });
  });
}
