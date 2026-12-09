import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../database/pii_vault.dart';
import '../media/file_cache.dart';
import '../services/socket_service.dart';
import 'asset_upload_step.dart';
import 'generic_upload_step.dart';
import 'outbox.dart';
import 'pending_overlay.dart';
import 'po_upload_step.dart';
import 'replica_session.dart';

/// The signed-in user's outbox, for the whole app (desktop and phone alike).
///
/// Opened at sign-in, beside the replica; drained whenever the change stream
/// comes up (the connection is back) as well as on every new write and on its
/// own backoff timer.
class OutboxSession {
  OutboxSession._();

  static final OutboxSession instance = OutboxSession._();

  OutboxSyncEngine? _engine;
  String? _namespace;
  final StreamController<void> _changes = StreamController<void>.broadcast();
  StreamSubscription<void>? _relay;
  Future<void> _opChain = Future<void>.value();

  /// Null until [start] has opened this user's outbox (or after [stop]).
  OutboxSyncEngine? get engine => _engine;

  /// The outbox moved: a write queued, sent, refused, retried or discarded.
  Stream<void> get changes => _changes.stream;

  /// Done once the latest serialized [start] or [stop] finishes.
  Future<void> get ready => _opChain;

  Future<void> _serialize(Future<void> Function() task) {
    final next = _opChain.then((_) => task(), onError: (_) => task());
    _opChain = next.catchError((_) {});
    return next;
  }

  Future<void> start({
    required http.Client client,
    required String baseUrl,
    required String namespace,
  }) => _serialize(() => _start(client: client, baseUrl: baseUrl, namespace: namespace));

  Future<void> _start({
    required http.Client client,
    required String baseUrl,
    required String namespace,
  }) async {
    if (_engine != null && _namespace == namespace) {
      unawaited(_engine!.drain());
      return;
    }
    try {
      await _teardownEngine();
      await PiiVault.instance.ensureKey();
      // Stored files kept on this computer, per workspace (doc 18, Files).
      await FileCache.instance.open(namespace);
      final store = await OutboxStore.open(namespace);
      await store.prune(DateTime.now());
      _namespace = namespace;
      _engine = OutboxSyncEngine(
        store: store,
        client: client,
        baseUrl: baseUrl,
        // A photo is three steps, made when it is sent (doc 18).
        runners: const {
          AssetUploadStep.operationType: AssetUploadStep.run,
          GenericUploadStep.operationType: GenericUploadStep.run,
          PoUploadStep.operationType: PoUploadStep.run,
        },
      );
      _relay = _engine!.changes.listen((_) => _changes.add(null));
      SocketService.instance.streamLive.removeListener(_onLive);
      SocketService.instance.streamLive.addListener(_onLive);
      // What the queue holds shows on screen until the replica has it
      // (Docs/architecture/18-local-first-writes.md).
      PendingOverlay.instance.attach(
        replicaCursor: ReplicaSession.instance.cursor,
        outboxChanges: _changes.stream,
        replicaChanges: ReplicaSession.instance.changedTables,
      );
      _changes.add(null);
      unawaited(_engine!.drain());
    } catch (error) {
      // No outbox means writes behave as before: online, or an error.
      debugPrint('Outbox unavailable: $error');
    }
  }

  /// Stops background draining, closes the active engine, and wipes in-memory
  /// caches/keys on sign-out, serialized with [start] to eliminate races.
  Future<void> stop() => _serialize(() async {
    await _teardownEngine();
    PendingOverlay.instance.clear();
    PiiVault.instance.clearMemory();
    FileCache.instance.clearMemory();
    _changes.add(null);
  });

  Future<void> _teardownEngine() async {
    SocketService.instance.streamLive.removeListener(_onLive);
    await _relay?.cancel();
    _relay = null;
    final current = _engine;
    _engine = null;
    _namespace = null;
    if (current != null) {
      current.dispose();
      await current.store.db.close().catchError((_) {});
    }
  }

  void _onLive() {
    if (SocketService.instance.streamLive.value) unawaited(_engine?.drain());
  }
}
