import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'outbox.dart';
import 'outbox_session.dart';

/// Where one record stands with the server, as a screen marks it.
enum PendingState {
  /// Saved on this computer; the queue has not got it to the server yet.
  waiting,

  /// The server refused it. Shown red, with [PendingRow.error], until a
  /// person sends it again or discards it.
  refused,

  /// The server has it; the replica has not caught up yet. Shown as saved.
  saved,
}

/// One record as the outbox says it is now: the newest write to it, folded
/// in queue order.
class PendingRow {
  const PendingRow({
    required this.key,
    required this.state,
    required this.deleted,
    required this.entryId,
    this.row,
    this.error,
    this.label = '',
  });

  /// The record's key, as the replica table keys it (the server id once the
  /// server has numbered a new record; its temporary negative id before).
  final String key;
  final PendingState state;
  final bool deleted;
  final Map<String, dynamic>? row;
  final String? error;
  final String label;

  /// The newest write to this record — the one Send again / Discard act on.
  final String entryId;
}

/// The writes recorded on this computer and not yet in the replica, laid over
/// what the replica says (Docs/architecture/18-local-first-writes.md).
///
/// Read from the outbox file, never written into the replica: the replica is
/// disposable and the outbox holds the only copy of unsent work (doc 14).
///
/// A write drops out of the overlay once the replica holds it — its cursor
/// has reached the changelog id the server answered with — so from then on
/// the replica alone answers, as before.
class PendingOverlay extends ChangeNotifier {
  PendingOverlay({
    Future<OutboxStore?> Function()? store,
    Future<int?> Function()? replicaCursor,
  }) : _store = store ?? (() async => OutboxSession.instance.engine?.store),
       _cursor = replicaCursor ?? (() async => null);

  /// The one the app uses; [attach] gives it the replica's cursor.
  static final PendingOverlay instance = PendingOverlay();

  Future<OutboxStore?> Function() _store;
  Future<int?> Function() _cursor;

  Map<String, Map<String, PendingRow>> _cache =
      const <String, Map<String, PendingRow>>{};

  /// Temporary id → the server's id, for every record created here that the
  /// server has numbered (as of the last [refresh]).
  Map<int, int> _numbered = const <int, int>{};
  final StreamController<(int, int)> _renumbered =
      StreamController<(int, int)>.broadcast();
  StreamSubscription<void>? _outboxChanges;
  StreamSubscription<Object?>? _replicaChanges;

  /// Wires the app's instance to the outbox and replica sessions.
  void attach({
    required Future<int?> Function() replicaCursor,
    required Stream<void> outboxChanges,
    required Stream<Object?> replicaChanges,
  }) {
    _cursor = replicaCursor;
    _outboxChanges?.cancel();
    _replicaChanges?.cancel();
    _outboxChanges = outboxChanges.listen((_) => refresh());
    _replicaChanges = replicaChanges.listen((_) => refresh());
    refresh();
  }

  /// For tests: another outbox.
  @visibleForTesting
  void useStore(Future<OutboxStore?> Function() store) => _store = store;

  /// `(temporary id, server id)` each time the server numbers a record made
  /// on this computer. A screen holding the temporary id swaps it, so it
  /// keeps the record once its row carries the server's id.
  Stream<(int, int)> get renumbered => _renumbered.stream;

  /// [id] as the server numbers it: the server's id for a temporary one it
  /// has numbered (as of the last [refresh]), else [id].
  int resolve(int id) => id < 0 ? _numbered[id] ?? id : id;

  /// The server's id for the temporary [id], read fresh from the outbox;
  /// null while the server has not numbered it.
  Future<int?> serverIdOf(int id) async {
    if (id >= 0) return null;
    final store = await _store();
    if (store == null) return null;
    return (await store.numbered())[id];
  }

  /// What the queue says about [table], by key. Read fresh from the outbox
  /// (a repository reading straight after recording must see its own write).
  Future<Map<String, PendingRow>> rowsFor(String table) async {
    final store = await _store();
    if (store == null) return const <String, PendingRow>{};
    return _fold(
      await store.showingOn(table),
      await store.numbered(),
      await _cursor(),
    );
  }

  /// Re-reads the whole overlay for [stateOf] and listeners (marks on rows,
  /// the sync pill).
  Future<void> refresh() async {
    final store = await _store();
    if (store == null) {
      if (_cache.isNotEmpty) {
        _cache = const <String, Map<String, PendingRow>>{};
        notifyListeners();
      }
      return;
    }
    final entries = await store.showing();
    final numbered = await store.numbered();
    final cursor = await _cursor();
    final before = _numbered;
    _numbered = numbered;
    for (final pair in numbered.entries) {
      if (before[pair.key] != pair.value && !_renumbered.isClosed) {
        _renumbered.add((pair.key, pair.value));
      }
    }
    final byTable = <String, List<OutboxEntry>>{};
    for (final e in entries) {
      (byTable[e.previewTable!] ??= <OutboxEntry>[]).add(e);
    }
    _cache = <String, Map<String, PendingRow>>{
      for (final t in byTable.entries) t.key: _fold(t.value, numbered, cursor),
    };
    notifyListeners();
  }

  /// How [key] of [table] stands, from the last [refresh]; null when the
  /// replica alone speaks for it.
  PendingState? stateOf(String table, Object key) =>
      _cache[table]?['$key']?.state;

  /// The refusal for [key] of [table], if it was refused.
  PendingRow? rowOf(String table, Object key) => _cache[table]?['$key'];

  /// Every record waiting or refused, across tables (the sync pill).
  Iterable<PendingRow> get unsettled sync* {
    for (final rows in _cache.values) {
      for (final row in rows.values) {
        if (row.state != PendingState.saved) yield row;
      }
    }
  }

  static Map<String, PendingRow> _fold(
    List<OutboxEntry> entries,
    Map<int, int> numbered,
    int? cursor,
  ) {
    final out = <String, PendingRow>{};
    // The newest answer the server gave for each record, with the row that
    // write showed here: the truth for what it carries, also under a later
    // write whose own answer is not the record (a raw plan's, a route's) —
    // except where that later write changed it since (a person added to a
    // company the server had answered without them).
    final answers =
        <String, ({Map<String, dynamic> answer, Map<String, dynamic>? basis})>{};
    for (final e in entries) {
      final preview = e.preview;
      if (preview == null || e.previewKey == null) continue;
      final temp = int.tryParse(e.previewKey!);
      final key = temp != null && temp < 0 && numbered.containsKey(temp)
          ? '${numbered[temp]}'
          : e.previewKey!;
      final deleted = preview['op'] == 'delete';
      final label = '${preview['label'] ?? ''}';

      if (e.status == OutboxStatus.synced) {
        // In the replica once its cursor has reached the write — or at once
        // when the server did not say how far (an answer it lost): from then
        // on the replica answers alone.
        if (e.changeId == null || (cursor != null && cursor >= e.changeId!)) {
          out.remove(key);
          continue;
        }
        out[key] = PendingRow(
          key: key,
          state: PendingState.saved,
          deleted: deleted,
          entryId: e.id,
          row: deleted ? null : _shown(e, key, answers),
          label: label,
        );
        continue;
      }

      final refused = e.status == OutboxStatus.conflict;
      final earlier = out[key];
      out[key] = PendingRow(
        key: key,
        // A refusal anywhere in a record's writes marks the record.
        state: refused || earlier?.state == PendingState.refused
            ? PendingState.refused
            : PendingState.waiting,
        deleted: deleted,
        entryId: e.id,
        row: deleted ? null : _shown(e, key, answers),
        error: refused ? e.lastError : earlier?.error,
        label: label,
      );
    }
    return out;
  }

  /// What [e] shows for [key]: its own answer laid over its preview when the
  /// server answered with the record — the truth for what it carries, and a
  /// write's answer can be shorter than the replica's record (an item save
  /// answers without its raw plans and routes), so the rest stays as saved.
  /// Otherwise the preview, with the record's last answer filling in what
  /// this write left as that answered write had it (the part code the
  /// server gave, under a raw plan saved before the part was sent).
  static Map<String, dynamic>? _shown(
    OutboxEntry e,
    String key,
    Map<String, ({Map<String, dynamic> answer, Map<String, dynamic>? basis})>
    answers,
  ) {
    final preview = e.preview!;
    final row = _withId(preview['row'], key);
    final own = e.status == OutboxStatus.synced && preview['answer'] != false
        ? _answerRow(e)
        : null;
    if (own != null && own.isNotEmpty) {
      answers[key] = (answer: own, basis: row);
      return <String, dynamic>{...?row, ...own};
    }
    final carried = answers[key];
    if (carried == null) return row;
    final basis = carried.basis;
    return <String, dynamic>{
      ...?row,
      for (final field in carried.answer.entries)
        if (row == null ||
            !row.containsKey(field.key) ||
            _same(row[field.key], basis?[field.key]))
          field.key: field.value,
    };
  }

  static bool _same(Object? a, Object? b) {
    if (identical(a, b) || a == b) return true;
    try {
      return jsonEncode(a) == jsonEncode(b);
    } catch (_) {
      return false;
    }
  }

  static Map<String, dynamic>? _withId(Object? row, String key) {
    if (row is! Map) return null;
    final copy = row.cast<String, dynamic>().map(MapEntry.new);
    final id = int.tryParse(key);
    // In the record's own type: some payloads carry their id as text (dies,
    // machines).
    if (id != null && copy.containsKey('id')) {
      copy['id'] = copy['id'] is String ? '$id' : id;
    }
    return copy;
  }

  /// The record as the server answered with it: `{client: {...}}`,
  /// `{data: {...}}` — the first object value with an id.
  static Map<String, dynamic>? _answerRow(OutboxEntry e) {
    final raw = e.serverResponseJson;
    if (raw == null) return null;
    try {
      final answer = jsonDecode(raw);
      if (answer is! Map) return null;
      for (final value in answer.values) {
        if (value is Map && OutboxSyncEngine.idIn(value) != null) {
          return value.cast<String, dynamic>();
        }
      }
    } catch (_) {}
    return null;
  }
}
