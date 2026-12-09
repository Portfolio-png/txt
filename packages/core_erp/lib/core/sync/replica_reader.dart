import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../database/pii_vault.dart';
import 'pending_overlay.dart';
import 'replica_freshness.dart';

/// Reads domain objects out of the replica.
///
/// The part every local-first repository shares: query a local table in the
/// server's own order, rehydrate each row through the same `fromJson` the
/// network path uses, and fall back to the network when the replica cannot
/// answer.
///
/// Shared so the two rules that are easy to get wrong live in one place:
///
/// **The payload is returned verbatim.** Read DTOs have `fromJson` and no
/// `toJson`, so a record reassembled from the extracted columns could not be
/// sent back — and for items it would be worse than useless, because
/// `updateItem` replaces the whole variation tree and a lossy rebuild would
/// delete what it missed.
///
/// **An empty replica is not an empty workspace.** Until a sync has completed,
/// no rows means "nothing synced yet", and answering with an empty list would
/// show a workspace with nothing in it.
class ReplicaReader {
  ReplicaReader({
    required Future<Database?> Function() replica,
    required bool Function() isHydrated,
    ReplicaFreshness? freshness,
    PendingOverlay? overlay,
  }) : _replica = replica,
       _isHydrated = isHydrated,
       _freshness = freshness ?? ReplicaFreshness.instance,
       _overlay = overlay ?? PendingOverlay.instance;

  final Future<Database?> Function() _replica;
  final bool Function() _isHydrated;
  final ReplicaFreshness _freshness;

  /// Writes saved on this computer and not in the replica yet, laid over it
  /// (Docs/architecture/18-local-first-writes.md).
  final PendingOverlay _overlay;

  /// The replica, or null when it should not be trusted yet.
  Future<Database?> available() async {
    if (!_isHydrated()) return null;
    return _replica();
  }

  /// A write to [table] just went to the server. Until the replica has applied
  /// it, reads of [table] go to the network — a refresh straight after a save
  /// would otherwise show the row as it was before.
  void wrote(String table) => _freshness.markBehind(table);

  /// Every row of [table], in [orderBy], rehydrated by [fromJson], with the
  /// writes still in this computer's queue laid over them: a record saved
  /// here shows at once, changed or removed as it was saved. A record new
  /// here is appended, or placed by [overlaySort] when given. [keyColumn] is
  /// the replica column the queue keys records by.
  ///
  /// [where] applies to the replica only: a caller filtering a list keeps
  /// the queue's own rows out with [includeNew] false.
  ///
  /// Returns null — not an empty list — when the replica cannot answer, so a
  /// caller can tell "nothing here" from "ask the network".
  Future<List<T>?> readAll<T>(
    String table, {
    required String orderBy,
    required T? Function(Map<String, dynamic>) fromJson,
    String? where,
    List<Object?>? whereArgs,
    String keyColumn = 'id',
    bool includeNew = true,
    int Function(T a, T b)? overlaySort,
  }) async {
    if (_freshness.isBehind(table)) return null;
    final db = await available();
    if (db == null) return null;
    final decryptEmployee = table == 'local_employees';
    if (decryptEmployee) await PiiVault.instance.ensureKey();
    final rows = await db.query(
      table,
      columns: <String>[keyColumn, 'raw_payload_json'],
      orderBy: orderBy,
      where: where,
      whereArgs: whereArgs,
    );
    final pending = await _overlay.rowsFor(table);
    if (rows.isEmpty && pending.isEmpty) return null;
    // Growable: providers keep this list and add a record they just created
    // to it. A fixed-length one threw "Cannot add to a fixed-length list"
    // after the server had saved (a new department showed an error, then
    // appeared on the next visit).
    // A sealed ID number this Mac cannot open (another key) makes the copy
    // no use for this table: the network answers instead — never a person
    // shown, then saved, with blanks (L28).
    try {
      final out = <T>[];
      final seen = <String>{};
      for (final row in rows) {
        final key = '${row[keyColumn]}';
        seen.add(key);
        final mine = pending[key];
        if (mine == null) {
          final value = _decode(
            row,
            fromJson,
            decryptEmployee: decryptEmployee,
          );
          if (value != null) out.add(value);
        } else if (!mine.deleted) {
          final value =
              _fromRow(mine.row, fromJson, decryptEmployee: decryptEmployee) ??
              _decode(row, fromJson, decryptEmployee: decryptEmployee);
          if (value != null) out.add(value);
        } else if (mine.state == PendingState.refused) {
          // A removal the server refused (still in use): the server keeps the
          // record, so it stays listed; the Action Center says why.
          final value = _decode(
            row,
            fromJson,
            decryptEmployee: decryptEmployee,
          );
          if (value != null) out.add(value);
        }
      }
      if (includeNew) {
        final added = <T>[
          for (final mine in pending.values)
            if (!seen.contains(mine.key) && !mine.deleted)
              ?_fromRow(mine.row, fromJson, decryptEmployee: decryptEmployee),
        ];
        if (overlaySort != null && added.isNotEmpty) {
          out
            ..addAll(added)
            ..sort(overlaySort);
        } else {
          out.addAll(added);
        }
      }
      return out;
    } on PiiUnreadable {
      return null;
    }
  }

  /// How the queue stands on [key] of [table]; null when the replica alone
  /// speaks for it.
  Future<PendingRow?> pending(String table, Object key) async =>
      (await _overlay.rowsFor(table))['$key'];

  /// One row by its key, or null to ask the network.
  ///
  /// A miss is not proof of absence: the replica may not have caught up with a
  /// record created moments ago.
  ///
  /// [evenIfBehind]: answer from the copy even while it is catching up with
  /// a change — for a save's starting row, which the server's answer
  /// replaces anyway, not for showing.
  Future<T?> readOne<T>(
    String table, {
    required String keyColumn,
    required Object key,
    required T? Function(Map<String, dynamic>) fromJson,
    bool evenIfBehind = false,
  }) async {
    // A record created here, asked for by its temporary id after the server
    // numbered it: the queue and the replica both know it by the server's.
    if (key is int && key < 0) key = await _overlay.serverIdOf(key) ?? key;
    final decryptEmployee = table == 'local_employees';
    if (decryptEmployee) await PiiVault.instance.ensureKey();
    final mine = (await _overlay.rowsFor(table))['$key'];
    final refusedRemoval =
        mine != null && mine.deleted && mine.state == PendingState.refused;
    if (mine != null && !refusedRemoval) {
      // Saved here: the queue's copy is the truth for now, even offline.
      if (mine.deleted) return null;
      try {
        return _fromRow(mine.row, fromJson, decryptEmployee: decryptEmployee);
      } on PiiUnreadable {
        return null;
      }
    }
    if (!evenIfBehind && _freshness.isBehind(table)) return null;
    final db = await available();
    if (db == null) return null;
    final rows = await db.query(
      table,
      columns: const <String>['raw_payload_json'],
      where: '$keyColumn = ?',
      whereArgs: <Object?>[key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    try {
      return _decode(rows.first, fromJson, decryptEmployee: decryptEmployee);
    } on PiiUnreadable {
      return null;
    }
  }

  T? _fromRow<T>(
    Map<String, dynamic>? row,
    T? Function(Map<String, dynamic>) fromJson, {
    bool decryptEmployee = false,
  }) {
    if (row == null) return null;
    try {
      final map = decryptEmployee
          ? PiiVault.instance.unsealEmployeePayloadSync(row)
          : row;
      return fromJson(map);
    } on PiiUnreadable {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  T? _decode<T>(
    Map<String, Object?> row,
    T? Function(Map<String, dynamic>) fromJson, {
    bool decryptEmployee = false,
  }) {
    final raw = row['raw_payload_json'];
    if (raw is! String || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final cast = decoded.cast<String, dynamic>();
      final map = decryptEmployee
          ? PiiVault.instance.unsealEmployeePayloadSync(cast)
          : cast;
      return fromJson(map);
    } on PiiUnreadable {
      rethrow;
    } catch (_) {
      // One unreadable row costs that row, not the list. A screen rendering
      // nothing because a single payload was truncated is the worse outcome.
      return null;
    }
  }
}
