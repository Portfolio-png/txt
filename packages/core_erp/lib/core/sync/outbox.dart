import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../database/pii_vault.dart';
import 'api_version.dart';
import 'upload_progress.dart';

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

/// Thrown by [OutboxSyncEngine.retry] when retrying an older full-record save
/// would overwrite a newer save already queued or synced for the same record.
class StaleOutboxRetryException implements Exception {
  const StaleOutboxRetryException({
    required this.entry,
    required this.newer,
  });

  final OutboxEntry entry;
  final OutboxEntry newer;

  @override
  String toString() =>
      'A newer save for this record was already recorded; retrying this older save could overwrite it. Discard this draft or edit the current record instead.';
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
    this.sendRound = 0,
    this.serverFailures = 0,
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

  /// How many times a person has pressed Send again on it. Each press sends
  /// under a new idempotency key ([idempotencyKey]): under the old one the
  /// server replays the refusal it kept, without looking again (L24).
  final int sendRound;

  /// The `X-Idempotency-Key` it goes under: its id, the same for every
  /// automatic retry (the server then applies it once), and a new one each
  /// time a person sends it again.
  String get idempotencyKey => sendRound == 0 ? id : '$id:s$sendRound';

  /// How many times in a row the server ran this write and failed on it with
  /// its own 500 (L31). One the server fails on every time would hold its
  /// lane forever; after [OutboxSyncEngine.serverFailuresBeforeRefusal] it
  /// is a refusal a person decides on instead.
  final int serverFailures;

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
        sendRound: (row['send_round'] as int?) ?? 0,
        serverFailures: (row['server_failures'] as int?) ?? 0,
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
      change_id INTEGER,
      send_round INTEGER NOT NULL DEFAULT 0,
      server_failures INTEGER NOT NULL DEFAULT 0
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
  static const int schemaVersion = 6;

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
    // Send again under a new idempotency key (L24).
    5: <String>['ALTER TABLE client_outbox ADD COLUMN send_round INTEGER NOT NULL DEFAULT 0'],
    // A save the server fails on every time stops holding the queue (L31).
    6: <String>['ALTER TABLE client_outbox ADD COLUMN server_failures INTEGER NOT NULL DEFAULT 0'],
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

  /// Sent writes the overlay still shows until the replica's cursor reaches
  /// the changelog id the server answered with.
  Future<List<String>> awaitingReplica() async => <String>[
        for (final row in await db.query('client_outbox',
            columns: const <String>['id'],
            where: "status = 'synced' AND change_id IS NOT NULL"))
          row['id']! as String,
      ];

  /// Forgets where in the changelog [ids] landed, so the overlay stops showing
  /// them. For after a fresh copy: it already holds every write sent before
  /// it was taken — or those ids belong to a changelog the server no longer
  /// has (a wipe or a restore), where the new copy's cursor would read them as
  /// not reached yet and paint them over whatever now has that id.
  Future<void> forgetChangeIds(List<String> ids) async {
    for (var i = 0; i < ids.length; i += 500) {
      final part = ids.sublist(i, i + 500 > ids.length ? ids.length : i + 500);
      await db.update('client_outbox', <String, Object?>{'change_id': null},
          where: 'id IN (${List.filled(part.length, '?').join(',')})',
          whereArgs: part);
    }
  }

  /// Whether a write still unsent or refused names [id] (by `{ref:}` or
  /// `paper-file:`, in its endpoint or body): its answer is still needed.
  Future<bool> isNamed(String id) async => (await db.rawQuery(
        "SELECT 1 FROM client_outbox WHERE status != 'synced' AND id != ? AND "
        '(instr(payload_json, ?) > 0 OR instr(endpoint, ?) > 0) LIMIT 1',
        <Object?>[id, id, id],
      )).isNotEmpty;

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

  /// Every entry currently waiting or mid-flight, oldest first.
  Future<List<OutboxEntry>> active() async {
    final rows = await db.query(
      'client_outbox',
      where: 'status IN (?, ?)',
      whereArgs: <Object?>[OutboxStatus.pending, OutboxStatus.inFlight],
      orderBy: 'seq ASC',
    );
    return rows.map(OutboxEntry.fromRow).toList(growable: false);
  }

  /// If a newer non-conflicted write already touched [entry]'s record,
  /// returns that newer entry so retrying [entry] cannot overwrite it.
  Future<OutboxEntry?> newerSaveFor(OutboxEntry entry) async {
    final table = entry.previewTable;
    final key = entry.previewKey;
    if (table == null || key == null || key.isEmpty) return null;
    final keys = <String>{key};
    final numeric = int.tryParse(key);
    if (numeric != null && numeric < 0) {
      final serverId = (await numbered())[numeric];
      if (serverId != null) keys.add('$serverId');
    }
    final placeholders = List.filled(keys.length, '?').join(',');
    final rows = await db.query(
      'client_outbox',
      where: 'seq > ? AND preview_table = ? AND preview_key IN ($placeholders) AND status != ?',
      whereArgs: <Object?>[entry.seq, table, ...keys, OutboxStatus.conflict],
      orderBy: 'seq ASC',
      limit: 1,
    );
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

  /// Every write that shows on [table], oldest first — either directly or as a
  /// secondary effect (`also`) inside its preview.
  Future<List<OutboxEntry>> showingOn(String table) async {
    final rows = await db.query('client_outbox',
        where: 'preview_table = ? OR preview_json LIKE ?',
        whereArgs: <Object?>[table, '%"table":"$table"%'],
        orderBy: 'seq ASC');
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
  /// never one a write still unsent or refused names, by `{ref:}` or
  /// `paper-file:`, in its endpoint or body: its answer is that write's server
  /// id or file link (a Mac offline for more than a day, a refusal fixed
  /// next week). L20: this kept the opposite — the newer entries — and
  /// dropped exactly those parents. Nor one newer than a refusal of the same
  /// record ([newerSaveFor] needs it, L32).
  Future<void> prune(DateTime now) async {
    await db.delete('client_outbox',
        where: "status = ? AND created_at < ? AND NOT EXISTS ("
            "SELECT 1 FROM client_outbox u WHERE u.status != 'synced' AND "
            "(instr(u.payload_json, client_outbox.id) > 0 OR instr(u.endpoint, client_outbox.id) > 0)) "
            // Nor a newer save of a record an older refusal is about: it is
            // what stops Send again on that refusal overwriting it (L32).
            "AND NOT EXISTS (SELECT 1 FROM client_outbox c WHERE c.status = 'conflict' "
            "AND c.seq < client_outbox.seq AND c.preview_table = client_outbox.preview_table "
            "AND c.preview_key = client_outbox.preview_key)",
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
    Duration mediaYieldDelay = const Duration(milliseconds: 50),
    Map<String, OutboxRunner> runners = const {},
    http.Client? uploadClient,
  })  : _client = client,
        _baseUrl = baseUrl.replaceFirst(RegExp(r'/$'), ''),
        _now = now ?? DateTime.now,
        _timeout = requestTimeout,
        _mediaYieldDelay = mediaYieldDelay,
        _runners = runners,
        _uploadClient = uploadClient ?? http.Client();

  /// Queue operations that upload file bytes in a background media lane.
  static const Set<String> uploadOperationTypes = <String>{
    'assets.upload',
    'uploads.generic',
    'orders.poUpload',
  };

  /// Whether [operationType] uploads file bytes rather than mutating records directly.
  static bool isUploadOperation(String operationType) =>
      uploadOperationTypes.contains(operationType);

  /// Operations that send a whole-record snapshot (where retrying an older
  /// failed snapshot after a newer save can clobber newer fields, and where an
  /// edit on an unsent create should amend the create in place).
  static const Set<String> _fullReplaceOps = <String>{
    'items.create',
    'items.update',
    'clients.create',
    'clients.update',
    'clients.subContractors.create',
    'clients.subContractors.update',
    'vendors.create',
    'vendors.update',
    'vendors.groups.create',
    'vendors.groups.update',
    'departments.create',
    'departments.update',
    'employees.create',
    'employees.update',
    'groups.create',
    'groups.update',
    'units.create',
    'units.update',
    'dieMakers.create',
    'dieMakers.update',
    'dies.save',
    'machines.save',
    'orders.save',
    'orders.update',
    'inventory.sets.save',
    'materials.update',
    'jobs.create',
    'pipelines.templates.create',
    'pipelines.templates.update',
    'create_challan',
    'update_challan',
    'quotes.save',
  };

  static bool isFullReplaceOperation(String operationType) =>
      _fullReplaceOps.contains(operationType);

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
  final Duration _mediaYieldDelay;

  final StreamController<void> _changes = StreamController<void>.broadcast();
  Timer? _retryTimer;
  Timer? _mediaRetryTimer;
  Future<void>? _draining;
  Future<void>? _mediaDraining;
  String? _mediaInFlightId;
  bool _again = false;
  bool _mediaAgain = false;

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
  /// How many 500s in a row, each from the server's own error handler, make
  /// a write a refusal (L31). About two minutes of backoff: long enough that
  /// a passing failure has passed, short enough that the queue behind it is
  /// not held for the day.
  static const int serverFailuresBeforeRefusal = 6;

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
    final sealEmployee = operationType.startsWith('employees.');
    Object? storedBody = body;
    if (sealEmployee && body is Map) {
      storedBody = await PiiVault.instance.sealEmployeePayload(
        body.cast<String, dynamic>(),
      );
    }
    var entry = await store.add(
      id: id ?? newId(),
      operationType: operationType,
      method: method,
      endpoint: endpoint,
      payloadJson: jsonEncode(storedBody),
      now: _now(),
      files: files,
    );
    final shown = preview?.call(entry.tempId);
    if (shown != null) {
      await store.update(entry.id, <String, Object?>{
        'preview_table': shown.table,
        'preview_key': '${shown.key}',
        'preview_json': jsonEncode(_sealPreviewJson(shown)),
      });
      // An older refused write to the same record is NOT taken away here:
      // a refusal waits for a person's Send again or Discard, never
      // resolved automatically (owner, 2026-12-09). Send again on it is
      // refused while this newer save exists (StaleOutboxRetryException).
      entry = (await store.entry(entry.id))!;
    }
    _changed();
    unawaited(drain());
    return entry;
  }

  /// Replaces a refused `POST` create entry ([tempId]) in place when the user
  /// edits and re-saves it, avoiding child `PATCH {ref:...}` writes that would
  /// otherwise stay blocked behind the refused parent.
  Future<OutboxEntry?> amendUnsentCreate({
    required int tempId,
    required Object? body,
    required OutboxPreview Function(int tempId) preview,
    bool mergeExistingBody = true,
  }) async {
    final existing = await store.byTempId(tempId);
    if (existing == null || existing.method.toUpperCase() != 'POST') {
      return null;
    }
    final rawResp = existing.serverResponseJson ?? '';
    final unknownOutcome =
        rawResp.contains('idempotency_outcome_unknown') ||
        rawResp.contains('idempotency_already_applied');
    if (existing.status != OutboxStatus.conflict || unknownOutcome) {
      return null;
    }
    final shown = preview(tempId);
    if (existing.previewTable != null && existing.previewTable != shown.table) {
      return null;
    }
    final sealEmployee = existing.operationType.startsWith('employees.');
    if (sealEmployee) await PiiVault.instance.ensureKey();
    Object? nextBody = body;
    if (mergeExistingBody && body is Map) {
      final rawPrior = _decode(existing.payloadJson);
      if (rawPrior is Map) {
        final Map<String, dynamic> prior;
        try {
          prior =
              sealEmployee
                  ? PiiVault.instance.unsealEmployeePayloadSync(
                      rawPrior.cast<String, dynamic>(),
                    )
                  : rawPrior.cast<String, dynamic>();
        } on PiiUnreadable {
          // Its old body cannot be read here: recorded as a new write
          // instead, the refused one left for a person.
          return null;
        }
        nextBody = <String, dynamic>{
          ...prior,
          ...body.cast<String, dynamic>(),
        };
      }
    }
    if (sealEmployee && nextBody is Map) {
      nextBody = PiiVault.instance.sealEmployeePayloadSync(
        nextBody.cast<String, dynamic>(),
      );
    }
    final nextRound =
        existing.status == OutboxStatus.conflict
            ? existing.sendRound + 1
            : existing.sendRound;
    await store.update(existing.id, <String, Object?>{
      'payload_json': jsonEncode(nextBody),
      'preview_table': shown.table,
      'preview_key': '${shown.key}',
      'preview_json': jsonEncode(_sealPreviewJson(shown)),
      'status': OutboxStatus.pending,
      'retry_count': 0,
      'next_attempt_at': null,
      'last_error': null,
      'server_response_json': null,
      'send_round': nextRound,
      'server_failures': 0,
    });
    await _settleDependentsOfAmended(existing, shown.table, '${shown.key}');
    final updated = (await store.entry(existing.id))!;
    _changed();
    unawaited(drain());
    return updated;
  }

  /// The writes held back because [create] was refused ("Depends on a write
  /// the server refused"), now that a person has corrected it (L32).
  ///
  /// A whole-record save of the same record is folded in: the corrected save
  /// was made from the screen that already showed it, so it carries those
  /// fields. Sent after the create (it keeps its old place), it would put the
  /// refused values back over the correction. Anything else (an issue on the
  /// challan, a photo of the part) goes again, after the create.
  Future<void> _settleDependentsOfAmended(OutboxEntry create, String table, String key) async {
    final rows = await store.db.query(
      'client_outbox',
      where: 'status = ? AND seq > ? AND (instr(payload_json, ?) > 0 OR instr(endpoint, ?) > 0)',
      whereArgs: <Object?>[OutboxStatus.conflict, create.seq, create.id, create.id],
      orderBy: 'seq ASC',
    );
    for (final dependent in rows.map(OutboxEntry.fromRow)) {
      if (!(dependent.lastError ?? '').startsWith('Depends on a write')) continue;
      final sameRecord = dependent.previewTable == table && dependent.previewKey == key;
      if (sameRecord && isFullReplaceOperation(dependent.operationType)) {
        await store.update(dependent.id, <String, Object?>{
          'status': OutboxStatus.synced,
          'change_id': null,
          'server_response_json': null,
          'last_error': 'Folded into the corrected save of this record.',
        });
      } else {
        await store.update(dependent.id, <String, Object?>{
          'status': OutboxStatus.pending,
          'retry_count': 0,
          'next_attempt_at': null,
          'last_error': null,
          'server_failures': 0,
        });
      }
    }
  }

  static Map<String, dynamic> _sealPreviewJson(OutboxPreview preview) {
    final json = preview.toJson();
    if (preview.table == 'local_employees' && json['row'] is Map) {
      json['row'] = PiiVault.instance.sealEmployeePayloadSync(
        (json['row'] as Map).cast<String, dynamic>(),
      );
    }
    return json;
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

  /// Sends what is due across control and media lanes until settled or waiting
  /// on backoff. Media uploads run in a background lane once they outlive
  /// [_mediaYieldDelay] so one large file does not block unrelated saves.
  Future<void> drain() async {
    if (_draining != null) {
      _again = true;
    } else {
      _draining = _drainLoop().whenComplete(() => _draining = null);
    }
    while (true) {
      final ctrl = _draining;
      final media = _mediaDraining;
      if (ctrl == null && media == null) break;
      await Future.wait<void>(<Future<void>>[
        ?ctrl,
        ?media,
      ]);
    }
  }

  void _startMediaDrain() {
    if (_disposed) return;
    if (_mediaDraining != null) {
      _mediaAgain = true;
      return;
    }
    _mediaDraining = _drainMediaLoop().whenComplete(() {
      _mediaDraining = null;
      _mediaInFlightId = null;
      if (!_disposed && !_again) {
        unawaited(_drainAfterMedia());
      }
    });
  }

  Future<void> _drainAfterMedia() async {
    if (_disposed) return;
    if (_draining != null) {
      _again = true;
      return;
    }
    _draining = _drainLoop().whenComplete(() => _draining = null);
    await _draining;
  }

  Future<void> _drainMediaLoop() async {
    do {
      _mediaAgain = false;
      while (!_disposed) {
        final active = await store.active();
        final byId = <String, OutboxEntry>{for (final e in active) e.id: e};
        final now = _now();
        OutboxEntry? nextMedia;
        DateTime? earliestWait;
        var photoWriteBefore = false;
        for (final e in active) {
          if (!isUploadOperation(e.operationType)) {
            if (_isPhotoWrite(e)) photoWriteBefore = true;
            continue;
          }
          if (photoWriteBefore) continue;
          if (_hasUnsettledParent(e, byId)) continue;
          final due = e.nextAttemptAt;
          if (due != null && due.isAfter(now)) {
            if (earliestWait == null || due.isBefore(earliestWait)) {
              earliestWait = due;
            }
            continue;
          }
          nextMedia = e;
          break;
        }
        if (nextMedia == null) {
          if (earliestWait != null) {
            _scheduleMediaRetry(earliestWait.difference(now));
          }
          break;
        }
        _mediaInFlightId = nextMedia.id;
        final bool carryOn;
        try {
          carryOn = await _send(nextMedia, mediaLane: true);
        } catch (_) {
          _mediaInFlightId = null;
          if (_disposed) break;
          rethrow;
        }
        _mediaInFlightId = null;
        _changed();
        if (!carryOn) break;
      }
    } while (_mediaAgain && !_disposed);
  }

  Future<void> _drainLoop() async {
    do {
      _again = false;
      while (!_disposed) {
        final active = await store.active();
        if (active.isEmpty) break;
        final byId = <String, OutboxEntry>{for (final e in active) e.id: e};
        final now = _now();

        OutboxEntry? nextMedia;
        OutboxEntry? nextControl;
        DateTime? blockingControlDue;
        final numbered = await store.numbered();
        // Records a write held back (waiting on an upload) touches: nothing
        // later that touches them overtakes it (L32). A held write that says
        // nothing of what it touches holds everything after it.
        final held = <(String, String)>{};
        var holdAll = false;
        var uploadBefore = false;
        var photoWriteBefore = false;

        for (final e in active) {
          final due = e.nextAttemptAt;
          final inBackoff = due != null && due.isAfter(now);
          if (isUploadOperation(e.operationType)) {
            uploadBefore = true;
            if (e.id == _mediaInFlightId) continue;
            // A photo removed or reordered before this one was added goes
            // first: on a part with five photos the add is refused (L32).
            if (!inBackoff &&
                nextMedia == null &&
                !photoWriteBefore &&
                !_hasUnsettledParent(e, byId)) {
              nextMedia = e;
            }
            continue;
          }
          if (_isPhotoWrite(e)) photoWriteBefore = true;
          final records = _recordsOf(e, numbered);
          void hold() {
            if (records.isEmpty) holdAll = true;
            held.addAll(records);
          }
          if (_hasUnsettledParent(e, byId)) {
            hold();
            continue;
          }
          if (inBackoff) {
            blockingControlDue ??= due;
            break;
          }
          if (holdAll ||
              (held.isNotEmpty && records.isEmpty) ||
              records.any(held.contains) ||
              // A record deleted while a photo of it is still going up: the
              // photo first, or it lands on nothing and is refused (L32).
              (uploadBefore && _isDelete(e))) {
            hold();
            continue;
          }
          nextControl = e;
          break;
        }

        if (_mediaDraining == null &&
            nextMedia != null &&
            (nextControl == null || nextMedia.seq < nextControl.seq)) {
          _startMediaDrain();
          final currentMedia = _mediaDraining;
          if (currentMedia != null) {
            if (_mediaYieldDelay == Duration.zero) {
              await currentMedia;
            } else {
              await Future.any<void>(<Future<void>>[
                currentMedia,
                Future<void>.delayed(_mediaYieldDelay),
              ]);
            }
          }
          // Re-check loop: if media completed quickly, dependent control runs
          // in strict order; if still uploading, next pass runs independent
          // control work without waiting behind the upload.
          if (!_disposed && (nextControl != null || _mediaDraining == null)) {
            if (nextControl == null && _mediaDraining != null) break;
            if (_mediaDraining != null && nextControl != null) {
              // Run the independent control item immediately below.
            } else {
              continue;
            }
          } else {
            break;
          }
        }

        if (nextControl == null) {
          if (nextMedia != null && _mediaDraining == null) {
            _startMediaDrain();
          }
          if (blockingControlDue != null) {
            _scheduleRetry(blockingControlDue.difference(now));
          }
          break;
        }

        final bool carryOn;
        try {
          carryOn = await _send(nextControl);
        } catch (_) {
          // Signed out while it was out: the store may be closed under it.
          // The entry is still in flight on disk; recover() puts it back.
          if (_disposed) break;
          rethrow;
        }
        _changed();
        if (!carryOn) break;
      }
      if (!_disposed && _mediaDraining == null) {
        final active = await store.active();
        final byId = <String, OutboxEntry>{for (final e in active) e.id: e};
        final now = _now();
        var photoWriteBefore = false;
        var hasReadyMedia = false;
        for (final e in active) {
          if (!isUploadOperation(e.operationType)) {
            if (_isPhotoWrite(e)) photoWriteBefore = true;
            continue;
          }
          if (!photoWriteBefore &&
              (e.nextAttemptAt == null || !e.nextAttemptAt!.isAfter(now)) &&
              !_hasUnsettledParent(e, byId)) {
            hasReadyMedia = true;
            break;
          }
        }
        if (hasReadyMedia) _startMediaDrain();
      }
    } while (_again && !_disposed);
  }

  void _scheduleRetry(Duration after) {
    if (_disposed) return;
    _retryTimer?.cancel();
    _retryTimer = Timer(after, () => drain());
  }

  void _scheduleMediaRetry(Duration after) {
    if (_disposed) return;
    _mediaRetryTimer?.cancel();
    _mediaRetryTimer = Timer(after, () => _startMediaDrain());
  }

  /// A removal or reordering of photos (not an upload): an upload recorded
  /// after one waits for it.
  static bool _isPhotoWrite(OutboxEntry e) =>
      e.operationType.startsWith('assets.') && !isUploadOperation(e.operationType);

  static bool _isDelete(OutboxEntry e) =>
      e.method.toUpperCase() == 'DELETE' || e.preview?['op'] == 'delete';

  /// The replica records [e] shows on — its own and its `also` rows — each
  /// under its temp key and, once numbered, its server id too.
  static Set<(String, String)> _recordsOf(OutboxEntry e, Map<int, int> numbered) {
    final out = <(String, String)>{};
    void add(Object? table, Object? key) {
      if (table is! String || key == null || '$key'.isEmpty) return;
      out.add((table, '$key'));
      final n = int.tryParse('$key');
      if (n != null && n < 0) {
        final serverId = numbered[n];
        if (serverId != null) out.add((table, '$serverId'));
      }
    }

    add(e.previewTable, e.previewKey);
    Map<String, dynamic>? preview;
    try {
      preview = e.preview;
    } catch (_) {
      preview = null;
    }
    final also = preview?['also'];
    if (also is List) {
      for (final sub in also) {
        if (sub is Map) add(sub['table'], sub['key']);
      }
    }
    return out;
  }

  bool _hasUnsettledParent(OutboxEntry entry, Map<String, OutboxEntry> activeById) {
    for (final m in _ref.allMatches(entry.endpoint)) {
      if (activeById.containsKey(m.group(1))) return true;
    }
    if (!entry.payloadJson.contains('{ref:') &&
        !entry.payloadJson.contains('paper-file:') &&
        !entry.payloadJson.contains('paper-file-key:')) {
      return false;
    }
    final decoded = _decode(entry.payloadJson);
    bool scan(Object? value) {
      if (value is String) {
        final fKey = _localFileKeyRef.firstMatch(value);
        if (fKey != null) return activeById.containsKey(fKey.group(1));
        final f = _localFileRef.firstMatch(value);
        if (f != null) return activeById.containsKey(f.group(1));
        final m = _wholeRef.firstMatch(value);
        if (m != null) return activeById.containsKey(m.group(1));
        return false;
      }
      if (value is List) return value.any(scan);
      if (value is Map) return value.values.any(scan);
      return false;
    }

    return scan(decoded);
  }

  /// Sends one entry. Returns whether its lane may move on to the next.
  Future<bool> _send(OutboxEntry entry, {bool mediaLane = false}) async {
    final resolved = await _resolve(entry);
    if (resolved == null) return true; // marked conflict by _resolve
    final (endpoint, rawPayload) = resolved;
    var payload = rawPayload;
    if (payload.contains('enc:v1:')) {
      await PiiVault.instance.ensureKey();
      try {
        payload = jsonEncode(PiiVault.instance.unsealAnySync(_decode(payload)));
      } on PiiUnreadable catch (error) {
        // Never sent with the ID numbers blank — that would wipe the real
        // ones on the server. A person decides (doc 18, L28).
        await store.update(entry.id, <String, Object?>{
          'status': OutboxStatus.conflict,
          'last_error': 'Its ID numbers (Aadhar, PAN, bank) cannot be read on '
              'this Mac right now, so it was not sent. Restart Paper and send it '
              'again; if it is still refused, discard it and enter this person\'s '
              'change again. ($error)',
        });
        _changed();
        return true;
      }
    }
    await store.update(entry.id, <String, Object?>{'status': OutboxStatus.inFlight});

    Future<http.Response> call(String method, String path, String? body, {String? key}) async {
      // Signed out while a long step ran (an upload to storage): the client
      // now carries the NEXT person's token. Nothing more goes out under it;
      // the entry is still in flight on disk and recover() puts it back.
      if (_disposed) throw StateError('The queue was stopped (signed out).');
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
      // The body too: a link that dies after the headers would otherwise hold
      // the queue until the app restarts (L22).
      final streamed = await _client.send(request).timeout(_timeout);
      return http.Response.fromStream(streamed).timeout(_timeout);
    }

    http.Response response;
    try {
      final runner = _runners[entry.operationType];
      response = runner == null
          ? await call(entry.method, endpoint, payload, key: entry.idempotencyKey)
          : await runner(OutboxRun(
              entry: entry,
              endpoint: endpoint,
              body: _decode(payload),
              file: (name) => store.file(entry.id, name),
              send: (method, path, body, {key}) =>
                  call(method, path, body == null ? null : jsonEncode(body), key: key),
              upload: (url, headers, bytes) =>
                  _putCounting(entry.id, url, headers, bytes).timeout(_uploadTimeout),
            ));
    } catch (error) {
      // Never reached the server, or its answer never reached us. Either way
      // the same key goes again later, and the server sorts out which.
      UploadProgress.instance.retrying(entry.id);
      await _later(entry, 'The server could not be reached.', mediaLane: mediaLane);
      return false;
    }

    final status = response.statusCode;
    final answer = _decode(response.body);
    final changeId = int.tryParse(response.headers['x-paper-change-id'] ?? '');
    final code = answer is Map ? '${answer['code'] ?? ''}' : '';
    if (status >= 200 && status < 300) {
      var storedResponse = response.body;
      if (entry.operationType.startsWith('employees.') && answer is Map) {
        await PiiVault.instance.ensureKey();
        final sealedAnswer = <String, dynamic>{
          for (final e in answer.entries)
            '${e.key}':
                e.value is Map
                    ? PiiVault.instance.sealEmployeePayloadSync(
                        (e.value as Map).cast<String, dynamic>(),
                      )
                    : e.value,
        };
        storedResponse = jsonEncode(sealedAnswer);
      }
      await store.update(entry.id, <String, Object?>{
        'status': OutboxStatus.synced,
        'server_response_json': storedResponse,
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
      await _later(entry, 'The server is still applying this.', mediaLane: mediaLane);
      return false;
    }
    if (status == 409 && code == 'api_version_ahead') {
      // Recorded by an app newer than the server (a release not deployed
      // yet, or rolled back). Not the write's fault and not a person's
      // decision: it waits, in order, for the server to be updated.
      await _later(entry, 'Waiting for the server to be updated — this app is newer than it.', mediaLane: mediaLane);
      return false;
    }
    final serverError = answer is Map
        ? (answer['error'] is String ? answer['error'] as String : answer['message'] is String ? answer['message'] as String : null)
        : null;
    if (status == 500 && serverError != null && _runners[entry.operationType] == null) {
      // The server ran this write and failed on it, and answered so itself
      // (a gateway or a server not yet started answers 502/503/504, which
      // keep retrying below). Some of those it fails on every time: a group
      // with no unit, a sub-contractor whose client was deleted elsewhere.
      // Retried forever, one would hold every save behind it (L31).
      final failures = entry.serverFailures + 1;
      if (failures >= serverFailuresBeforeRefusal) {
        await store.update(entry.id, <String, Object?>{
          'status': OutboxStatus.conflict,
          'server_failures': failures,
          'last_error':
              'The server failed on this save $failures times in a row ($serverError). '
              'Check it and send it again, or discard it.',
          'server_response_json': response.body,
          'change_id': changeId,
        });
        return true;
      }
      await store.update(entry.id, <String, Object?>{'server_failures': failures});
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
        mediaLane: mediaLane,
      );
      return false;
    }
    // Refused: insufficient stock, a rule broken, a key reused, an outcome the
    // server cannot vouch for. A person decides; it is never retried alone.
    final refusal = answer is Map ? '${answer['error'] ?? 'Refused ($status).'}' : 'Refused ($status).';
    await store.update(entry.id, <String, Object?>{
      'status': OutboxStatus.conflict,
      'last_error': refusal,
      'server_response_json': response.body,
      'change_id': changeId,
    });
    UploadProgress.instance.refused(entry.id, refusal);
    return true;
  }

  /// A PUT of a file's bytes to storage, in pieces, saying how many have
  /// gone as each is taken (owner, 2026-12-16: a bar on the file while it is
  /// uploaded). The length is said first: storage refuses a body sent in
  /// chunks of unknown size.
  Future<http.Response> _putCounting(
    String entryId,
    Uri url,
    Map<String, String> headers,
    Uint8List bytes,
  ) async {
    final progress = UploadProgress.instance;
    progress.sending(entryId, 0, bytes.length);
    try {
      final request = _CountedBody(url, bytes, (sent) => progress.sending(entryId, sent, bytes.length))
        ..headers.addAll(headers);
      final response = await http.Response.fromStream(await _uploadClient.send(request));
      final ok = response.statusCode >= 200 && response.statusCode < 300;
      ok ? progress.stored(entryId) : progress.retrying(entryId);
      return response;
    } catch (_) {
      progress.retrying(entryId);
      rethrow;
    }
  }

  Future<void> _later(OutboxEntry entry, String reason, {bool mediaLane = false}) async {
    final attempt = entry.retryCount + 1;
    final wait = backoff(attempt);
    await store.update(entry.id, <String, Object?>{
      'status': OutboxStatus.pending,
      'retry_count': attempt,
      'next_attempt_at': _now().add(wait).toUtc().toIso8601String(),
      'last_error': reason,
    });
    if (mediaLane) {
      _scheduleMediaRetry(wait);
    } else {
      _scheduleRetry(wait);
    }
  }

  static final RegExp _ref = RegExp(r'\{ref:([^}]+)\}');

  static final RegExp _wholeRef = RegExp(r'^\{ref:([^}]+)\}$');

  static final RegExp _localFileRef = RegExp(r'^paper-file:(.+)$');

  static final RegExp _localFileKeyRef = RegExp(r'^paper-file-key:(.+)$');

  /// What a record's file field (a logo, a photo) carries while its file
  /// waits in the queue: drawn from this computer's copy
  /// ([FileCache] keeps the bytes under this same text), and filled in with
  /// the file's link when the record's save is sent — the upload entry,
  /// recorded first, has gone by then (GenericUploadStep).
  static String localFile(String entryId) => 'paper-file:$entryId';

  /// Like [localFile], but filled in with the file's `objectKey` when the
  /// record's save goes out (attachments, CAD drawings).
  static String localFileKey(String entryId) => 'paper-file-key:$entryId';

  /// Whether [value] names a file still waiting in the queue.
  static bool isLocalFile(String value) =>
      value.startsWith('paper-file:') || value.startsWith('paper-file-key:');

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

    // A file sent before this entry: its link or objectKey, from the upload's answer.
    Future<String?> linkOf(String parentId, {bool objectKey = false}) async {
      final parent = await store.entry(parentId);
      Object? answer;
      try {
        answer = parent?.serverResponseJson == null ? null : jsonDecode(parent!.serverResponseJson!);
      } catch (_) {}
      final resolved = answer is Map ? answer[objectKey ? 'objectKey' : 'url'] : null;
      if (parent == null ||
          parent.status != OutboxStatus.synced ||
          resolved is! String ||
          resolved.isEmpty) {
        problem ??= parent?.status == OutboxStatus.conflict
            ? 'Its file was refused by the server.'
            : 'Its file has not been stored.';
        return null;
      }
      return resolved;
    }

    var endpoint = entry.endpoint;
    for (final match in _ref.allMatches(entry.endpoint)) {
      final id = await idOf(match.group(1)!);
      if (id != null) endpoint = endpoint.replaceFirst(match.group(0)!, '$id');
    }

    var payload = entry.payloadJson;
    if (payload.contains('{ref:') ||
        payload.contains('paper-file:') ||
        payload.contains('paper-file-key:')) {
      Future<Object?> walk(Object? value) async {
        if (value is String) {
          final fileKey = _localFileKeyRef.firstMatch(value);
          if (fileKey != null) return await linkOf(fileKey.group(1)!, objectKey: true);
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
  ///
  /// Throws [StaleOutboxRetryException] unless [force] is true when a newer
  /// save for the same record already exists, preventing an older full-record
  /// draft from overwriting newer changes.
  Future<void> retry(String id, {bool force = false}) async {
    final target = await store.entry(id);
    if (target != null &&
        !force &&
        isFullReplaceOperation(target.operationType)) {
      final newer = await store.newerSaveFor(target);
      if (newer != null) {
        throw StaleOutboxRetryException(entry: target, newer: newer);
      }
    }
    await store.update(id, <String, Object?>{
      'status': OutboxStatus.pending, 'next_attempt_at': null, 'last_error': null,
      'server_failures': 0,
    });
    await store.db.rawUpdate(
        'UPDATE client_outbox SET send_round = send_round + 1 WHERE id = ?', <Object?>[id]);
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
    _mediaRetryTimer?.cancel();
    _mediaRetryTimer = null;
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

  /// A photo's or CAD/PO document's bytes go out in the media lane over a
  /// link that may drop to near zero for a moment: give it 5 min on default
  /// settings while control writes bypass it in parallel.
  Duration get _uploadTimeout => _timeout * 15;

  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    _mediaRetryTimer?.cancel();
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
    this.also = const <OutboxPreview>[],
  }) : op = 'upsert';

  const OutboxPreview.delete({
    required this.table,
    required this.key,
    required this.label,
    this.row,
    this.also = const <OutboxPreview>[],
  })  : op = 'delete',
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

  /// Other replica rows this write also changes (e.g. assigning vendors to a
  /// vendor group updates those vendors' `vendorGroupId`, or deleting a group
  /// removes its child groups). Kept in `preview_json` so one atomic server
  /// write updates every affected screen row at once.
  final List<OutboxPreview> also;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'op': op,
        'label': label,
        if (row != null) 'row': row,
        if (!answerIsRecord) 'answer': false,
        if (also.isNotEmpty)
          'also': [
            for (final sub in also)
              <String, dynamic>{
                'table': sub.table,
                'key': '${sub.key}',
                ...sub.toJson(),
              },
          ],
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

/// A PUT whose body is given out a piece at a time: [onSent] hears how many
/// bytes have been taken each time the connection asks for more, which is
/// how far the upload has got, give or take what the network holds.
class _CountedBody extends http.BaseRequest {
  _CountedBody(Uri url, this.bytes, this.onSent) : super('PUT', url) {
    contentLength = bytes.length;
  }

  static const int _piece = 64 * 1024;

  final Uint8List bytes;
  final void Function(int sent) onSent;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(_pieces());
  }

  Stream<List<int>> _pieces() async* {
    for (var at = 0; at < bytes.length; at += _piece) {
      final end = min(at + _piece, bytes.length);
      yield Uint8List.sublistView(bytes, at, end);
      onSent(end);
    }
  }
}
