import '../database/sync_metadata_store.dart';
import 'delta_sync_engine.dart';

/// One page of `GET /api/changes`.
class ChangesPage {
  const ChangesPage({
    required this.changes,
    this.hasMore = false,
    this.oldestAvailable = 0,
    this.head = 0,
  });

  final List<TableChange> changes;

  /// More changes follow this page; ask again from the last one applied.
  final bool hasMore;

  /// The oldest change the server still holds. A cursor below it points at
  /// pruned history, and replaying from it would skip what was pruned.
  final int oldestAvailable;

  /// The newest change the server holds.
  final int head;
}

/// `GET /api/replica/bootstrap`: every list, and the head to start from.
class ReplicaBootstrap {
  const ReplicaBootstrap({
    required this.head,
    required this.lists,
    this.missing = const <String>{},
    this.refused = const <String>{},
    this.unknown = const <String>{},
  });

  final int head;
  final Map<String, List<Map<String, dynamic>>> lists;

  /// Lists that failed to load on the server; the client asks for each alone.
  final Set<String> missing;

  /// Lists this user may not read. There is nothing to hold and nothing to
  /// ask for again.
  final Set<String> refused;

  /// Names the server does not serve a list for: it is older than this app,
  /// or the table is not one it replicates. The table waits (doc 19).
  final Set<String> unknown;
}

typedef ChangesPageFetcher = Future<ChangesPage> Function(int since);
typedef BootstrapFetcher = Future<ReplicaBootstrap?> Function();

/// The bootstrap for the named tables only. Null from a server with no
/// bootstrap; the lists are then fetched one by one.
typedef TablesFetcher = Future<ReplicaBootstrap?> Function(Set<String> tables);

/// How a replica comes up to date: replay from its cursor when it has one it
/// can trust, take a fresh copy when it does not.
///
/// Kept apart from [ReplicaSyncService] so it can run against an in-memory
/// database in a test; the service owns the lifecycle, this owns the decision.
class ReplicaCatchUp {
  ReplicaCatchUp({
    required DeltaSyncEngine engine,
    required SyncMetadataStore cursor,
    required ChangesPageFetcher fetchChangesPage,
    required Iterable<String> listTables,
    BootstrapFetcher? fetchBootstrap,
    TablesFetcher? fetchTables,
    bool Function(TableChange change)? inScope,
  }) : _engine = engine,
       _cursor = cursor,
       _fetchChangesPage = fetchChangesPage,
       _listTables = listTables.toList(growable: false),
       _fetchBootstrap = fetchBootstrap,
       _fetchTables = fetchTables,
       _inScope = inScope;

  final DeltaSyncEngine _engine;
  final SyncMetadataStore _cursor;
  final ChangesPageFetcher _fetchChangesPage;
  final List<String> _listTables;
  final BootstrapFetcher? _fetchBootstrap;
  final TablesFetcher? _fetchTables;

  /// Which changes this replica holds. A replica of some tables only (the
  /// phone's) skips the rest — fetching a record it does not keep would cost
  /// a request for nothing — and still moves its cursor past them.
  final bool Function(TableChange change)? _inScope;

  /// The largest changelog id there could be. Asking for changes after it
  /// returns none, and the head — the cheapest way to learn where the log is.
  static const int _beyondAnyId = 9007199254740991;

  /// Brings the replica up to date. Returns the changes replayed, whether it
  /// took a fresh copy instead (the caller announces every table then), and
  /// the tables it filled on their own ([_refill]).
  ///
  /// Throws when the server cannot be reached; the replica is left as it was,
  /// stale but usable.
  Future<({List<TableChange> replayed, bool hydrated, Set<String> refilled})> run() async {
    var since = await _cursor.lastChangelogId();
    if (since <= 0) {
      await _hydrate();
      return (replayed: const <TableChange>[], hydrated: true, refilled: const <String>{});
    }

    // Before the replay, and without moving the cursor: see [_refill].
    final refilled = await _refill();

    final replayed = <TableChange>[];
    while (true) {
      final page = await _fetchChangesPage(since);
      // The next change this replica needs is since + 1. If the server no longer
      // holds it, every change between was pruned, and only a fresh copy is
      // correct.
      if (page.oldestAvailable > 0 && since + 1 < page.oldestAvailable) {
        await _cursor.reset();
        await _hydrate();
        return (replayed: replayed, hydrated: true, refilled: const <String>{});
      }
      // A cursor past the server's last change was not made on this log: the
      // database was restored from a backup, or rebuilt. Nothing would ever
      // replay, and the copy would stay the other log's for good.
      if (page.head > 0 && since > page.head) {
        await _cursor.reset();
        await _hydrate();
        return (replayed: replayed, hydrated: true, refilled: const <String>{});
      }
      if (page.changes.isEmpty) break;
      final inScope = _inScope;
      final mine = inScope == null
          ? page.changes
          : page.changes.where(inScope).toList(growable: false);
      if (mine.isNotEmpty) {
        await _engine.apply(mine, cursor: _cursor);
        replayed.addAll(mine);
      }
      // Past the changes this replica skips, but only once every one it keeps
      // has landed: the engine holds the cursor before a change it could not
      // apply, and that must not be jumped.
      final lastMine = mine.isEmpty ? 0 : mine.map((c) => c.changelogId).reduce((a, b) => a > b ? a : b);
      if (await _cursor.lastChangelogId() >= lastMine) {
        final pageEnd = page.changes.map((c) => c.changelogId).reduce((a, b) => a > b ? a : b);
        await _cursor.setLastChangelogId(pageEnd);
      }
      final reached = await _cursor.lastChangelogId();
      // A change that could not be applied holds the cursor where it is; asking
      // again would only fail on it again. The next sync retries.
      if (reached <= since) break;
      since = reached;
      if (!page.hasMore) break;
    }
    return (replayed: replayed, hydrated: false, refilled: refilled);
  }

  /// A fresh copy, and the head it is a copy as of.
  ///
  /// The head is taken BEFORE the lists are read (the bootstrap does the same
  /// on the server), so a write landing in between is replayed next time
  /// rather than skipped. Without a head recorded here the cursor stayed at 0
  /// and every launch downloaded every list again (B41).
  ///
  /// A list that did not arrive — it failed, or the server does not serve it —
  /// is marked to be filled on its own, and the head is recorded all the same.
  /// It used to hold the cursor at 0 instead, so one list that kept failing
  /// meant downloading the whole workspace at every launch (doc 19, L3). The
  /// mark keeps the promise that rule made: a table that is not there is never
  /// read as a complete one (it reads from the network while it is marked).
  Future<void> _hydrate() async {
    final bootstrap = _fetchBootstrap == null ? null : await _fetchBootstrap();
    final int head;
    final settled = <String>{};
    if (bootstrap != null) {
      head = bootstrap.head;
      final mine = <String, List<Map<String, dynamic>>>{
        for (final entry in bootstrap.lists.entries)
          if (_listTables.contains(entry.key)) entry.key: entry.value,
      };
      await _engine.applyListRows(mine);
      settled
        ..addAll(mine.keys)
        ..addAll(bootstrap.refused);
      for (final table in bootstrap.missing.where(_listTables.contains)) {
        if (await _engine.hydrateLists(<String>[table]) == 1) settled.add(table);
      }
    } else {
      head = (await _fetchChangesPage(_beyondAnyId)).head;
      for (final table in _listTables) {
        if (await _engine.hydrateLists(<String>[table]) == 1) settled.add(table);
      }
    }
    for (final table in _listTables) {
      if (settled.contains(table)) {
        await _cursor.clearRefillPending(table);
      } else {
        await _cursor.markRefillPending(table);
      }
    }
    await _cursor.setLastChangelogId(head);
  }

  /// Fills, on their own, the tables this replica holds but has no rows it can
  /// trust for: one just made or reshaped (`LocalDatabaseHelper.additiveTables`),
  /// one that has just come into scope, one that failed to arrive. Returns the
  /// ones it filled.
  ///
  /// The cursor does not move, and that is what makes it correct. The list is
  /// read now, so it holds every change up to this moment, which is at or past
  /// the cursor. The replay that follows starts AT the cursor and fetches again
  /// every change after it — including one that lands while this list is being
  /// read. Nothing can fall between the two.
  Future<Set<String>> _refill() async {
    final pending = (await _cursor.pendingRefills()).where(_listTables.contains).toSet();
    if (pending.isEmpty) return const <String>{};

    final filled = <String>{};
    final settled = <String>{};
    final fetchTables = _fetchTables;
    final bootstrap = fetchTables == null ? null : await fetchTables(pending);
    final alone = <String>{};
    if (bootstrap != null) {
      final mine = <String, List<Map<String, dynamic>>>{
        for (final entry in bootstrap.lists.entries)
          if (pending.contains(entry.key)) entry.key: entry.value,
      };
      await _engine.applyListRows(mine);
      filled.addAll(mine.keys);
      settled.addAll(bootstrap.refused.where(pending.contains));
      alone.addAll(bootstrap.missing.where(pending.contains));
      // Named by nothing in the answer: the server does not serve it (an
      // older server says so by silence, a newer one in `unknown`). It waits.
    } else {
      alone.addAll(pending);
    }
    for (final table in alone) {
      if (await _engine.hydrateLists(<String>[table]) == 1) filled.add(table);
    }
    for (final table in <String>{...filled, ...settled}) {
      await _cursor.clearRefillPending(table);
    }
    return filled;
  }
}
