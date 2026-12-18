import 'package:flutter/foundation.dart';

/// Where a file queued on this computer is on its way to the server.
enum UploadPhase {
  /// Kept here, not started: no connection yet, or the queue is busy.
  waiting,

  /// Its bytes are going out; [UploadState.sent] of [UploadState.total].
  sending,

  /// It reached storage.
  stored,

  /// The server would not take it; [UploadState.why] says why.
  refused,
}

@immutable
class UploadState {
  const UploadState(this.phase, {this.sent = 0, this.total = 0, this.why});

  final UploadPhase phase;
  final int sent;
  final int total;
  final String? why;

  /// 0 to 1, or null when how far is not known.
  double? get fraction => switch (phase) {
    UploadPhase.stored => 1,
    UploadPhase.sending when total > 0 => (sent / total).clamp(0.0, 1.0),
    UploadPhase.waiting => 0,
    _ => null,
  };

  int get percent => ((fraction ?? 0) * 100).floor();
}

/// How far each file the queue sends has got (owner, 2026-12-16: "a
/// miniature loading bar that shows the file is being uploaded"). Kept by
/// the queue's entry id and read by the key a record carries meanwhile
/// (`paper-file:<id>` or `paper-file-key:<id>`). Held in memory only: after a
/// restart a file still queued reads as waiting until it goes again.
class UploadProgress extends ChangeNotifier {
  UploadProgress();

  static final UploadProgress instance = UploadProgress();

  final Map<String, UploadState> _byEntry = <String, UploadState>{};

  /// The queue entry a record's file key stands for, or null when the key
  /// is the server's own (the file is there).
  static String? entryOfKey(String key) {
    for (final prefix in const ['paper-file-key:', 'paper-file:']) {
      if (key.startsWith(prefix)) {
        final id = key.substring(prefix.length).trim();
        return id.isEmpty ? null : id;
      }
    }
    return null;
  }

  UploadState? ofEntry(String entryId) => _byEntry[entryId];

  /// Null when [key] is already the server's. A queued file this run has not
  /// heard of yet is waiting.
  UploadState? ofKey(String key) {
    final id = entryOfKey(key);
    if (id == null) return null;
    return _byEntry[id] ?? const UploadState(UploadPhase.waiting);
  }

  void queued(String entryId, int total) =>
      _set(entryId, UploadState(UploadPhase.waiting, total: total));

  /// [sent] of [total] bytes have gone. Heard at most once a percent.
  void sending(String entryId, int sent, int total) {
    final before = _byEntry[entryId];
    final now = UploadState(UploadPhase.sending, sent: sent, total: total);
    if (before != null &&
        before.phase == UploadPhase.sending &&
        before.percent == now.percent &&
        sent < total) {
      _byEntry[entryId] = now;
      return;
    }
    _set(entryId, now);
  }

  void stored(String entryId) {
    final before = _byEntry[entryId];
    _set(
      entryId,
      UploadState(
        UploadPhase.stored,
        sent: before?.total ?? 0,
        total: before?.total ?? 0,
      ),
    );
  }

  /// Not this time; the queue tries again.
  void retrying(String entryId) {
    final before = _byEntry[entryId];
    if (before == null) return;
    _set(entryId, UploadState(UploadPhase.waiting, total: before.total));
  }

  /// Refused for good. Only a file this run has heard of: the queue says
  /// this of every kind of entry.
  void refused(String entryId, String why) {
    final before = _byEntry[entryId];
    if (before == null) return;
    _set(
      entryId,
      UploadState(UploadPhase.refused, total: before.total, why: why),
    );
  }

  void _set(String entryId, UploadState state) {
    _byEntry[entryId] = state;
    notifyListeners();
  }

  @visibleForTesting
  void clear() {
    _byEntry.clear();
    notifyListeners();
  }
}
