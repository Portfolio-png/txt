import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'pii_vault.dart';
import 'sync_metadata_store.dart';

/// A replica table added after the core ones were frozen (2026-12-09, doc 19).
///
/// The core tables share one stamp, so changing any of them rebuilds every
/// copy on every computer. A table added here does not: it has a stamp of its
/// own, is made in place beside rows already held, and is filled alone. That
/// is what lets one client's build gain a table without the other client's
/// computers downloading their workspace again.
class AdditiveTable {
  const AdditiveTable({
    required this.name,
    required this.serverTable,
    required this.statements,
  });

  /// The local table, e.g. `local_quotes`.
  final String name;

  /// The server table whose list fills it, as [kReplicaBindings] names it.
  final String serverTable;

  /// Its `CREATE TABLE IF NOT EXISTS`, then its indexes.
  final List<String> statements;

  /// The shape these statements make. Differs → this table alone is dropped,
  /// made again and filled again.
  String get stamp => LocalDatabaseHelper.fingerprint(statements);
}

/// The local read replica.
///
/// Reads are served from here rather than from the network, so a screen paints
/// from disk at launch instead of waiting on a request. The server is still the
/// source of truth; this is a copy of it kept current by replaying the
/// changelog.
///
/// **Every table stores the server's payload verbatim** in `raw_payload_json`
/// alongside a few extracted columns. The extracted ones exist to filter and
/// sort in SQL — the list screens need `name`, `challan_no`, `status` — and the
/// payload exists so a row can be handed back to the same `fromJson` the
/// network path uses. Without it, every new field the server learns to send
/// would need a migration here before the app could see it, and the replica
/// would quietly serve a subset of the truth.
///
/// The grain matches the endpoints exactly, which is why orders are stored as
/// **`local_order_items`**: `/api/orders` selects `FROM order_items`, one row
/// per order line with a status computed from its pipeline runs. A table of
/// order *headers* would mirror something the app never reads.
class LocalDatabaseHelper {
  LocalDatabaseHelper._();

  static final LocalDatabaseHelper instance = LocalDatabaseHelper._();

  /// Bumped by hand when every replica must be rebuilt for a reason its
  /// tables do not show — say, a screen starts reading a field from
  /// `raw_payload_json` that rows stored by older builds do not carry. A change
  /// to the tables themselves needs no bump: [schemaStamp] fingerprints them.
  ///
  /// 2 (2026-12-08): `local_items` now holds each part's FULL record — the
  /// one a save starts from, with its raw plans per die and its routes
  /// (Docs/architecture/18-local-first-writes.md). Rows stored before were
  /// the short list form.
  /// 3 (2026-12-09): `local_employees` seals sensitive PII fields (Aadhar,
  /// PAN, UAN, ESIC, bank numbers) with [PiiVault] before writing SQLite.
  static const int schemaVersion = 3;

  /// What this build's replica is: [schemaVersion] plus a fingerprint of
  /// [schemaStatements]. Kept in `sync_metadata`; a replica whose stamp is
  /// different (an older build's, or a newer one's after a downgrade) is
  /// thrown away on open and taken again from the server.
  ///
  /// Safe ONLY because nothing here is the sole copy of anything: unsent
  /// writes live in the outbox, a separate file in a separate folder
  /// (lib/core/sync/outbox.dart), which this never touches.
  static String get schemaStamp => 'v$schemaVersion:${fingerprint(schemaStatements)}';

  /// FNV-1a over the statements with their whitespace collapsed, so
  /// re-indenting one is not a schema change.
  static String fingerprint(List<String> statements) {
    var hash = 0x811c9dc5;
    for (final unit in statements.map((s) => s.trim().replaceAll(RegExp(r'\s+'), ' ')).join('\n').codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  /// Why the last open threw a replica away, or null — for the logs and tests.
  static String? lastRebuildReason;

  /// Tables added since the core ones were frozen. NEW TABLES GO HERE, never
  /// into [schemaStatements]: an entry there changes [schemaStamp], and every
  /// computer of every client then deletes its copy and downloads it again
  /// (test: replica_schema_stamp_test.dart pins the stamp).
  static const List<AdditiveTable> additiveTables = <AdditiveTable>[
    AdditiveTable(
      name: 'local_quotes',
      serverTable: 'quotes',
      statements: <String>[
        '''
        CREATE TABLE IF NOT EXISTS local_quotes (
          id INTEGER PRIMARY KEY,
          quote_no TEXT NOT NULL DEFAULT '',
          client_id INTEGER,
          status TEXT NOT NULL DEFAULT 'draft',
          updated_at TEXT NOT NULL DEFAULT '',
          raw_payload_json TEXT NOT NULL
        )
        ''',
        'CREATE INDEX IF NOT EXISTS idx_local_quotes_status ON local_quotes (status)',
        'CREATE INDEX IF NOT EXISTS idx_local_quotes_client_id ON local_quotes (client_id)',
      ],
    ),
    AdditiveTable(
      name: 'local_work_orders',
      serverTable: 'work_orders',
      statements: <String>[
        '''
        CREATE TABLE IF NOT EXISTS local_work_orders (
          id INTEGER PRIMARY KEY,
          wo_no TEXT NOT NULL DEFAULT '',
          order_item_id INTEGER,
          machine_id INTEGER,
          status TEXT NOT NULL DEFAULT 'queued',
          updated_at TEXT NOT NULL DEFAULT '',
          raw_payload_json TEXT NOT NULL
        )
        ''',
        'CREATE INDEX IF NOT EXISTS idx_local_work_orders_status ON local_work_orders (status)',
        'CREATE INDEX IF NOT EXISTS idx_local_work_orders_machine ON local_work_orders (machine_id)',
      ],
    ),
  ];

  Database? _database;
  String? _namespace;

  /// Whose replica this is.
  ///
  /// A shared workshop machine may have several people signing in, and one
  /// person's workspace must not be served to the next — permissions differ, so
  /// the rows differ. Separate files rather than a discriminator column: a
  /// forgotten `WHERE user_id = ?` would leak silently, a separate file cannot.
  Future<void> useNamespace(String namespace) async {
    final next = namespace.trim().isEmpty ? 'anonymous' : namespace.trim();
    if (next == _namespace) return;
    await close();
    _namespace = next;
  }

  /// The open on its way, shared by everyone who asks while it runs.
  Future<Database>? _opening;

  /// Opens the copy in place of [_open] (tests).
  @visibleForTesting
  Future<Database> Function()? debugOpen;

  /// This person's copy, opened once.
  ///
  /// Every repository asks for it as the app starts, most of them before the
  /// first open has finished. Each used to start an open of its own: on a
  /// copy still being made, the second found tables and no stamp, took it for
  /// one from before stamps, and deleted the file under the first ("Replica
  /// rebuilt … database has already been closed"). That left a new computer,
  /// and any computer just after a rebuild, without a copy until the next
  /// launch. One open now serves them all.
  Future<Database> get database {
    final existing = _database;
    if (existing != null) return Future<Database>.value(existing);
    return _opening ??= _openOnce();
  }

  Future<Database> _openOnce() async {
    try {
      final opened = await (debugOpen ?? _open)();
      _database = opened;
      return opened;
    } finally {
      _opening = null;
    }
  }

  Future<Database> _open() async {
    // sqflite has no desktop implementation; the FFI one has to be installed
    // before the first open. Done here rather than in the app's startup so the
    // package does not depend on being initialised in the right order.
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }
    await PiiVault.instance.ensureKey();
    final directory = await getApplicationSupportDirectory();
    final path = p.join(
      directory.path,
      'replica',
      _namespace ?? 'anonymous',
      'paper_local.db',
    );
    return _underThisKey(
      await openAt(path, factory: databaseFactory),
      path,
      databaseFactory,
    );
  }

  /// [db] if its sealed ID numbers are under the key this Mac has now, else
  /// a fresh, empty copy (taken again from the server): a copy sealed under
  /// another key — another Mac's, a reset Keychain's, or a key an older build
  /// made up for one run — reads as nothing, and nothing must not be shown
  /// and then saved back (L28).
  static Future<Database> _underThisKey(
    Database db,
    String path,
    DatabaseFactory factory,
  ) async {
    const metaKey = 'pii_key_id';
    final current = PiiVault.instance.keyId;
    final stored = await db.query(
      'sync_metadata',
      columns: const <String>['value'],
      where: 'key = ?',
      whereArgs: const <Object?>[metaKey],
      limit: 1,
    );
    final was = stored.isEmpty ? null : stored.first['value'] as String?;
    if (was != current) {
      final sealed = await db.rawQuery(
        "SELECT 1 FROM local_employees WHERE raw_payload_json LIKE '%enc:v1:%' LIMIT 1",
      );
      if (sealed.isNotEmpty) {
        lastRebuildReason = 'sealed under another key ($was, now $current)';
        debugPrint('Replica rebuilt: $lastRebuildReason');
        await db.close();
        await factory.deleteDatabase(path);
        db = await openAt(path, factory: factory);
        await _noteRebuild(db, lastRebuildReason!);
      }
    }
    await db.insert(
      'sync_metadata',
      <String, Object?>{
        'key': metaKey,
        'value': current,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return db;
  }

  /// For tests: [openAt], then the key check [_open] makes.
  @visibleForTesting
  static Future<Database> openUnderThisKey(
    String path, {
    required DatabaseFactory factory,
  }) async =>
      _underThisKey(await openAt(path, factory: factory), path, factory);

  /// The replica at [path], as this build's tables. A replica stamped by
  /// another build is deleted first and made empty — the catch-up then takes
  /// a fresh copy, because an empty replica has no changelog cursor.
  ///
  /// [additive] is [additiveTables] unless a test hands in its own.
  static Future<Database> openAt(
    String path, {
    required DatabaseFactory factory,
    List<AdditiveTable>? additive,
  }) async {
    await Directory(p.dirname(path)).create(recursive: true);
    final options = OpenDatabaseOptions(
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
    );
    var db = await factory.openDatabase(path, options: options);
    final reason = await _staleReason(db, factory);
    if (reason != null) {
      lastRebuildReason = reason;
      debugPrint('Replica rebuilt: $reason');
      await db.close();
      await factory.deleteDatabase(path);
      db = await factory.openDatabase(path, options: options);
    }
    for (final statement in schemaStatements) {
      await db.execute(statement);
    }
    await db.insert(
      'sync_metadata',
      <String, Object?>{
        'key': SyncMetadataStore.schemaVersionKey,
        'value': schemaStamp,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    // Kept for tools that read it; the stamp is what is checked.
    await db.execute('PRAGMA user_version = $schemaVersion');
    if (reason != null) await _noteRebuild(db, reason);
    await _ensureAdditive(db, additive ?? additiveTables);
    return db;
  }

  /// Writes why this copy replaced the last one into the copy itself, where
  /// the Sync Health screen reads it.
  static Future<void> _noteRebuild(Database db, String reason) async {
    final meta = SyncMetadataStore(db);
    await meta.write(SyncMetadataStore.lastRebuildReasonKey, reason);
    await meta.write(SyncMetadataStore.lastRebuildAtKey, DateTime.now().toUtc().toIso8601String());
  }

  /// Makes [tables] beside the core ones, without touching a row already held.
  ///
  /// - A table that is not there yet is made and marked to be filled.
  /// - A table whose statements changed is dropped, made again and marked —
  ///   that table alone.
  /// - A table a NEWER build made (it has a stamp, this build has no entry for
  ///   it) is dropped. This build would not keep it current, and the newer
  ///   one, coming back, would trust rows nobody had followed.
  static Future<void> _ensureAdditive(Database db, List<AdditiveTable> tables) async {
    final meta = SyncMetadataStore(db);
    final stamps = await meta.readPrefix(SyncMetadataStore.additiveStampPrefix);
    final mine = <String>{for (final table in tables) table.name};
    for (final name in stamps.keys) {
      if (mine.contains(name)) continue;
      await db.execute('DROP TABLE IF EXISTS ${_quoted(name)}');
      await meta.delete('${SyncMetadataStore.additiveStampPrefix}$name');
    }
    for (final table in tables) {
      final there = (await db.rawQuery(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
        <Object?>[table.name],
      )).isNotEmpty;
      final current = there && stamps[table.name] == table.stamp;
      if (!current) await db.execute('DROP TABLE IF EXISTS ${_quoted(table.name)}');
      for (final statement in table.statements) {
        await db.execute(statement);
      }
      if (current) continue;
      await meta.write('${SyncMetadataStore.additiveStampPrefix}${table.name}', table.stamp);
      await meta.markRefillPending(table.serverTable);
    }
  }

  static String _quoted(String identifier) => '"${identifier.replaceAll('"', '""')}"';

  /// Why [db] cannot be used as this build's replica, or null when it can (or
  /// is empty).
  static Future<String?> _staleReason(Database db, DatabaseFactory factory) async {
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
    );
    if (tables.isEmpty) return null;
    String? stamp;
    if (tables.any((t) => t['name'] == 'sync_metadata')) {
      final rows = await db.query(
        'sync_metadata',
        columns: <String>['value'],
        where: 'key = ?',
        whereArgs: <Object?>[SyncMetadataStore.schemaVersionKey],
        limit: 1,
      );
      stamp = rows.isEmpty ? null : rows.first['value'] as String?;
    }
    if (stamp == schemaStamp) return null;
    if (stamp == null) {
      // Made before stamps existed. Kept — not downloaded again on the
      // update — when its tables are exactly the ones this build makes.
      final version = (await db.rawQuery('PRAGMA user_version')).first.values.first;
      if (version == 1 && schemaVersion == 1 && await _sameTables(db, factory)) return null;
      return 'made before replica stamps, with tables this build does not make';
    }
    return 'made by another build ($stamp, this build is $schemaStamp)';
  }

  /// Whether [db] holds exactly the tables and columns [schemaStatements]
  /// make — compared with an empty copy built from them.
  static Future<bool> _sameTables(Database db, DatabaseFactory factory) async {
    final expected = await factory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    try {
      for (final statement in schemaStatements) {
        await expected.execute(statement);
      }
      final want = await _tableShapes(expected);
      final have = await _tableShapes(db);
      return mapEquals(want, have);
    } finally {
      await expected.close();
    }
  }

  static Future<Map<String, String>> _tableShapes(Database db) async {
    final out = <String, String>{};
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type IN ('table', 'index') AND name NOT LIKE 'sqlite_%' ORDER BY name",
    );
    for (final row in tables) {
      final name = '${row['name']}';
      final columns = await db.rawQuery('PRAGMA table_info("$name")');
      out[name] = columns.map((c) => '${c['name']} ${c['type']} ${c['notnull']} ${c['pk']}').join(', ');
    }
    return out;
  }

  Future<void> close() async {
    // An open on its way finishes first: closed under it, its connection
    // would be handed to whoever was waiting, and held by nobody here.
    final opening = _opening;
    if (opening != null) {
      try {
        await opening;
      } catch (_) {
        // It never opened: nothing to close.
      }
    }
    final open = _database;
    _database = null;
    await open?.close();
  }

  /// Deletes the replica. Used when it cannot be trusted — a schema the app no
  /// longer understands, or a cursor pointing at history the server has pruned.
  /// Recovery is always available because the server can rebuild it.
  Future<void> destroy() async {
    final directory = await getApplicationSupportDirectory();
    final path = p.join(directory.path, 'replica', _namespace ?? 'anonymous');
    await close();
    final folder = Directory(path);
    if (folder.existsSync()) {
      await folder.delete(recursive: true);
    }
  }

  /// The replica's schema.
  ///
  /// Exposed so tests can build the same tables against an in-memory database
  /// without touching the filesystem.
  static const List<String> schemaStatements = <String>[
    // Where the replay is up to, and anything else the sync needs to remember
    // across restarts. Without this the app re-downloads the workspace on every
    // launch, which is the thing being fixed.
    '''
    CREATE TABLE IF NOT EXISTS sync_metadata (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
    ''',

    '''
    CREATE TABLE IF NOT EXISTS local_items (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      display_name TEXT NOT NULL DEFAULT '',
      short_code TEXT NOT NULL DEFAULT '',
      group_id INTEGER,
      unit_id INTEGER,
      is_archived INTEGER NOT NULL DEFAULT 0,
      raw_payload_json TEXT NOT NULL,
      updated_at TEXT NOT NULL DEFAULT ''
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_local_items_name ON local_items(name)',
    'CREATE INDEX IF NOT EXISTS idx_local_items_group ON local_items(group_id)',

    // Stored separately from the item, because a variation tree is read on its
    // own by every picker in the app and is 59% of the items payload.
    '''
    CREATE TABLE IF NOT EXISTS local_item_variation_nodes (
      id INTEGER PRIMARY KEY,
      item_id INTEGER NOT NULL,
      parent_node_id INTEGER,
      kind TEXT NOT NULL DEFAULT '',
      name TEXT NOT NULL DEFAULT '',
      position INTEGER NOT NULL DEFAULT 0,
      is_archived INTEGER NOT NULL DEFAULT 0,
      raw_payload_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_local_variation_item ON local_item_variation_nodes(item_id)',

    '''
    CREATE TABLE IF NOT EXISTS local_groups (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      parent_group_id INTEGER,
      group_type TEXT NOT NULL DEFAULT '',
      group_structure TEXT NOT NULL DEFAULT '',
      is_archived INTEGER NOT NULL DEFAULT 0,
      raw_payload_json TEXT NOT NULL
    )
    ''',

    // Order LINES, matching /api/orders. Not headers.
    '''
    CREATE TABLE IF NOT EXISTS local_order_items (
      id INTEGER PRIMARY KEY,
      order_no TEXT NOT NULL DEFAULT '',
      client_id INTEGER,
      client_name TEXT NOT NULL DEFAULT '',
      item_id INTEGER,
      item_name TEXT NOT NULL DEFAULT '',
      variation_leaf_node_id INTEGER NOT NULL DEFAULT 0,
      variation_path_label TEXT NOT NULL DEFAULT '',
      po_number TEXT NOT NULL DEFAULT '',
      client_code TEXT NOT NULL DEFAULT '',
      quantity REAL NOT NULL DEFAULT 0,
      status TEXT NOT NULL DEFAULT '',
      created_at TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_local_orders_client ON local_order_items(client_id)',
    'CREATE INDEX IF NOT EXISTS idx_local_orders_status ON local_order_items(status)',
    'CREATE INDEX IF NOT EXISTS idx_local_orders_created ON local_order_items(created_at)',

    '''
    CREATE TABLE IF NOT EXISTS local_delivery_challans (
      id INTEGER PRIMARY KEY,
      challan_no TEXT NOT NULL DEFAULT '',
      challan_date TEXT NOT NULL DEFAULT '',
      type TEXT NOT NULL DEFAULT '',
      status TEXT NOT NULL DEFAULT '',
      customer_name TEXT NOT NULL DEFAULT '',
      vendor_name TEXT NOT NULL DEFAULT '',
      order_no TEXT NOT NULL DEFAULT '',
      line_count INTEGER NOT NULL DEFAULT 0,
      total_qty REAL NOT NULL DEFAULT 0,
      total_weight REAL NOT NULL DEFAULT 0,
      created_at TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_local_challans_no ON local_delivery_challans(challan_no)',
    'CREATE INDEX IF NOT EXISTS idx_local_challans_type ON local_delivery_challans(type)',

    // Lines are fetched with their challan, so they are stored with it — but in
    // their own table, because the list view does not want them and a join is
    // cheaper than parsing a nested array to count rows.
    '''
    CREATE TABLE IF NOT EXISTS local_delivery_challan_items (
      id INTEGER PRIMARY KEY,
      challan_id INTEGER NOT NULL,
      line_no INTEGER NOT NULL DEFAULT 0,
      particulars TEXT NOT NULL DEFAULT '',
      item_id INTEGER,
      quantity_pcs REAL NOT NULL DEFAULT 0,
      weight REAL NOT NULL DEFAULT 0,
      lot_code TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL,
      FOREIGN KEY (challan_id) REFERENCES local_delivery_challans(id) ON DELETE CASCADE
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_local_challan_items_challan ON local_delivery_challan_items(challan_id)',

    '''
    CREATE TABLE IF NOT EXISTS local_materials (
      id INTEGER PRIMARY KEY,
      barcode TEXT NOT NULL DEFAULT '',
      name TEXT NOT NULL DEFAULT '',
      type TEXT NOT NULL DEFAULT '',
      -- The list endpoint orders by `kind ASC, created_at DESC, barcode ASC`,
      -- so both are stored: without them the replica lists materials in a
      -- different order from the server for no reason a user could explain.
      -- `kind` was not on the DTO until the replica needed it.
      kind TEXT NOT NULL DEFAULT '',
      created_at TEXT NOT NULL DEFAULT '',
      linked_item_id INTEGER,
      linked_variation_leaf_node_id INTEGER,
      inventory_state TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    'CREATE UNIQUE INDEX IF NOT EXISTS idx_local_materials_barcode ON local_materials(barcode)',

    '''
    CREATE TABLE IF NOT EXISTS local_clients (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      -- The server calls it gstNumber, not gstin. Named to match, so the
      -- mapping is obvious and an extractor reading the wrong key is visible
      -- rather than silently storing empty strings.
      gst_number TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    // Sub-contractors (doc 18, Phase 2): opened and saved from here.
    '''
    CREATE TABLE IF NOT EXISTS local_sub_contractors (
      id INTEGER PRIMARY KEY,
      client_id INTEGER,
      name TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_local_sub_contractors_client ON local_sub_contractors(client_id)',
    '''
    CREATE TABLE IF NOT EXISTS local_vendors (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      gst_number TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    // Vendor groups (doc 18, Phase 2): opened and saved from here.
    '''
    CREATE TABLE IF NOT EXISTS local_vendor_groups (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE IF NOT EXISTS local_machines (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      status TEXT NOT NULL DEFAULT '',
      location TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    '''
    -- A die has no name. dieRowToDto emits toolCode, status, ownership and the
    -- rest; identity is the tool code. A `name` column here would have been
    -- permanently empty and anything sorting on it would have sorted on nothing.
    CREATE TABLE IF NOT EXISTS local_dies (
      id INTEGER PRIMARY KEY,
      tool_code TEXT NOT NULL DEFAULT '',
      status TEXT NOT NULL DEFAULT '',
      ownership TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    // Die makers (doc 18, Phase 3): opened and saved from here.
    '''
    CREATE TABLE IF NOT EXISTS local_die_makers (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      is_archived INTEGER NOT NULL DEFAULT 0,
      raw_payload_json TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE IF NOT EXISTS local_units (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      symbol TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE IF NOT EXISTS local_departments (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    // WorkForce's people (doc 18, Phase 2): opened and saved from here.
    '''
    CREATE TABLE IF NOT EXISTS local_employees (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    // The item sheet's "+" columns (061): the sheet opens with them from
    // here, and adds to them here (doc 18).
    '''
    CREATE TABLE IF NOT EXISTS local_item_sheet_properties (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    // Process stages (doc 18, Phase 3): route authoring reads and adds from here.
    '''
    CREATE TABLE IF NOT EXISTS local_process_stages (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      position INTEGER NOT NULL DEFAULT 0,
      active INTEGER NOT NULL DEFAULT 1,
      raw_payload_json TEXT NOT NULL
    )
    ''',
    // Text-keyed on the server, so text-keyed here.
    '''
    CREATE TABLE IF NOT EXISTS local_pipeline_templates (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      status TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE IF NOT EXISTS local_pipeline_runs (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      status TEXT NOT NULL DEFAULT '',
      template_id TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    // Inventory sets & freelancer jobs (doc 18, Phase 4).
    '''
    CREATE TABLE IF NOT EXISTS local_inventory_sets (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE IF NOT EXISTS local_freelancer_jobs (
      id INTEGER PRIMARY KEY,
      batch_id INTEGER,
      status TEXT NOT NULL DEFAULT 'pending',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE IF NOT EXISTS local_freelancer_job_batches (
      id INTEGER PRIMARY KEY,
      freelancer_id INTEGER,
      batch_number TEXT NOT NULL DEFAULT '',
      raw_payload_json TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE IF NOT EXISTS local_freelancer_job_tasks (
      id INTEGER PRIMARY KEY,
      job_id INTEGER,
      raw_payload_json TEXT NOT NULL
    )
    ''',
  ];
}
