import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../database/local_database_helper.dart';
import '../database/sync_metadata_store.dart';
import '../services/socket_service.dart';
import 'delta_sync_engine.dart';
import 'outbox_session.dart';
import 'replica_api.dart';
import 'replica_sync_service.dart';

/// The signed-in user's replica, for the whole app.
///
/// One place that opens it, wires the change stream into it and catches it
/// up, so the desktop and the phone run the same code — the replica's traps
/// (the cursor that never moved, the copy read mid-replay, the row read before
/// its change landed) were each fixed once and must stay fixed in both.
class ReplicaSession {
  ReplicaSession._();

  static final ReplicaSession instance = ReplicaSession._();

  ReplicaSyncService? _service;
  Set<String>? _tables;
  Set<String> _extraTables = const <String>{};
  Future<void> _opChain = Future<void>.value();

  Future<void> _serialize(Future<void> Function() task) {
    final next = _opChain.then((_) => task(), onError: (_) => task());
    _opChain = next.catchError((_) {});
    return next;
  }

  final StreamController<Set<String>> _changedTables = StreamController<Set<String>>.broadcast();
  StreamSubscription<Set<String>>? _changedRelay;

  final StreamController<void> _workspaceReplaced = StreamController<void>.broadcast();
  StreamSubscription<void>? _replacedRelay;

  /// The replica was thrown away for a fresh copy — the workspace was wiped
  /// (Clear Data, a demo reload), here or on another computer. The app
  /// re-reads every provider on it, or its dropdowns keep offering records
  /// that are gone. Outlives a service swap, like [changedTables].
  Stream<void> get workspaceReplaced => _workspaceReplaced.stream;

  /// The local tables the replica just applied changes to — live, or on a
  /// catch-up. Outlives a service swap (sign-in as someone else), so a provider
  /// can listen once.
  Stream<Set<String>> get changedTables => _changedTables.stream;

  /// Null until [start] has run once.
  ReplicaSyncService? get service => _service;

  /// Whether a local-first repository may read the replica now.
  bool get isHydrated => _service?.isHydrated ?? false;

  /// When the replica last caught up, as the server's own clock does not
  /// matter here: it is "how old is what this screen shows".
  final ValueNotifier<DateTime?> lastSyncedAt = ValueNotifier<DateTime?>(null);

  /// Opens [namespace]'s replica and follows the changelog.
  ///
  /// [tables] limits it to the server tables a client's screens read (the
  /// phone's); null holds every table that is not opt-in. [extraTables] adds
  /// the opt-in ones this workspace uses (`WorkspaceProfile.replicaTables`).
  /// Failure is survivable on purpose: a replica that never opened leaves
  /// `isHydrated` false, and every local-first repository then reads the
  /// network, as the app did before it had one.
  Future<void> start({
    required http.Client client,
    required String baseUrl,
    required String namespace,
    Set<String>? tables,
    Set<String> extraTables = const <String>{},
    bool catchUp = true,
  }) => _serialize(() => _start(
    client: client,
    baseUrl: baseUrl,
    namespace: namespace,
    tables: tables,
    extraTables: extraTables,
    catchUp: catchUp,
  ));

  Future<void> _start({
    required http.Client client,
    required String baseUrl,
    required String namespace,
    Set<String>? tables,
    Set<String> extraTables = const <String>{},
    bool catchUp = true,
  }) async {
    try {
      final api = ReplicaApi(client: client, baseUrl: baseUrl);
      if (_service == null || !setEquals(_tables, tables) || !setEquals(_extraTables, extraTables)) {
        await _service?.stop();
        _tables = tables;
        _extraTables = extraTables;
        _service = ReplicaSyncService(
          fetchRecord: api.fetchRecord,
          fetchList: api.fetchList,
          fetchChangesSince: api.fetchChangesSince,
          fetchChangesPage: api.fetchChangesPage,
          fetchBootstrap: () => api.fetchBootstrap(tables: tables),
          fetchTables: (names) => api.fetchBootstrap(tables: names),
          tables: tables,
          extraTables: extraTables,
          onFreshCopy: _forgetSentAfterFreshCopy,
        );
        await _changedRelay?.cancel();
        _changedRelay = _service!.changedTables.listen(_changedTables.add);
        await _replacedRelay?.cancel();
        _replacedRelay = _service!.replaced.listen((_) => _workspaceReplaced.add(null));
      }
      final service = _service!;
      await service.start(namespace);
      SocketService.instance.off('table-change', _onTableChange);
      SocketService.instance.on('table-change', _onTableChange);
      SocketService.instance.off('workspace_reset', _onWorkspaceReset);
      SocketService.instance.on('workspace_reset', _onWorkspaceReset);
      // Whenever the change stream comes up — a reconnect, or the first
      // connect of a phone that started offline — whatever happened while it
      // was down is replayed. One small request when nothing did.
      SocketService.instance.streamLive.removeListener(_onStreamLive);
      SocketService.instance.streamLive.addListener(_onStreamLive);
      // An offline start skips it: the server is known to be away, and the
      // copy should answer at once rather than after a request times out.
      if (catchUp) await service.catchUp();
      await _readLastSync();
    } catch (error) {
      debugPrint('Replica unavailable, staying on the network: $error');
    }
  }

  /// Stops replica sync and closes the open local database on sign-out,
  /// serialized with [start] so logout/login cannot race DB handles.
  Future<void> stop() => _serialize(() async {
    SocketService.instance.off('table-change', _onTableChange);
    SocketService.instance.off('workspace_reset', _onWorkspaceReset);
    SocketService.instance.streamLive.removeListener(_onStreamLive);
    await _changedRelay?.cancel();
    _changedRelay = null;
    await _replacedRelay?.cancel();
    _replacedRelay = null;
    final current = _service;
    _service = null;
    _tables = null;
    _extraTables = const <String>{};
    if (current != null) {
      await current.stop().catchError((_) {});
    }
    await LocalDatabaseHelper.instance.close().catchError((_) {});
    lastSyncedAt.value = null;
  });

  /// The last changelog id this copy has applied, or null when there is no
  /// copy to ask. Compared with the server's head, it says how far behind the
  /// copy is (the Sync Health screen).
  Future<int?> cursor() async {
    if (_service == null) return null;
    try {
      final db = await LocalDatabaseHelper.instance.database;
      return await SyncMetadataStore(db).lastChangelogId();
    } catch (_) {
      return null;
    }
  }

  /// Why and when this copy last replaced the one before it, or null when it
  /// never has (or there is no copy). For the Sync Health screen: a rebuild
  /// downloads the whole workspace again and shows nothing while it does.
  Future<({String reason, DateTime? at})?> lastRebuild() async {
    if (_service == null) return null;
    try {
      final meta = SyncMetadataStore(await LocalDatabaseHelper.instance.database);
      final reason = await meta.read(SyncMetadataStore.lastRebuildReasonKey);
      if (reason == null || reason.isEmpty) return null;
      final at = await meta.read(SyncMetadataStore.lastRebuildAtKey);
      return (reason: reason, at: at == null ? null : DateTime.tryParse(at)?.toLocal());
    } catch (_) {
      return null;
    }
  }

  /// The tables waiting to be filled on their own (server names), or empty.
  Future<Set<String>> pendingTables() async {
    if (_service == null) return const <String>{};
    try {
      return await SyncMetadataStore(await LocalDatabaseHelper.instance.database).pendingRefills();
    } catch (_) {
      return const <String>{};
    }
  }

  Future<void> _readLastSync() async {
    try {
      final db = await LocalDatabaseHelper.instance.database;
      final raw = await SyncMetadataStore(db).read(SyncMetadataStore.lastSyncAtKey);
      lastSyncedAt.value = raw == null ? null : DateTime.tryParse(raw)?.toLocal();
    } catch (_) {
      // Unknown is shown as unknown; nothing depends on it.
    }
  }

  void _onStreamLive() {
    final service = _service;
    if (service == null || !SocketService.instance.streamLive.value) return;
    service.catchUp().then((_) => _readLastSync());
  }

  /// The queue's sent writes, as they stood before a catch-up; if it takes a
  /// fresh copy they leave the overlay (OutboxStore.forgetChangeIds).
  static Future<Future<void> Function()> _forgetSentAfterFreshCopy() async {
    // The queue opens beside the replica at sign-in; the first catch-up must
    // not find it missing and skip it.
    await OutboxSession.instance.ready;
    final store = OutboxSession.instance.engine?.store;
    if (store == null) return () async {};
    try {
      final sent = await store.awaitingReplica();
      return () async {
        try {
          await store.forgetChangeIds(sent);
        } catch (_) {
          // A closed outbox (sign-out mid catch-up): nothing left to show.
        }
      };
    } catch (_) {
      return () async {};
    }
  }

  /// The workspace was wiped. The catch-up finds the hole the wipe left in
  /// the changelog and takes a fresh copy, which fires [workspaceReplaced].
  void _onWorkspaceReset(dynamic _) {
    final service = _service;
    if (service == null) return;
    service.catchUp().then((_) => _readLastSync());
  }

  void _onTableChange(dynamic data) {
    if (data is! Map) return;
    final table = '${data['table'] ?? ''}';
    if (table.isEmpty) return;
    // A wipe's marker row (replayed on a reconnect). Applied as a change, the
    // engine would credit it and move the cursor over the hole that tells the
    // catch-up to take a fresh copy; this is what catching up is for instead.
    if (table == 'workspace') {
      _onWorkspaceReset(null);
      return;
    }
    final changelogId = data['changelogId'];
    _service?.onTableChange(
      TableChange(
        table: table,
        recordId: data['id'] ?? 0,
        action: '${data['action'] ?? 'UPDATE'}',
        changelogId: changelogId is num ? changelogId.toInt() : 0,
      ),
    );
    lastSyncedAt.value = DateTime.now();
  }
}
