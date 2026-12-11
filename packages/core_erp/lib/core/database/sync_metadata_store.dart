import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// What the replica remembers between launches.
///
/// The important entry is the changelog cursor. Without it the app starts from
/// zero every time and re-downloads the whole workspace — which is what it did
/// before, and the reason a launch cost 235 KB whether anything had changed or
/// not. With it, a launch asks only "what happened while I was closed?".
class SyncMetadataStore {
  SyncMetadataStore(this._db);

  final DatabaseExecutor _db;

  static const String lastChangelogIdKey = 'last_changelog_id';
  static const String lastSyncAtKey = 'last_sync_at';
  /// The replica's schema stamp (`LocalDatabaseHelper.schemaStamp`). A
  /// replica stamped by another build is rebuilt on open.
  static const String schemaVersionKey = 'snapshot_version';

  /// `additive_stamp:<local table>`: the shape an additive table was made
  /// with (`AdditiveTable.stamp`). One per table, so a change to one table
  /// rebuilds that table and nothing else (doc 19).
  static const String additiveStampPrefix = 'additive_stamp:';

  /// `refill_pending:<server table>`: a table this replica holds but has no
  /// trustworthy rows for yet — just made, just reshaped, just come into
  /// scope, or failed to arrive. It reads from the network until the next
  /// catch-up fills it alone.
  static const String refillPendingPrefix = 'refill_pending:';

  /// The server tables this replica was last kept current for, comma-joined.
  /// A table that appears later was not being followed in between.
  static const String replicaScopeKey = 'replica_scope';

  /// Why and when this copy was last thrown away for a fresh one, written into
  /// the fresh one. For the Sync Health screen: a rebuild is otherwise
  /// invisible on a client's computer.
  static const String lastRebuildReasonKey = 'last_rebuild_reason';
  static const String lastRebuildAtKey = 'last_rebuild_at';

  Future<String?> read(String key) async {
    final rows = await _db.query(
      'sync_metadata',
      columns: <String>['value'],
      where: 'key = ?',
      whereArgs: <Object?>[key],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  Future<void> write(String key, String value) async {
    await _db.insert(
      'sync_metadata',
      <String, Object?>{
        'key': key,
        'value': value,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> delete(String key) async {
    await _db.delete('sync_metadata', where: 'key = ?', whereArgs: <Object?>[key]);
  }

  /// Every entry whose key starts with [prefix], keyed by what follows it.
  Future<Map<String, String>> readPrefix(String prefix) async {
    final rows = await _db.query(
      'sync_metadata',
      columns: <String>['key', 'value'],
      // substr, not LIKE: the prefixes hold `_`, which LIKE reads as "any
      // character".
      where: 'substr(key, 1, ?) = ?',
      whereArgs: <Object?>[prefix.length, prefix],
    );
    return <String, String>{
      for (final row in rows) '${row['key']}'.substring(prefix.length): '${row['value'] ?? ''}',
    };
  }

  /// The server tables waiting to be filled on their own.
  Future<Set<String>> pendingRefills() async => (await readPrefix(refillPendingPrefix)).keys.toSet();

  Future<void> markRefillPending(String serverTable) => write('$refillPendingPrefix$serverTable', '1');

  Future<void> clearRefillPending(String serverTable) => delete('$refillPendingPrefix$serverTable');

  /// Where the replay got to. Zero means "nothing yet", which is what a first
  /// install and a discarded replica both look like — and both correctly lead
  /// to a full snapshot.
  Future<int> lastChangelogId() async {
    final raw = await read(lastChangelogIdKey);
    return int.tryParse(raw ?? '') ?? 0;
  }

  /// Advances the cursor.
  ///
  /// Never moves backwards. Events can arrive out of order across a reconnect,
  /// and a cursor that went backwards would replay changes already applied —
  /// harmless in itself, but it would also mask a genuine gap.
  Future<void> setLastChangelogId(int id) async {
    if (id <= 0) return;
    final current = await lastChangelogId();
    if (id <= current) return;
    await write(lastChangelogIdKey, '$id');
    await write(lastSyncAtKey, DateTime.now().toUtc().toIso8601String());
  }

  /// Forgets the position, so the next sync takes a full snapshot. Used when
  /// the replica cannot be trusted rather than pretending it can.
  Future<void> reset() async {
    await write(lastChangelogIdKey, '0');
  }
}
