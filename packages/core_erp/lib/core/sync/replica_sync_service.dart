import 'dart:async';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../database/local_database_helper.dart';
import '../database/sync_metadata_store.dart';
import 'delta_sync_engine.dart';
import 'replica_bindings.dart';
import 'replica_catch_up.dart';
import 'replica_freshness.dart';

/// Keeps the local replica current.
///
/// Owns the loop that Tier 3 turns on: open this user's replica, remember where
/// the replay got to, ask the server only for what changed since, and tell
/// whoever is on screen which tables moved.
///
/// It does **not** serve reads. Repositories do that, straight off the replica.
/// Keeping the two apart means a screen never waits on a sync: it paints from
/// whatever is on disk, and this quietly makes that better.
/// Run before each catch-up; what it returns runs if that catch-up took a
/// fresh copy, before anyone is told. Two steps, so only what came before the
/// copy is touched — a write sent while it downloaded may not be in it.
typedef FreshCopyHook = Future<Future<void> Function()> Function();

class ReplicaSyncService {
  ReplicaSyncService({
    required RecordFetcher fetchRecord,
    required ListFetcher fetchList,
    required Future<List<TableChange>> Function(int since) fetchChangesSince,
    ChangesPageFetcher? fetchChangesPage,
    BootstrapFetcher? fetchBootstrap,
    TablesFetcher? fetchTables,
    LocalDatabaseHelper? helper,
    Duration batchWindow = const Duration(milliseconds: 250),
    Set<String>? tables,
    Set<String> extraTables = const <String>{},
    Map<String, ReplicaBinding> bindings = kReplicaBindings,
    FreshCopyHook? onFreshCopy,
    Future<Database> Function(String namespace)? openReplica,
  }) : _scope = tables,
       _openReplica = openReplica,
       _extras = extraTables,
       _bindings = bindings,
       _onFreshCopy = onFreshCopy,
       _fetchRecord = fetchRecord,
       _fetchList = fetchList,
       _fetchChangesSince = fetchChangesSince,
       _fetchChangesPage = fetchChangesPage,
       _fetchBootstrap = fetchBootstrap,
       _fetchTables = fetchTables,
       _helper = helper ?? LocalDatabaseHelper.instance,
       _batchWindow = batchWindow;

  /// The server tables this replica holds, or null for every table that is
  /// not opt-in. The phone keeps only what its screens read; a change to
  /// anything else is not fetched.
  final Set<String>? _scope;

  /// Opt-in tables this replica holds as well ([ReplicaBinding.optIn]) — the
  /// ones its kind of workspace uses.
  final Set<String> _extras;

  final Map<String, ReplicaBinding> _bindings;

  /// Opens the replica in place of [LocalDatabaseHelper] — a test's, which has
  /// no application folder to keep one in.
  final Future<Database> Function(String namespace)? _openReplica;

  bool _holds(String serverTable) {
    if (_holdsItself(serverTable)) return true;
    final parent = _bindings[serverTable]?.parentTable;
    return parent != null && _holdsItself(parent);
  }

  bool _holdsItself(String serverTable) {
    if (_extras.contains(serverTable)) return true;
    final scope = _scope;
    if (scope != null) return scope.contains(serverTable);
    return !(_bindings[serverTable]?.optIn ?? false);
  }

  /// Whether this replica leaves anything out. When it does not, the catch-up
  /// runs exactly as it did before there was a scope: nothing is filtered and
  /// the bootstrap is asked for everything.
  bool get _leavesSomethingOut =>
      _scope != null || _extras.isNotEmpty || _bindings.values.any((binding) => binding.optIn);

  /// The changelog with what the server says about it (more to come, the
  /// oldest it holds, its head). Without it, the plain list above is used and
  /// a pruned cursor or a long gap cannot be noticed.
  final ChangesPageFetcher? _fetchChangesPage;

  /// A cold replica's lists in one request. Without it, one request per list.
  final BootstrapFetcher? _fetchBootstrap;

  /// The same for the tables named — one that waits to be filled alone, or
  /// the whole copy of a replica that holds an opt-in table.
  final TablesFetcher? _fetchTables;

  /// True while a catch-up runs. Live changes are applied meanwhile but do not
  /// move the cursor: a live id far ahead of the replay would otherwise mark
  /// everything between as done, and a quit before the replay reached it
  /// would skip it for good.
  bool _catchingUp = false;

  final RecordFetcher _fetchRecord;
  final ListFetcher _fetchList;

  /// Replays the changelog from a position. Used to catch up after the app has
  /// been closed, which is the case a persisted cursor exists for.
  final Future<List<TableChange>> Function(int since) _fetchChangesSince;

  final LocalDatabaseHelper _helper;
  final Duration _batchWindow;

  DeltaSyncEngine? _engine;
  SyncMetadataStore? _cursor;

  final _changed = StreamController<Set<String>>.broadcast();

  final _replaced = StreamController<void>.broadcast();

  /// Fires when a catch-up threw away an existing copy for a fresh one — after
  /// a Clear Data, most often. Every provider should re-read then: what they
  /// hold came from the copy that was thrown away.
  Stream<void> get replaced => _replaced.stream;

  /// Which local tables just changed. A provider listens and re-reads only what
  /// it cares about, instead of every provider refreshing on every event.
  Stream<Set<String>> get changedTables => _changed.stream;

  final List<TableChange> _pending = <TableChange>[];
  Timer? _batchTimer;
  bool _started = false;

  /// True once the replica holds a first copy. Until then a repository should
  /// delegate to the network rather than serve an empty list, which would look
  /// like a workspace with nothing in it.
  ///
  /// False while a catch-up runs, too. A replica whose cursor survived the last
  /// session is a copy as of then: until the replay of what changed meanwhile
  /// is in, a screen loading from it would show yesterday's data, and nothing
  /// re-reads when the replay lands. Offline, the catch-up fails at once and
  /// the copy serves.
  bool get isHydrated => _hydrated && !_catchingUp;
  bool _hydrated = false;

  Future<void> start(String userNamespace) async {
    await stop();
    ReplicaFreshness.instance.reset();
    final open = _openReplica;
    final Database db;
    if (open != null) {
      db = await open(userNamespace);
    } else {
      await _helper.useNamespace(userNamespace);
      db = await _helper.database;
    }
    _cursor = SyncMetadataStore(db);
    _engine = DeltaSyncEngine(
      database: db,
      fetchRecord: _fetchRecord,
      fetchList: _fetchList,
      bindings: _bindings,
    );
    _hydrated = await _looksHydrated(db);
    await _noteScope();
    await _markPendingBehind();
    _started = true;
  }

  /// A table this replica holds now and did not before was not being followed
  /// in between, so what it has (if anything) cannot be trusted: it is marked
  /// to be filled on its own.
  ///
  /// A replica with no scope recorded was made by a build from before scopes
  /// were kept. What it holds is what this build's scope was then, so nothing
  /// is marked — marking would download again everything it already has.
  Future<void> _noteScope() async {
    final cursor = _cursor;
    if (cursor == null) return;
    final now = _listTables.toSet();
    final stored = await cursor.read(SyncMetadataStore.replicaScopeKey);
    if (stored != null) {
      final before = stored.split(',').where((name) => name.isNotEmpty).toSet();
      for (final table in now.difference(before)) {
        await cursor.markRefillPending(table);
      }
    }
    final sorted = now.toList()..sort();
    await cursor.write(SyncMetadataStore.replicaScopeKey, sorted.join(','));
  }

  /// A table waiting to be filled reads from the network until it is. The
  /// marks live in memory and were reset at [start]; these are put back from
  /// what the replica remembers.
  Future<Map<String, int>> _markPendingBehind() async {
    final cursor = _cursor;
    if (cursor == null) return const <String, int>{};
    final locals = <String>{
      for (final table in await cursor.pendingRefills())
        if (_holds(table) && _localTableFor(table) != null) _localTableFor(table)!,
    };
    for (final local in locals) {
      if (!ReplicaFreshness.instance.isBehind(local)) ReplicaFreshness.instance.markBehind(local);
    }
    return ReplicaFreshness.instance.snapshot(locals);
  }

  /// Whether anything has ever been written here.
  ///
  /// A cursor above zero is the honest signal: rows could legitimately be empty
  /// (a brand-new workspace), but a cursor means a sync has completed at least
  /// once and an empty list is then the truth rather than a gap.
  Future<bool> _looksHydrated(Database db) async {
    final position = await SyncMetadataStore(db).lastChangelogId();
    return position > 0;
  }

  /// Catches up everything that happened while the app was closed.
  ///
  /// Returns the number of changes replayed. A replica with no position — or
  /// one whose position the server has pruned past — takes a fresh copy
  /// instead: one bootstrap request when the server has it, the lists four at
  /// a time when it does not. Either way the head it is a copy as of is
  /// recorded, so the next launch replays from there rather than downloading
  /// everything again.
  Future<int> catchUp() {
    // One at a time. A wipe sends `workspace_reset`, then closes the stream,
    // which catches up again on reconnect: two runs at once would both take a
    // fresh copy, and the first to finish would clear [_catchingUp] under the
    // second.
    return _catchUpInFlight ??= _catchUp().whenComplete(() {
      _catchUpInFlight = null;
    });
  }

  Future<int>? _catchUpInFlight;
  final FreshCopyHook? _onFreshCopy;

  Future<int> _catchUp() async {
    final engine = _engine;
    final cursor = _cursor;
    if (engine == null || cursor == null) return 0;

    _catchingUp = true;
    try {
      // A copy existed before this run. Taking a fresh one then means the
      // server's history was cut — a wipe, a restore, or pruning — and
      // anything a provider loaded from the old copy may name records that are
      // gone.
      final hadCopy = await cursor.lastChangelogId() > 0;
      final afterFreshCopy = await _onFreshCopy?.call();
      // What is waiting to be filled, and the marks that keep it off the
      // replica, as they stand before the run.
      final waiting = await _markPendingBehind();
      final listTables = _listTables;
      final fetchTables = _fetchTables;
      final result = await ReplicaCatchUp(
        engine: engine,
        cursor: cursor,
        fetchChangesPage: _fetchChangesPage ??
            (since) async => ChangesPage(changes: await _fetchChangesSince(since)),
        // A replica that leaves tables out names the ones it wants, so the
        // server does not send — and this does not store — a list it has no
        // use for. One that holds everything asks as it always did.
        fetchBootstrap: _leavesSomethingOut && _scope == null && fetchTables != null
            ? () => fetchTables(listTables.toSet())
            : _fetchBootstrap,
        fetchTables: fetchTables,
        listTables: listTables,
        inScope: _leavesSomethingOut ? (change) => _holds(change.table) : null,
      ).run();
      // Whatever is no longer waiting may be read from the replica again;
      // whatever still is (the server could not give it) stays off it.
      final stillWaiting = await cursor.pendingRefills();
      ReplicaFreshness.instance.caughtUp(<String, int>{
        for (final entry in waiting.entries)
          if (!stillWaiting.any((table) => _localTableFor(table) == entry.key)) entry.key: entry.value,
      });
      await _markPendingBehind();
      if (result.refilled.isNotEmpty) {
        _announce(<TableChange>[
          for (final table in result.refilled) TableChange(table: table, recordId: 0, action: 'INSERT'),
        ]);
      }
      if (result.hydrated) {
        if (afterFreshCopy != null) await afterFreshCopy();
        _hydrated = true;
        _announce(<TableChange>[
          for (final table in _listTables)
            TableChange(table: table, recordId: 0, action: 'INSERT'),
        ]);
        if (hadCopy && !_replaced.isClosed) _replaced.add(null);
      }
      if (result.replayed.isNotEmpty) _announce(result.replayed);
      return result.replayed.length;
    } catch (_) {
      // Offline. The replica is stale but usable, which is the entire point of
      // having it — far better than a screen that cannot paint.
      return 0;
    } finally {
      _catchingUp = false;
    }
  }

  /// The tables a list can fill. `viaParent` and `ignore` bindings have no list
  /// of their own; their rows arrive with their parents.
  List<String> get _listTables => <String>[
    for (final entry in _bindings.entries)
      if (entry.value.localTable != null &&
          entry.value.strategy != DeltaStrategy.viaParent &&
          _holds(entry.key))
        entry.key,
  ];

  /// Feeds a live change in. Batched, because a single user action announces
  /// several rows and applying each separately would fetch the same record more
  /// than once.
  void onTableChange(TableChange change) {
    if (!_started || !_holds(change.table)) return;
    // Behind from now until a drain applies it, so a provider refreshing on
    // this same event reads the network rather than the row as it was.
    final local = _localTableFor(change.table);
    if (local != null) ReplicaFreshness.instance.markBehind(local);
    _pending.add(change);
    _batchTimer?.cancel();
    _batchTimer = Timer(_batchWindow, _drain);
  }

  Future<void> _drain() async {
    final engine = _engine;
    if (engine == null || _pending.isEmpty) return;
    final batch = List<TableChange>.from(_pending);
    _pending.clear();
    final marks = ReplicaFreshness.instance.snapshot(
      batch.map((change) => _localTableFor(change.table)).whereType<String>(),
    );
    await engine.apply(batch, cursor: _catchingUp ? null : _cursor);
    ReplicaFreshness.instance.caughtUp(marks);
    _announce(batch);
  }

  /// The local table a server table's changes land in: its own, or its
  /// parent's for a table that arrives inside its parent's payload.
  String? _localTableFor(String serverTable) {
    final binding = _bindings[serverTable];
    return binding?.localTable ?? _bindings[binding?.parentTable]?.localTable;
  }

  void _announce(Iterable<TableChange> changes) {
    final tables = <String>{};
    for (final change in changes) {
      final local = _localTableFor(change.table);
      if (local != null) tables.add(local);
    }
    if (tables.isNotEmpty && !_changed.isClosed) _changed.add(tables);
  }

  /// Throws the replica away and starts again.
  ///
  /// For when it cannot be trusted — a cursor pointing at history the server
  /// has pruned, or a schema this build no longer understands. Always available
  /// because the server can rebuild it, which is what makes the whole design
  /// safe to get wrong occasionally.
  Future<void> resync() async {
    await _cursor?.reset();
    await _helper.destroy();
    _hydrated = false;
    final db = await _helper.database;
    _cursor = SyncMetadataStore(db);
    _engine = DeltaSyncEngine(
      database: db,
      fetchRecord: _fetchRecord,
      fetchList: _fetchList,
      bindings: _bindings,
    );
    await catchUp();
  }

  Future<void> stop() async {
    _batchTimer?.cancel();
    _batchTimer = null;
    _pending.clear();
    _started = false;
    _engine = null;
    _cursor = null;
  }

  Future<void> dispose() async {
    await stop();
    await _changed.close();
    await _replaced.close();
  }
}
