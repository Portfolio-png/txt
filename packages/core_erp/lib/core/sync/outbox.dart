import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'api_version.dart';

/// Writes made where the server could not be reached, kept until it can be.
///
/// A worker on the shop floor creates a challan with no signal. The write is
/// recorded here with an id of its own, the screen shows it as pending, and it
/// is sent when the connection is back — with that id as its
/// `X-Idempotency-Key`, so however many times a lost answer makes it be sent,
/// the server applies it once (backend kernel/idempotency.js).
///
/// **Its own database file, not the replica's.** The replica is disposable —
/// a resync deletes it and the server rebuilds it — and the outbox holds the
/// only copy of work nobody has sent yet. In the same file, a routine resync
/// would have thrown unsent challans away.
///
/// States: `pending` (waiting its turn), `in_flight` (being sent; reset to
/// pending when the app reopens — safe, the key makes a resend harmless),
/// `synced` (the server has it; its answer is kept), `conflict` (the server
/// refused it, or whether it landed cannot be known — a person decides, nothing
/// is retried on its own).
class OutboxStatus {
  static const pending = 'pending';
  static const inFlight = 'in_flight';
  static const synced = 'synced';
  static const conflict = 'conflict';
}

class OutboxEntry {
  const OutboxEntry({
    required this.id,
    required this.seq,
    required this.operationType,
    required this.method,
    required this.endpoint,
    required this.payloadJson,
    required this.status,
    required this.createdAt,
    this.previewJson,
    this.retryCount = 0,
    this.nextAttemptAt,
    this.lastError,
    this.serverResponseJson,
    this.serverId,
    this.apiVersion = kApiVersionBeforeTagging,
    this.previewTable,
    this.previewKey,
    this.changeId,
  });

  final String id;

  /// Order of recording; the queue is sent strictly in this order.
  final int seq;
  final String operationType;
  final String method;

  /// May name another entry's server id as `{ref:<entry id>}`, filled in when
  /// this one is sent — an issue queued for a challan that was itself queued.
  final String endpoint;
  final String payloadJson;
  final String status;
  final DateTime createdAt;

  /// What a screen shows for this write until the server's answer replaces it.
  final String? previewJson;
  final int retryCount;
  final DateTime? nextAttemptAt;
  final String? lastError;
  final String? serverResponseJson;
  final int? serverId;

  /// The request shape this write was recorded in — sent as
  /// `X-Paper-Api-Version`, so a server updated since converts it
  /// (backend/kernel/api-versions.js). The recording build's version, never
  /// the sending build's: the payload is in the recording build's shape.
  final int apiVersion;

  /// The replica table and record key this write shows on until the replica
  /// holds it (Docs/architecture/18-local-first-writes.md); null for a write
  /// with nothing to show.
  final String? previewTable;
  final String? previewKey;

  /// How far the server's changelog had got once it applied this write
  /// (`X-Paper-Change-Id`). The replica holds the write once its cursor is
  /// here.
  final int? changeId;

  /// The id a record this write creates goes by until the server has
  /// numbered it: negative, so it can never be a server id.
  int get tempId => -seq;

  Map<String, dynamic>? get preview =>
      previewJson == null ? null : (jsonDecode(previewJson!) as Map).cast<String, dynamic>();

  static OutboxEntry fromRow(Map<String, Object?> row) => OutboxEntry(
        id: row['id']! as String,
        seq: row['seq']! as int,
        operationType: row['operation_type']! as String,
        method: row['method']! as String,
        endpoint: row['endpoint']! as String,
        payloadJson: row['payload_json']! as String,
        status: row['status']! as String,
        createdAt: DateTime.parse(row['created_at']! as String),
        previewJson: row['preview_json'] as String?,
        retryCount: (row['retry_count'] as int?) ?? 0,
        nextAttemptAt: row['next_attempt_at'] == null ? null : DateTime.parse(row['next_attempt_at']! as String),
        lastError: row['last_error'] as String?,
        serverResponseJson: row['server_response_json'] as String?,
        serverId: row['server_id'] as int?,
        apiVersion: (row['api_version'] as int?) ?? kApiVersionBeforeTagging,
        previewTable: row['preview_table'] as String?,
        previewKey: row['preview_key'] as String?,
        changeId: row['change_id'] as int?,
      );
}

class OutboxStore {
  OutboxStore(this.db);

  final Database db;

  static const List<String> schemaStatements = <String>[
    '''
    CREATE TABLE IF NOT EXISTS client_outbox (
      seq INTEGER PRIMARY KEY AUTOINCREMENT,
      id TEXT NOT NULL UNIQUE,
      operation_type TEXT NOT NULL,
      endpoint TEXT NOT NULL,
      method TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      preview_json TEXT,
      status TEXT NOT NULL CHECK (status IN ('pending', 'in_flight', 'synced', 'conflict')),
      created_at TEXT NOT NULL,
      retry_count INTEGER NOT NULL DEFAULT 0,
      next_attempt_at TEXT,
      last_error TEXT,
      server_response_json TEXT,
      server_id INTEGER,
      api_version INTEGER,
      preview_table TEXT,
      preview_key TEXT,
      change_id INTEGER
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_outbox_status ON client_outbox(status, seq)',
    'CREATE INDEX IF NOT EXISTS idx_outbox_preview ON client_outbox(preview_table, seq)',
    _filesTable,
  ];

  /// The bytes a write carries that are not JSON — a photo and its small
  /// copy — kept with it until it is sent, so they survive a restart.
  static const String _filesTable = '''
    CREATE TABLE IF NOT EXISTS client_outbox_files (
      entry_id TEXT NOT NULL,
      name TEXT NOT NULL,
      bytes BLOB NOT NULL,
      PRIMARY KEY (entry_id, name)
    )
    ''';

  /// The outbox file's format. A new install gets [schemaStatements] as they
  /// stand; an older file is brought up by [upgrades], step by step.
  static const int schemaVersion = 4;

  /// What turns a file at version N-1 into version N.
  ///
  /// **ADD ONLY** (Docs/architecture/14-offline-data-and-versions.md). This
  /// file is the only copy of work nobody has sent, so a step may add a
  /// column, a table or an index — never drop, rename, rebuild or delete.
  /// [checkAdditive] refuses anything else, here and in a test. A new column
  /// is nullable or has a default: rows written by the older build have none.
  /// Every new column also goes into [schemaStatements] for new installs.
  static const Map<int, List<String>> upgrades = <int, List<String>>{
    2: <String>['ALTER TABLE client_outbox ADD COLUMN api_version INTEGER'],
    // Local-first writes (doc 18): what each write shows on, and when the
    // replica holds it.
    3: <String>[
      'ALTER TABLE client_outbox ADD COLUMN preview_table TEXT',
      'ALTER TABLE client_outbox ADD COLUMN preview_key TEXT',
      'ALTER TABLE client_outbox ADD COLUMN change_id INTEGER',
      'CREATE INDEX IF NOT EXISTS idx_outbox_preview ON client_outbox(preview_table, seq)',
    ],
    // Photos in the queue (doc 18): their bytes beside their write.
    4: <String>[_filesTable],
  };

  static final List<RegExp> _additive = <RegExp>[
    RegExp(r'^ALTER\s+TABLE\s+\w+\s+ADD\s+COLUMN\s+\w+\s', caseSensitive: false),
    RegExp(r'^CREATE\s+TABLE\s+IF\s+NOT\s+EXISTS\s', caseSensitive: false),
    RegExp(r'^CREATE\s+(UNIQUE\s+)?INDEX\s+IF\s+NOT\s+EXISTS\s', caseSensitive: false),
  ];

  /// Throws unless [statement] only adds.
  static void checkAdditive(String statement) {
    final text = statement.trim();
    if (!_additive.any((pattern) => pattern.hasMatch(text)) || text.contains(';')) {
      throw StateError('An outbox upgrade may only add a column, table or index: $text');
    }
  }

  /// How many backups of an outbox taken before an upgrade are kept.
  static const int keepBackups = 3;

  /// This user's outbox, beside (not inside) their replica.
  static Future<OutboxStore> open(String namespace) async {
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }
    final directory = await getApplicationSupportDirectory();
    final path = p.join(directory.path, 'outbox', namespace, 'paper_outbox.db');
    return openAt(path);
  }

  /// The outbox at [path], brought up to [schemaVersion] — after a copy of
  /// the file as it was is taken, so an upgrade that goes wrong in a way the
  /// transaction cannot undo still leaves the unsent work on disk.
  static Future<OutboxStore> openAt(
    String path, {
    DatabaseFactory? factory,
    DateTime Function()? clock,
  }) async {
    final opener = factory ?? databaseFactory;
    await Directory(p.dirname(path)).create(recursive: true);
    if (File(path).existsSync()) {
      await _backupBeforeUpgrade(opener, path, (clock ?? DateTime.now)());
    }
    final db = await opener.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        onCreate: (db, _) async {
          for (final statement in schemaStatements) {
            await db.execute(statement);
          }
        },
        onUpgrade: (db, from, to) async {
          for (var step = from + 1; step <= to; step++) {
            for (final statement in upgrades[step] ?? const <String>[]) {
              await _applyAdditive(db, statement);
            }
          }
        },
        // An older build opening a newer file: keep everything. The steps
        // only added, so the older build's columns are all still there, and
        // when the newer build opens it again its steps find their columns
        // and skip them.
        onDowngrade: (db, from, to) async {},
      ),
    );
    final store = OutboxStore(db);
    await store.recover();
    return store;
  }

  /// Runs one add-only step, and only once: a column that is already there
  /// (a file an older build reopened, then a newer build again) is skipped.
  static Future<void> _applyAdditive(DatabaseExecutor db, String statement) async {
    checkAdditive(statement);
    final addColumn = RegExp(r'^ALTER\s+TABLE\s+(\w+)\s+ADD\s+COLUMN\s+(\w+)', caseSensitive: false)
        .firstMatch(statement.trim());
    if (addColumn != null) {
      final columns = await db.rawQuery('PRAGMA table_info(${addColumn.group(1)})');
      if (columns.any((c) => '${c['name']}'.toLowerCase() == addColumn.group(2)!.toLowerCase())) {
        return;
      }
    }
    await db.execute(statement);
  }

  /// A consistent copy (VACUUM INTO) of an outbox about to be upgraded, in
  /// `backups/` beside it; the oldest beyond [keepBackups] are removed. A
  /// failed copy does not stop the upgrade: the steps only add, in one
  /// transaction, and an outbox that will not open would leave every unsent
  /// write unsent.
  static Future<void> _backupBeforeUpgrade(DatabaseFactory opener, String path, DateTime now) async {
    Database? db;
    try {
      db = await opener.openDatabase(path);
      final rows = await db.rawQuery('PRAGMA user_version');
      final version = rows.isEmpty ? 0 : (rows.first.values.first as int? ?? 0);
      if (version <= 0 || version >= schemaVersion) return;
      final folder = Directory(p.join(p.dirname(path), 'backups'));
      await folder.create(recursive: true);
      final stamp = now.toUtc().toIso8601String().replaceAll(RegExp(r'[^0-9]'), '').substring(0, 14);
      final target = p.join(folder.path, 'paper_outbox.v$version.$stamp.db');
      if (File(target).existsSync()) return;
      await db.execute('VACUUM INTO ?', <Object?>[target]);
      final kept = folder
          .listSync()
          .whereType<File>()
          .where((f) => p.basename(f.path).startsWith('paper_outbox.v'))
          .toList()
        ..sort((a, b) => p.basename(b.path).split('.')[2].compareTo(p.basename(a.path).split('.')[2]));
      for (final old in kept.skip(keepBackups)) {
        await old.delete();
      }
    } catch (error) {
      debugPrint('Outbox backup before upgrade failed, upgrading anyway: $error');
    } finally {
      await db?.close();
    }
  }

  /// A send cut off by the app closing goes back in the queue. Sending it again
  /// is safe: its key makes the server answer, not apply, a second time.
  Future<void> recover() async {
    await db.update('client_outbox', <String, Object?>{'status': OutboxStatus.pending},
        where: 'status = ?', whereArgs: <Object?>[OutboxStatus.inFlight]);
  }

  Future<OutboxEntry> add({
    required String id,
    required String operationType,
    required String method,
    required String endpoint,
    required String payloadJson,
    String? previewJson,
    required DateTime now,
    int apiVersion = kPaperApiVersion,
    String? previewTable,
    String? previewKey,
    Map<String, Uint8List> files = const {},
  }) async {
    await db.transaction((txn) async {
      await _insert(txn, id: id, operationType: operationType, method: method,
          endpoint: endpoint, payloadJson: payloadJson, previewJson: previewJson,
          now: now, apiVersion: apiVersion, previewTable: previewTable, previewKey: previewKey);
      for (final file in files.entries) {
        await txn.insert('client_outbox_files', <String, Object?>{
          'entry_id': id,
          'name': file.key,
          'bytes': file.value,
        });
      }
    });
    return (await entry(id))!;
  }

  static Future<void> _insert(
    DatabaseExecutor db, {
    required String id,
    required String operationType,
    required String method,
    required String endpoint,
    required String payloadJson,
    required String? previewJson,
    required DateTime now,
    required int apiVersion,
    required String? previewTable,
    required String? previewKey,
  }) async {
    await db.insert('client_outbox', <String, Object?>{
      'api_version': apiVersion,
      'preview_table': previewTable,
      'preview_key': previewKey,
      'id': id,
      'operation_type': operationType,
      'method': method,
      'endpoint': endpoint,
      'payload_json': payloadJson,
      'preview_json': previewJson,
      'status': OutboxStatus.pending,
      'created_at': now.toUtc().toIso8601String(),
    });
  }

  /// The bytes [entryId] carries under [name], or null.
  Future<Uint8List?> file(String entryId, String name) async {
    final rows = await db.query('client_outbox_files',
        columns: const <String>['bytes'],
        where: 'entry_id = ? AND name = ?', whereArgs: <Object?>[entryId, name], limit: 1);
    if (rows.isEmpty) return null;
    final bytes = rows.first['bytes'];
    return bytes is Uint8List ? bytes : (bytes is List<int> ? Uint8List.fromList(bytes) : null);
  }

  /// Bytes nothing will send any more: their write was sent or given up.
  Future<void> dropSentFiles() => db.delete('client_outbox_files',
      where: "entry_id NOT IN (SELECT id FROM client_outbox WHERE status != 'synced')");

  Future<OutboxEntry?> entry(String id) async {
    final rows = await db.query('client_outbox', where: 'id = ?', whereArgs: <Object?>[id], limit: 1);
    return rows.isEmpty ? null : OutboxEntry.fromRow(rows.first);
  }

  /// The oldest entry still to send, or null.
  Future<OutboxEntry?> head() async {
    final rows = await db.query('client_outbox',
        where: 'status IN (?, ?)', whereArgs: <Object?>[OutboxStatus.pending, OutboxStatus.inFlight],
        orderBy: 'seq ASC', limit: 1);
    return rows.isEmpty ? null : OutboxEntry.fromRow(rows.first);
  }

  /// Everything a person still needs to see: waiting, or refused.
  Future<List<OutboxEntry>> unsettled({String? operationType}) async {
    final rows = await db.query('client_outbox',
        where: 'status != ?${operationType == null ? '' : ' AND operation_type = ?'}',
        whereArgs: <Object?>[OutboxStatus.synced, if (operationType != null) operationType],
        orderBy: 'seq ASC');
    return rows.map(OutboxEntry.fromRow).toList(growable: false);
  }

  /// The entry that recorded the record now going by [tempId], or null.
  Future<OutboxEntry?> byTempId(int tempId) async {
    if (tempId >= 0) return null;
    final rows = await db.query('client_outbox', where: 'seq = ?', whereArgs: <Object?>[-tempId], limit: 1);
    return rows.isEmpty ? null : OutboxEntry.fromRow(rows.first);
  }

  /// Every write that shows on [table], oldest first.
  Future<List<OutboxEntry>> showingOn(String table) async {
    final rows = await db.query('client_outbox',
        where: 'preview_table = ?', whereArgs: <Object?>[table], orderBy: 'seq ASC');
    return rows.map(OutboxEntry.fromRow).toList(growable: false);
  }

  /// Every write that shows on some table, oldest first.
  Future<List<OutboxEntry>> showing() async {
    final rows = await db.query('client_outbox', where: 'preview_table IS NOT NULL', orderBy: 'seq ASC');
    return rows.map(OutboxEntry.fromRow).toList(growable: false);
  }

  /// Temporary id → server id, for every create the server has numbered.
  Future<Map<int, int>> numbered() async {
    final rows = await db.query('client_outbox',
        columns: const <String>['seq', 'server_id'], where: 'server_id IS NOT NULL');
    return <int, int>{for (final r in rows) -(r['seq']! as int): r['server_id']! as int};
  }

  Future<void> update(String id, Map<String, Object?> values) =>
      db.update('client_outbox', values, where: 'id = ?', whereArgs: <Object?>[id]);

  Future<void> delete(String id) async {
    await db.delete('client_outbox', where: 'id = ?', whereArgs: <Object?>[id]);
    await db.delete('client_outbox_files', where: 'entry_id = ?', whereArgs: <Object?>[id]);
  }

  /// Synced entries are kept a day for their answers, then dropped — but
  /// never one older than a write still unsent, which may name it by
  /// `{ref:}` (a Mac offline for more than a day).
  Future<void> prune(DateTime now) async {
    await db.delete('client_outbox',
        where: "status = ? AND created_at < ? AND seq < COALESCE((SELECT MIN(seq) FROM client_outbox WHERE status != 'synced'), 9223372036854775807)",
        whereArgs: <Object?>[OutboxStatus.synced, now.subtract(const Duration(days: 1)).toUtc().toIso8601String()]);
    await dropSentFiles();
  }
}

/// Sends the outbox, oldest first, one at a time.
class OutboxSyncEngine {
  OutboxSyncEngine({
    required this.store,
    required http.Client client,
    required String baseUrl,
    DateTime Function()? now,
    Duration requestTimeout = const Duration(seconds: 20),
    Map<String, OutboxRunner> runners = const {},
    http.Client? uploadClient,
  })  : _client = client,
        _baseUrl = baseUrl.replaceFirst(RegExp(r'/$'), ''),
        _now = now ?? DateTime.now,
        _timeout = requestTimeout,
        _runners = runners,
        _uploadClient = uploadClient ?? http.Client();

  final OutboxStore store;
  final http.Client _client;

  /// Writes of these kinds are more than one request (a photo: intent, its
  /// bytes to storage, complete); the runner makes them at send time and
  /// answers with the last.
  final Map<String, OutboxRunner> _runners;

  /// For a runner's requests that leave the Paper server — a presigned
  /// storage URL, where a sign-in header would break the signature.
  final http.Client _uploadClient;
  final String _baseUrl;
  final DateTime Function() _now;
  final Duration _timeout;

  final StreamController<void> _changes = StreamController<void>.broadcast();
  Timer? _retryTimer;
  Future<void>? _draining;
  bool _again = false;

  /// Something in the outbox moved — a screen showing pending work re-reads.
  Stream<void> get changes => _changes.stream;

  static final Random _random = Random.secure();

  /// A version 4 UUID.
  static String newId() {
    final b = List<int>.generate(16, (_) => _random.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    String hex(int from, int to) => b.sublist(from, to).map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
  }

  /// Exponential: 1, 2, 4, 8, 16, then 30 seconds.
  static Duration backoff(int attempt) =>
      Duration(seconds: min(30, 1 << max(0, min(attempt - 1, 5))));

  /// Records a write and tries to send it (and anything older) at once.
  /// Returns the entry as it stands after that try: synced if the server took
  /// it, pending if it could not be reached, conflict if it refused.
  Future<OutboxEntry> submit({
    required String operationType,
    required String method,
    required String endpoint,
    required Object? body,
    Map<String, dynamic>? preview,
    String? id,
  }) async {
    final entry = await store.add(
      id: id ?? newId(),
      operationType: operationType,
      method: method,
      endpoint: endpoint,
      payloadJson: jsonEncode(body),
      previewJson: preview == null ? null : jsonEncode(preview),
      now: _now(),
    );
    _changed();
    await drain();
    return (await store.entry(entry.id))!;
  }

  /// Records a write and returns at once; it is sent in the background
  /// (Docs/architecture/18-local-first-writes.md). The Save button does not
  /// wait for the server: [preview] says what the screens show meanwhile,
  /// given the temporary id a record this write creates goes by.
  Future<OutboxEntry> record({
    required String operationType,
    required String method,
    required String endpoint,
    required Object? body,
    OutboxPreview Function(int tempId)? preview,
    String? id,
    Map<String, Uint8List> files = const {},
  }) async {
    var entry = await store.add(
      id: id ?? newId(),
      operationType: operationType,
      method: method,
      endpoint: endpoint,
      payloadJson: jsonEncode(body),
      now: _now(),
      files: files,
    );
    final shown = preview?.call(entry.tempId);
    if (shown != null) {
      await store.update(entry.id, <String, Object?>{
        'preview_table': shown.table,
        'preview_key': '${shown.key}',
        'preview_json': jsonEncode(shown.toJson()),
      });
      entry = (await store.entry(entry.id))!;
    }
    _changed();
    unawaited(drain());
    return entry;
  }

  /// [id] as it goes in an endpoint: a server id as it is; a temporary one
  /// as `{ref:<entry>}`, filled in with the server's id when sent — or that
  /// id already, if the server has numbered it.
  Future<String> pathId(int id) async => '${await bodyId(id)}';

  /// [id] as it goes in a JSON body: see [pathId].
  Future<Object> bodyId(int id) async {
    if (id >= 0) return id;
    final entry = await store.byTempId(id);
    if (entry == null) throw StateError('Record $id is not in the outbox.');
    return entry.serverId ?? '{ref:${entry.id}}';
  }

  /// Sends what is due, oldest first. One drain at a time; a call during one
  /// asks for another pass after it.
  Future<void> drain() {
    final running = _draining;
    if (running != null) {
      _again = true;
      return running;
    }
    final run = _drainLoop().whenComplete(() => _draining = null);
    _draining = run;
    return run;
  }

  Future<void> _drainLoop() async {
    do {
      _again = false;
      while (!_disposed) {
        final head = await store.head();
        if (head == null) break;
        final due = head.nextAttemptAt;
        if (due != null && due.isAfter(_now())) {
          // The head is backing off. Nothing behind it may go first: that would
          // send writes out of the order they were made.
          _scheduleRetry(due.difference(_now()));
          break;
        }
        final bool carryOn;
        try {
          carryOn = await _send(head);
        } catch (_) {
          // Signed out while it was out: the store may be closed under it.
          // The entry is still in flight on disk; recover() puts it back.
          if (_disposed) break;
          rethrow;
        }
        _changed();
        if (!carryOn) break;
      }
    } while (_again);
  }

  void _scheduleRetry(Duration after) {
    if (_disposed) return;
    _retryTimer?.cancel();
    _retryTimer = Timer(after, () => drain());
  }

  /// Sends one entry. Returns whether the queue may move on to the next.
  Future<bool> _send(OutboxEntry entry) async {
    final resolved = await _resolve(entry);
    if (resolved == null) return true; // marked conflict by _resolve
    final (endpoint, payload) = resolved;
    await store.update(entry.id, <String, Object?>{'status': OutboxStatus.inFlight});

    Future<http.Response> call(String method, String path, String? body, {String? key}) async {
      final request = http.Request(method, Uri.parse('$_baseUrl$path'))
        ..headers['Content-Type'] = 'application/json'
        // The shape it was recorded in; the server converts an older one.
        ..headers[kApiVersionHeader] = '${entry.apiVersion}'
        // When it was saved, not when it arrived (backend occurredAtOf).
        ..headers['X-Paper-Occurred-At'] = entry.createdAt.toUtc().toIso8601String();
      if (key != null) request.headers['X-Idempotency-Key'] = key;
      // No body is no body: the JSON text `null` is refused by the server's
      // parser (it takes objects and arrays) — a queued DELETE was.
      if (body != null && body != 'null') request.body = body;
      return http.Response.fromStream(await _client.send(request).timeout(_timeout));
    }

    http.Response response;
    try {
      final runner = _runners[entry.operationType];
      response = runner == null
          ? await call(entry.method, endpoint, payload, key: entry.id)
          : await runner(OutboxRun(
              entry: entry,
              endpoint: endpoint,
              body: _decode(payload),
              file: (name) => store.file(entry.id, name),
              send: (method, path, body, {key}) =>
                  call(method, path, body == null ? null : jsonEncode(body), key: key),
              upload: (url, headers, bytes) =>
                  _uploadClient.put(url, headers: headers, body: bytes).timeout(_uploadTimeout),
            ));
    } catch (error) {
      // Never reached the server, or its answer never reached us. Either way
      // the same key goes again later, and the server sorts out which.
      await _later(entry, 'The server could not be reached.');
      return false;
    }

    final status = response.statusCode;
    final answer = _decode(response.body);
    final changeId = int.tryParse(response.headers['x-paper-change-id'] ?? '');
    final code = answer is Map ? '${answer['code'] ?? ''}' : '';
    if (status >= 200 && status < 300) {
      await store.update(entry.id, <String, Object?>{
        'status': OutboxStatus.synced,
        'server_response_json': response.body,
        'server_id': serverIdOf(answer),
        'change_id': changeId,
        'last_error': null,
      });
      if (_runners.containsKey(entry.operationType)) await store.dropSentFiles();
      return true;
    }
    if (status == 409 && code == 'idempotency_already_applied') {
      // Applied once; its answer was lost in a server restart. It is done —
      // but nothing queued after it can learn its id.
      await store.update(entry.id, <String, Object?>{
        'status': OutboxStatus.synced,
        'last_error': 'Applied on the server; its answer was not kept.',
      });
      return true;
    }
    if (status == 409 && code == 'idempotency_in_progress') {
      await _later(entry, 'The server is still applying this.');
      return false;
    }
    if (status == 409 && code == 'api_version_ahead') {
      // Recorded by an app newer than the server (a release not deployed
      // yet, or rolled back). Not the write's fault and not a person's
      // decision: it waits, in order, for the server to be updated.
      await _later(entry, 'Waiting for the server to be updated — this app is newer than it.');
      return false;
    }
    if (status == 401 || status >= 500) {
      // A server failure, or a session to renew: not this write's fault, and
      // nothing behind it should overtake it.
      await _later(
        entry,
        status == 401
            ? 'Signed out; waiting for a sign-in.'
            // A runner's step says why it goes again (storage refused the bytes).
            : answer is Map && answer['error'] is String
            ? '${answer['error']}'
            : 'The server failed ($status).',
      );
      return false;
    }
    // Refused: insufficient stock, a rule broken, a key reused, an outcome the
    // server cannot vouch for. A person decides; it is never retried alone.
    await store.update(entry.id, <String, Object?>{
      'status': OutboxStatus.conflict,
      'last_error': answer is Map ? '${answer['error'] ?? 'Refused ($status).'}' : 'Refused ($status).',
      'server_response_json': response.body,
      'change_id': changeId,
    });
    return true;
  }

  Future<void> _later(OutboxEntry entry, String reason) async {
    final attempt = entry.retryCount + 1;
    final wait = backoff(attempt);
    await store.update(entry.id, <String, Object?>{
      'status': OutboxStatus.pending,
      'retry_count': attempt,
      'next_attempt_at': _now().add(wait).toUtc().toIso8601String(),
      'last_error': reason,
    });
    _scheduleRetry(wait);
  }

  static final RegExp _ref = RegExp(r'\{ref:([^}]+)\}');

  static final RegExp _wholeRef = RegExp(r'^\{ref:([^}]+)\}$');

  static final RegExp _localFileRef = RegExp(r'^paper-file:(.+)$');

  /// What a record's file field (a logo, a photo) carries while its file
  /// waits in the queue: drawn from this computer's copy
  /// ([FileCache] keeps the bytes under this same text), and filled in with
  /// the file's link when the record's save is sent — the upload entry,
  /// recorded first, has gone by then (GenericUploadStep).
  static String localFile(String entryId) => 'paper-file:$entryId';

  /// Whether [value] names a file still waiting in the queue.
  static bool isLocalFile(String value) => value.startsWith('paper-file:');

  /// Fills in every `{ref:<entry>}` — in the endpoint, and as a whole string
  /// value anywhere in the JSON body (where it becomes the number) — with
  /// that entry's server id. Null, and this entry marked conflict, when an
  /// entry it depends on was refused or its id is not known.
  Future<(String, String)?> _resolve(OutboxEntry entry) async {
    final ids = <String, int>{};
    String? problem;
    Future<int?> idOf(String parentId) async {
      if (ids.containsKey(parentId)) return ids[parentId];
      final parent = await store.entry(parentId);
      final id = parent?.serverId;
      if (parent == null || parent.status == OutboxStatus.conflict || id == null) {
        problem ??= parent?.status == OutboxStatus.conflict
            ? 'Depends on a write the server refused.'
            : 'Depends on a write whose server id is not known.';
        return null;
      }
      return ids[parentId] = id;
    }

    // A file sent before this entry: its link, from the upload's answer.
    Future<String?> linkOf(String parentId) async {
      final parent = await store.entry(parentId);
      Object? answer;
      try {
        answer = parent?.serverResponseJson == null ? null : jsonDecode(parent!.serverResponseJson!);
      } catch (_) {}
      final url = answer is Map ? answer['url'] : null;
      if (parent == null ||
          parent.status != OutboxStatus.synced ||
          url is! String ||
          url.isEmpty) {
        problem ??= parent?.status == OutboxStatus.conflict
            ? 'Its file was refused by the server.'
            : 'Its file has not been stored.';
        return null;
      }
      return url;
    }

    var endpoint = entry.endpoint;
    for (final match in _ref.allMatches(entry.endpoint)) {
      final id = await idOf(match.group(1)!);
      if (id != null) endpoint = endpoint.replaceFirst(match.group(0)!, '$id');
    }

    var payload = entry.payloadJson;
    if (payload.contains('{ref:') || payload.contains('paper-file:')) {
      Future<Object?> walk(Object? value) async {
        if (value is String) {
          final file = _localFileRef.firstMatch(value);
          if (file != null) return await linkOf(file.group(1)!);
          final m = _wholeRef.firstMatch(value);
          return m == null ? value : await idOf(m.group(1)!);
        }
        if (value is List) return [for (final v in value) await walk(v)];
        if (value is Map) {
          return <String, Object?>{for (final e in value.entries) '${e.key}': await walk(e.value)};
        }
        return value;
      }

      payload = jsonEncode(await walk(jsonDecode(payload)));
    }

    if (problem != null) {
      await store.update(entry.id, <String, Object?>{'status': OutboxStatus.conflict, 'last_error': problem});
      return null;
    }
    return (endpoint, payload);
  }

  /// Sends a refused entry again — after the worker has seen why.
  Future<void> retry(String id) async {
    await store.update(id, <String, Object?>{
      'status': OutboxStatus.pending, 'next_attempt_at': null, 'last_error': null,
    });
    _changed();
    await drain();
  }

  /// "Flush now": what is waiting is sent at once instead of when its backoff
  /// ends — a person has just seen the connection is back. Conflicts are left
  /// alone: those wait for a person's decision about each one, not a button.
  Future<void> flushNow() async {
    await store.db.update(
      'client_outbox',
      <String, Object?>{'next_attempt_at': null},
      where: 'status = ?',
      whereArgs: <Object?>[OutboxStatus.pending],
    );
    _retryTimer?.cancel();
    _retryTimer = null;
    await drain();
  }

  /// Gives a write up. Its id is never sent again.
  Future<void> discard(String id) async {
    await store.delete(id);
    _changed();
  }

  bool _disposed = false;

  /// Tells listeners the queue moved — unless this engine is gone (a sign-out
  /// while a background send was still out).
  void _changed() {
    if (!_disposed) _changes.add(null);
  }

  /// A photo's bytes go out on a link that may be slow: more time than an
  /// API call.
  Duration get _uploadTimeout => _timeout * 3;

  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    _changes.close();
  }

  static Object? _decode(String body) {
    try {
      return jsonDecode(body);
    } catch (_) {
      return null;
    }
  }

  /// The id of the record a write made, from the usual envelopes:
  /// `{challan: {id}}`, `{data: {id}}`, `{order: {id}}`, or the first object
  /// value that has one.
  static int? serverIdOf(Object? answer) {
    if (answer is! Map) return null;
    for (final value in answer.values) {
      if (value is Map) {
        final id = idIn(value);
        if (id != null) return id;
      }
    }
    return null;
  }

  /// A record's id as a number, also when its payload carries it as text —
  /// a die's and a machine's answer (`{die: {id: '503'}}`): read as a
  /// number only, a die made offline was never numbered and the part
  /// linking it waited on it for ever.
  static int? idIn(Map<dynamic, dynamic> record) => switch (record['id']) {
    final num n => n.toInt(),
    final String s => int.tryParse(s.trim()),
    _ => null,
  };
}

/// What a recorded write shows on screen until the replica holds it: one
/// record of one replica table, as the replica's own payload (`row`), or its
/// removal. [label] names it where a person reads the queue (the Action
/// Center's Not saved list).
class OutboxPreview {
  const OutboxPreview.upsert({
    required this.table,
    required this.key,
    required Map<String, dynamic> this.row,
    required this.label,
    this.answerIsRecord = true,
  }) : op = 'upsert';

  const OutboxPreview.delete({
    required this.table,
    required this.key,
    required this.label,
  })  : op = 'delete',
        row = null,
        answerIsRecord = false;

  final String table;
  final Object key;
  final String op;
  final Map<String, dynamic>? row;
  final String label;

  /// Whether the server answers this write with the record [row] is — an
  /// item save answers with the item. False when it answers with something
  /// else (a person added to a company answers with the person, a raw plan
  /// with the plan): then the answer is never laid over [row].
  final bool answerIsRecord;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'op': op,
        'label': label,
        if (row != null) 'row': row,
        if (!answerIsRecord) 'answer': false,
      };
}

/// Makes one write that is more than one request, when it is sent: a photo
/// (intent → its bytes to storage → complete). Answers with the response the
/// queue judges the write by — 2xx done, 5xx / 401 later, other refusals a
/// person's decision; a step that only failed on the way (storage did not
/// take the bytes) answers 503 so the whole write goes again later. Throws
/// when the server could not be reached.
typedef OutboxRunner = Future<http.Response> Function(OutboxRun run);

/// What a runner has to work with.
class OutboxRun {
  const OutboxRun({
    required this.entry,
    required this.endpoint,
    required this.body,
    required this.file,
    required this.send,
    required this.upload,
  });

  final OutboxEntry entry;

  /// The entry's endpoint and body with every `{ref:}` filled in.
  final String endpoint;
  final Object? body;

  /// The bytes the entry carries under a name (`photo`, `thumb`).
  final Future<Uint8List?> Function(String name) file;

  /// A request to the Paper server, signed in. [key]: an `X-Idempotency-Key`
  /// for the step that commits, so a lost answer is answered again rather
  /// than applied twice — one per attempt at that step, built from the
  /// entry's id.
  final Future<http.Response> Function(String method, String path, Object? body, {String? key}) send;

  /// A PUT of [bytes] to a presigned URL outside the Paper server.
  final Future<http.Response> Function(Uri url, Map<String, String> headers, Uint8List bytes) upload;
}
