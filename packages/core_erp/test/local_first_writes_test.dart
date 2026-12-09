import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/core/sync/replica_freshness.dart';
import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:core_erp/core/widgets/pending_mark.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Docs/architecture/18-local-first-writes.md. Owner, 2026-12-08: "make the
// whole app local, and according to the events, queue it so that it reaches
// the server… it will happen in the background. Let the user see what he is
// doing."

/// A clients server: numbers what it creates, says how far its changelog got,
/// refuses a name twice.
class _Server {
  bool reachable = true;

  /// Holds every answer until released: a link that is slow, not down.
  Completer<void>? gate;
  int changelog = 40;
  int nextId = 500;
  final Map<int, Map<String, dynamic>> clients = <int, Map<String, dynamic>>{};
  final List<http.Request> received = <http.Request>[];

  late final MockClient client = MockClient((request) async {
    if (gate != null) await gate!.future;
    if (!reachable) throw const SocketException('Network is unreachable');
    received.add(request);
    final body = request.body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(request.body) as Map<String, dynamic>;
    final path = request.url.path;
    http.Response answer(int status, Map<String, dynamic> json) {
      changelog += 1;
      return http.Response(
        jsonEncode(json),
        status,
        headers: {'x-paper-change-id': '$changelog'},
      );
    }

    if (request.method == 'POST' && path == '/api/clients') {
      if (clients.values.any((c) => c['name'] == body['name'])) {
        return answer(409, {
          'success': false,
          'error': 'A client with the same name already exists.',
        });
      }
      final id = nextId++;
      clients[id] = {'id': id, 'name': body['name'], 'code': 'C$id'};
      return answer(201, {'success': true, 'client': clients[id]});
    }
    final patch = RegExp(r'^/api/clients/(\d+)$').firstMatch(path);
    if (request.method == 'PATCH' && patch != null) {
      final id = int.parse(patch.group(1)!);
      clients[id] = {...clients[id]!, ...body};
      return answer(200, {'success': true, 'client': clients[id]});
    }
    if (request.method == 'POST' && path == '/api/orders') {
      return answer(201, {
        'success': true,
        'order': {'id': 900, 'clientId': body['clientId']},
      });
    }
    return http.Response('{"success":false,"error":"no route"}', 404);
  });
}

class _Client {
  const _Client(this.id, this.name);
  final int id;
  final String name;
  static _Client? fromJson(Map<String, dynamic> j) =>
      _Client((j['id'] as num).toInt(), j['name'] as String);
  @override
  String toString() => '$id:$name';
}

void main() {
  late Database outboxDb;
  late Database replica;
  late _Server server;
  late OutboxSyncEngine engine;
  late PendingOverlay overlay;
  late ReplicaReader reader;
  int? cursor;

  setUp(() async {
    sqfliteFfiInit();
    outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final statement in OutboxStore.schemaStatements) {
      await outboxDb.execute(statement);
    }
    replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await replica.execute(
      'CREATE TABLE local_clients (id INTEGER PRIMARY KEY, name TEXT, raw_payload_json TEXT)',
    );
    await replica.insert('local_clients', {
      'id': 1,
      'name': 'Borewell',
      'raw_payload_json': jsonEncode({'id': 1, 'name': 'Borewell'}),
    });
    cursor = 40;
    server = _Server();
    final store = OutboxStore(outboxDb);
    engine = OutboxSyncEngine(
      store: store,
      client: server.client,
      baseUrl: 'http://srv',
    );
    overlay = PendingOverlay(
      store: () async => store,
      replicaCursor: () async => cursor,
    );
    reader = ReplicaReader(
      replica: () async => replica,
      isHydrated: () => true,
      freshness: ReplicaFreshness(),
      overlay: overlay,
    );
  });

  tearDown(() async {
    engine.dispose();
    await outboxDb.close();
    await replica.close();
  });

  Future<List<String>> names() async => [
    for (final c in (await reader.readAll<_Client>(
      'local_clients',
      orderBy: 'name',
      fromJson: _Client.fromJson,
    ))!)
      c.toString(),
  ];

  Future<OutboxEntry> createClient(String name) => engine.record(
    operationType: 'clients.create',
    method: 'POST',
    endpoint: '/api/clients',
    body: {'name': name},
    preview: (tempId) => OutboxPreview.upsert(
      table: 'local_clients',
      key: tempId,
      row: {'id': tempId, 'name': name},
      label: 'Client $name',
    ),
  );

  test(
    'a save returns at once on a slow link, and shows straight away',
    () async {
      server.gate = Completer<void>();
      final entry = await createClient('Acme');
      expect(
        entry.status,
        OutboxStatus.pending,
        reason: 'not waiting for the server',
      );
      expect(entry.tempId, lessThan(0));
      expect(await names(), ['1:Borewell', '${entry.tempId}:Acme']);
      expect(
        overlay.stateOf('local_clients', entry.tempId),
        isNull,
        reason: 'cache not read yet',
      );
      await overlay.refresh();
      expect(
        overlay.stateOf('local_clients', entry.tempId),
        PendingState.waiting,
      );

      server.gate!.complete();
      await engine.drain();
      // Numbered by the server; shown under its id until the replica has it.
      expect(await names(), ['1:Borewell', '500:Acme']);
      await overlay.refresh();
      expect(overlay.stateOf('local_clients', 500), PendingState.saved);

      // The replica catches up to the write's change id: it answers alone.
      await replica.insert('local_clients', {
        'id': 500,
        'name': 'Acme',
        'raw_payload_json': jsonEncode({'id': 500, 'name': 'Acme'}),
      });
      cursor = 41;
      // The replica's own order now (by name).
      expect(await names(), ['500:Acme', '1:Borewell']);
      await overlay.refresh();
      expect(overlay.stateOf('local_clients', 500), isNull);
    },
  );

  test(
    'offline: saves queue in order, a later one names the new record by {ref:}',
    () async {
      server.reachable = false;
      final acme = await createClient('Acme');
      // Edit it before the server has ever heard of it.
      await engine.record(
        operationType: 'clients.update',
        method: 'PATCH',
        endpoint: '/api/clients/${await engine.pathId(acme.tempId)}',
        body: {'name': 'Acme Industries'},
        preview: (_) => OutboxPreview.upsert(
          table: 'local_clients',
          key: acme.tempId,
          row: {'id': acme.tempId, 'name': 'Acme Industries'},
          label: 'Client Acme Industries',
        ),
      );
      // And an order for it, its id in the body.
      await engine.record(
        operationType: 'orders.create',
        method: 'POST',
        endpoint: '/api/orders',
        body: {'clientId': await engine.bodyId(acme.tempId)},
      );
      await engine.drain();
      expect(await names(), ['1:Borewell', '${acme.tempId}:Acme Industries']);

      server.reachable = true;
      await engine.flushNow();
      expect(
        [for (final r in server.received) '${r.method} ${r.url.path}'],
        ['POST /api/clients', 'PATCH /api/clients/500', 'POST /api/orders'],
      );
      expect(jsonDecode(server.received.last.body), {'clientId': 500});
      // Every send says when it was saved, not when it went.
      expect(server.received.first.headers['X-Paper-Occurred-At'], isNotNull);
      expect(await names(), ['1:Borewell', '500:Acme Industries']);
    },
  );

  test(
    'a refusal keeps the record on screen, marked, with the reason',
    () async {
      await createClient('Borewell'); // the server already has one
      await replica.delete('local_clients'); // (replica empty: only the queue)
      server.clients[1] = {'id': 1, 'name': 'Borewell'};
      final dup = await createClient('Borewell');
      await engine.drain();
      await overlay.refresh();
      final row = overlay.rowOf('local_clients', dup.tempId)!;
      expect(row.state, PendingState.refused);
      expect(row.error, 'A client with the same name already exists.');
      expect(await names(), contains('${dup.tempId}:Borewell'));
      expect([
        for (final r in overlay.unsettled) r.label,
      ], contains('Client Borewell'));

      // Discarded: gone from the screen.
      await engine.discard(dup.id);
      await overlay.refresh();
      expect(overlay.stateOf('local_clients', dup.tempId), isNull);
    },
  );

  test('a record removed here disappears at once', () async {
    server.reachable = false;
    await engine.record(
      operationType: 'clients.delete',
      method: 'DELETE',
      endpoint: '/api/clients/1',
      body: null,
      preview: (_) => const OutboxPreview.delete(
        table: 'local_clients',
        key: 1,
        label: 'Client Borewell',
      ),
    );
    expect(await names(), isEmpty);
    expect(
      await reader.readOne<_Client>(
        'local_clients',
        keyColumn: 'id',
        key: 1,
        fromJson: _Client.fromJson,
      ),
      isNull,
    );
  });

  test(
    'readOne answers from the queue for a record the replica has not seen',
    () async {
      server.reachable = false;
      final acme = await createClient('Acme');
      final one = await reader.readOne<_Client>(
        'local_clients',
        keyColumn: 'id',
        key: acme.tempId,
        fromJson: _Client.fromJson,
      );
      expect(one?.name, 'Acme');
    },
  );

  test(
    'an old outbox file gains the new columns, and its rows are kept',
    () async {
      final dir = await Directory.systemTemp.createTemp('outbox-v2-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/paper_outbox.db';
      final old = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 2,
          onCreate: (db, _) async {
            await db.execute(
              '''CREATE TABLE client_outbox (seq INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL UNIQUE,
        operation_type TEXT NOT NULL, endpoint TEXT NOT NULL, method TEXT NOT NULL, payload_json TEXT NOT NULL,
        preview_json TEXT, status TEXT NOT NULL, created_at TEXT NOT NULL, retry_count INTEGER NOT NULL DEFAULT 0,
        next_attempt_at TEXT, last_error TEXT, server_response_json TEXT, server_id INTEGER, api_version INTEGER)''',
            );
            await db.insert('client_outbox', {
              'id': 'x1',
              'operation_type': 'create_challan',
              'endpoint': '/api/challans',
              'method': 'POST',
              'payload_json': '{}',
              'status': 'pending',
              'created_at': '2026-12-01T00:00:00Z',
            });
          },
        ),
      );
      await old.close();
      final store = await OutboxStore.openAt(path, factory: databaseFactoryFfi);
      final kept = await store.entry('x1');
      expect(kept?.status, OutboxStatus.pending);
      expect(kept?.previewTable, isNull);
      await store.db.close();
    },
  );

  testWidgets('a row shows a clock while it waits, red once refused', (
    tester,
  ) async {
    server.reachable = false;
    final acme = (await tester.runAsync(() => createClient('Acme')))!;
    await tester.runAsync(overlay.refresh);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PendingMark(
            table: 'local_clients',
            id: acme.tempId,
            overlay: overlay,
          ),
        ),
      ),
    );
    expect(
      find.byKey(ValueKey('pending-mark-waiting-local_clients-${acme.tempId}')),
      findsOneWidget,
    );

    server.reachable = true;
    server.clients[1] = {'id': 1, 'name': 'Acme'}; // the server has one already
    await tester.runAsync(() async {
      await engine.flushNow();
      await overlay.refresh();
    });
    await tester.pump();
    expect(find.text('Not saved'), findsOneWidget);
  });

  test(
    'after a fresh copy, writes sent before it leave the overlay — never '
    'painted over another record with the same id',
    () async {
      final gamma = await createClient('Gamma');
      await engine.drain();
      final store = OutboxStore(outboxDb);
      final sent = await store.awaitingReplica();
      expect(sent, [gamma.id]);

      // The server was rebuilt (a restore, an e2e run): its log restarts
      // lower, and id 500 is someone else now. The fresh copy says so.
      await replica.insert('local_clients', {
        'id': 500,
        'name': 'Other',
        'raw_payload_json': jsonEncode({'id': 500, 'name': 'Other'}),
      });
      cursor = 3;
      // Before: the queue's old answer still showed — over the real 500.
      expect(await names(), contains('500:Gamma'));

      // A write sent while the copy downloaded is not in the snapshot taken
      // before it, so it keeps showing until the copy catches up to it.
      final delta = await createClient('Delta');
      await engine.drain();

      await store.forgetChangeIds(sent);
      expect(await names(), ['1:Borewell', '500:Other', '501:Delta']);
      expect(await store.awaitingReplica(), [delta.id]);
    },
  );

  test(
    'clearing out sent writes keeps any a refused or waiting write still '
    'names (L20)',
    () async {
      final old = await createClient('Old');
      final parent = await createClient('Gamma');
      await engine.record(
        operationType: 'clients.update',
        method: 'PATCH',
        endpoint: '/api/nowhere/{ref:${parent.id}}', // refused: no such route
        body: {'logo': 'paper-file:${parent.id}'},
        preview: (_) => OutboxPreview.upsert(
          table: 'local_clients',
          key: parent.tempId,
          row: {'name': 'Gamma'},
          label: 'Client Gamma',
        ),
      );
      await engine.drain();
      final store = OutboxStore(outboxDb);
      await store.prune(DateTime.now().add(const Duration(days: 3)));
      expect(await store.entry(old.id), isNull); // sent, named by nothing
      expect((await store.entry(parent.id))?.serverId, 501);
    },
  );

  test(
    "the server's answer still shows under a later write that waits, after "
    'the copy has the first one',
    () async {
      final acme = await createClient('Acme');
      await engine.drain();
      server.reachable = false;
      await engine.record(
        operationType: 'clients.update',
        method: 'PATCH',
        endpoint: '/api/clients/{ref:${acme.id}}',
        body: {'name': 'Acme Ltd'},
        preview: (_) => OutboxPreview.upsert(
          table: 'local_clients',
          key: acme.tempId,
          // Read before the server answered: no code yet.
          row: {'id': acme.tempId, 'name': 'Acme Ltd', 'code': null},
          label: 'Client Acme Ltd',
        ),
      );
      Future<Object?> code() async =>
          (await overlay.rowsFor('local_clients'))['500']?.row?['code'];
      expect(await code(), 'C500');
      // The copy has the create; the edit still waits.
      await replica.insert('local_clients', {
        'id': 500,
        'name': 'Acme',
        'raw_payload_json': jsonEncode({'id': 500, 'name': 'Acme', 'code': 'C500'}),
      });
      cursor = 55;
      expect(await code(), 'C500');
    },
  );

  test('a later save that goes through keeps a refused one marked red (L21)',
      () async {
    server.clients[1] = {'id': 1, 'name': 'Borewell'};
    OutboxPreview edit(String name) => OutboxPreview.upsert(
          table: 'local_clients',
          key: 1,
          row: {'id': 1, 'name': name},
          label: 'Client $name',
        );
    await engine.record(
      operationType: 'clients.archive',
      method: 'PATCH',
      endpoint: '/api/nowhere/1',
      body: {},
      preview: (_) => edit('Borewell'),
    );
    await engine.record(
      operationType: 'clients.update',
      method: 'PATCH',
      endpoint: '/api/clients/1',
      body: {'name': 'Borewell Pumps'},
      preview: (_) => edit('Borewell Pumps'),
    );
    await engine.drain();
    await overlay.refresh();
    expect(overlay.stateOf('local_clients', 1), PendingState.refused);
    expect(overlay.rowOf('local_clients', 1)?.row?['name'], 'Borewell Pumps');
  });

  test('Send again goes under a new key, so the server looks again (L24)',
      () async {
    server.clients[1] = {'id': 1, 'name': 'Borewell'};
    final dup = await createClient('Borewell');
    await engine.drain();
    expect((await OutboxStore(outboxDb).entry(dup.id))?.status,
        OutboxStatus.conflict);

    // The other company is renamed; the person sends theirs again.
    server.clients[1] = {'id': 1, 'name': 'Borewell Old'};
    await engine.retry(dup.id);
    final keys = [
      for (final r in server.received)
        if (r.url.path == '/api/clients') r.headers['X-Idempotency-Key'],
    ];
    expect(keys, [dup.id, '${dup.id}:s1']);
    expect((await OutboxStore(outboxDb).entry(dup.id))?.status,
        OutboxStatus.synced);
  });
}
