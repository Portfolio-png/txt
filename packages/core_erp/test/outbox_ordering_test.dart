import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:core_erp/core/sync/generic_upload_step.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// L32 (review of 2154e154): the queue keeps saves of one record in the order a
// person made them — across its two lanes, across a correction of a refused
// create, and after a day's pruning.

OutboxPreview _client(int key, Map<String, dynamic> row) =>
    OutboxPreview.upsert(table: 'local_clients', key: key, row: row, label: 'Company');

void main() {
  late Database db;
  late DateTime clock;
  final seen = <String>[];
  late Future<http.Response> Function(http.Request) answer;
  late OutboxSyncEngine engine;

  OutboxSyncEngine makeEngine({Map<String, OutboxRunner> runners = const {}}) {
    final client = MockClient((req) async {
      seen.add('${req.method} ${req.url.path}${req.body.isEmpty ? '' : ' ${req.body}'}');
      return answer(req);
    });
    return OutboxSyncEngine(
      store: OutboxStore(db),
      client: client,
      uploadClient: client,
      baseUrl: 'http://srv',
      now: () => clock,
      mediaYieldDelay: const Duration(milliseconds: 20),
      runners: runners,
    );
  }

  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final statement in OutboxStore.schemaStatements) {
      await db.execute(statement);
    }
    clock = DateTime.utc(2026, 12, 9, 9);
    seen.clear();
  });

  tearDown(() async {
    engine.dispose();
    await db.close();
  });

  test('a corrected create is not overwritten by the edit that waited on its refusal (#1)', () async {
    var refuse = true;
    answer = (req) async {
      if (req.method == 'POST' && req.url.path == '/api/clients' && refuse) {
        return http.Response('{"success":false,"error":"A company named Dup exists."}', 409);
      }
      if (req.method == 'POST') {
        return http.Response('{"success":true,"client":{"id":812}}', 201);
      }
      return http.Response('{"success":true,"client":{"id":812}}', 200);
    };
    engine = makeEngine();
    // Made and edited before either went out: the edit names the create.
    final create = await engine.record(
      operationType: 'clients.create', method: 'POST', endpoint: '/api/clients',
      body: const <String, dynamic>{'name': 'Dup'},
      preview: (t) => _client(t, const {'name': 'Dup'}),
    );
    final tempId = create.tempId;
    final edit = await engine.record(
      operationType: 'clients.update', method: 'PUT',
      endpoint: '/api/clients/${await engine.pathId(tempId)}',
      body: const <String, dynamic>{'name': 'Dup', 'phone': '2'},
      preview: (_) => _client(tempId, const {'name': 'Dup', 'phone': '2'}),
    );
    await engine.drain();
    expect((await engine.store.entry(create.id))!.status, OutboxStatus.conflict);
    expect((await engine.store.entry(edit.id))!.lastError, startsWith('Depends on a write'));

    // The person renames it — from the screen that showed phone 2 — and saves.
    refuse = false;
    seen.clear();
    await engine.amendUnsentCreate(
      tempId: tempId,
      body: const <String, dynamic>{'name': 'Fixed', 'phone': '2'},
      preview: (t) => _client(t, const {'name': 'Fixed', 'phone': '2'}),
    );
    await engine.drain();
    expect((await engine.store.entry(create.id))!.status, OutboxStatus.synced);
    expect(seen.where((s) => s.startsWith('PUT')), isEmpty,
        reason: 'the old edit would put "Dup" back over the fix');
    final folded = (await engine.store.entry(edit.id))!;
    expect(folded.status, OutboxStatus.synced);
    expect(folded.lastError, contains('Folded'));
  });

  test('a day of pruning keeps the save that stops Send again overwriting it (#2)', () async {
    answer = (req) async => req.body.contains('OLD')
        ? http.Response('{"success":false,"error":"Phone taken."}', 409)
        : http.Response('{"success":true,"client":{"id":12}}', 200);
    engine = makeEngine();
    final old = await engine.record(
      operationType: 'clients.update', method: 'PUT', endpoint: '/api/clients/12',
      body: const <String, dynamic>{'phone': 'OLD'}, preview: (_) => _client(12, const {'phone': 'OLD'}),
    );
    await engine.drain();
    await engine.record(
      operationType: 'clients.update', method: 'PUT', endpoint: '/api/clients/12',
      body: const <String, dynamic>{'phone': 'NEW'}, preview: (_) => _client(12, const {'phone': 'NEW'}),
    );
    await engine.drain();
    expect((await engine.store.entry(old.id))!.status, OutboxStatus.conflict);

    clock = clock.add(const Duration(days: 3));
    await engine.store.prune(clock);
    await expectLater(engine.retry(old.id), throwsA(isA<StaleOutboxRetryException>()));
    expect(seen.where((s) => s.contains('OLD')), hasLength(1), reason: 'never sent over NEW');
  });

  group('two lanes', () {
    late Completer<void> uploadStarted;
    late Completer<void> allowUpload;

    void slowStorage() {
      uploadStarted = Completer<void>();
      allowUpload = Completer<void>();
      answer = (req) async {
        if (req.url.path == '/api/upload/generic') {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'success': true,
              'intent': <String, dynamic>{
                'upload': <String, dynamic>{
                  'uploadUrl': 'https://storage.test/k/cad',
                  'headers': <String, dynamic>{},
                  'objectKey': 'k/cad',
                  'viewUrl': 'https://files.test/k/cad',
                },
              },
            }),
            201,
          );
        }
        if (req.url.host == 'storage.test') {
          if (!uploadStarted.isCompleted) uploadStarted.complete();
          await allowUpload.future;
          return http.Response('', 200);
        }
        if (req.url.path == '/api/assets/55') {
          return http.Response('{"success":false,"error":"Starting."}', 503);
        }
        return http.Response('{"success":true,"item":{"id":12}}', 200);
      };
      engine = makeEngine(runners: const <String, OutboxRunner>{
        GenericUploadStep.operationType: GenericUploadStep.run,
      });
    }

    Future<String> queueFile() => GenericUploadStep.queue(engine,
        bytes: Uint8List.fromList(List<int>.filled(16, 1)),
        fileName: 'part.step',
        contentType: 'application/octet-stream',
        asObjectKey: true);

    test('a later save touching the same part does not overtake one waiting on its file (#3)', () async {
      slowStorage();
      final key = await queueFile();
      await uploadStarted.future;
      await engine.record(
        operationType: 'items.update', method: 'PATCH', endpoint: '/api/items/12',
        body: <String, dynamic>{'groupId': 3, 'cadFileKey': key},
        preview: (_) => OutboxPreview.upsert(table: 'local_items', key: 12, row: const {'groupId': 3}, label: 'Part'),
      );
      await engine.record(
        operationType: 'groups.assignItems', method: 'PUT', endpoint: '/api/groups/9/items',
        body: const <String, dynamic>{'itemIds': <int>[12]},
        preview: (_) => const OutboxPreview.upsert(
          table: 'local_groups', key: 9, row: <String, dynamic>{}, label: 'Group',
          also: <OutboxPreview>[
            OutboxPreview.upsert(table: 'local_items', key: 12, row: <String, dynamic>{'groupId': 9}, label: 'Part'),
          ],
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(seen.where((s) => s.startsWith('PUT /api/groups')), isEmpty,
          reason: 'the move to group 9 was made after the save to group 3');
      allowUpload.complete();
      await engine.flushNow();
      final patch = seen.indexWhere((s) => s.startsWith('PATCH /api/items/12'));
      final move = seen.indexWhere((s) => s.startsWith('PUT /api/groups/9'));
      expect(patch, greaterThanOrEqualTo(0));
      expect(move, greaterThan(patch));
    });

    test('a photo added after one removed waits for the removal (#4)', () async {
      slowStorage();
      allowUpload.complete();
      await engine.record(
        operationType: 'assets.delete', method: 'DELETE', endpoint: '/api/assets/55', body: null,
        preview: (_) => const OutboxPreview.delete(table: 'local_asset_queue', key: '55', label: 'Photo removed'),
      );
      await queueFile();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(seen.where((s) => s.contains('/api/upload/generic')), isEmpty,
          reason: 'on a part with five photos the add is refused before the removal');
    });

    test('a part deleted while its file goes up is deleted after it (#5)', () async {
      slowStorage();
      await queueFile();
      await uploadStarted.future;
      await engine.record(
        operationType: 'items.delete', method: 'DELETE', endpoint: '/api/items/12', body: null,
        preview: (_) => const OutboxPreview.delete(table: 'local_items', key: 12, label: 'Part removed'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(seen.where((s) => s.startsWith('DELETE')), isEmpty);
      allowUpload.complete();
      await engine.flushNow();
      expect(seen.last, startsWith('DELETE /api/items/12'));
    });
  });

  test('nothing more goes out once the queue is stopped (signed out) mid-write (#6)', () async {
    final gate = Completer<void>();
    final started = Completer<void>();
    Object? thrown;
    answer = (req) async => http.Response('{"success":true}', 200);
    engine = makeEngine(runners: <String, OutboxRunner>{
      'uploads.generic': (run) async {
        started.complete();
        await gate.future;
        try {
          return await run.send('POST', '/api/upload/generic/complete', const <String, dynamic>{});
        } catch (error) {
          thrown = error;
          rethrow;
        }
      },
    });
    await engine.record(operationType: 'uploads.generic', method: 'POST', endpoint: '/api/upload/generic', body: const {});
    unawaited(engine.drain());
    await started.future;
    engine.dispose();
    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(thrown, isA<StateError>());
    expect(seen, isEmpty, reason: "would have gone out under the next person's token");
  });
}
