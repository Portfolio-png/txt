import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/config_service.dart';
import '../services/socket_service.dart';
import 'workspace_profile.dart';

/// What the signed-in server's workspace is set to, and the one place that
/// turns it into what the screens ask (doc 19).
///
/// The answer arrives with every sign-in and again whenever a super admin
/// changes it, so every computer on a server draws the same layout without a
/// restart. Until a server has answered, nothing is applied and the app is
/// exactly what it was before workspace types — which is also what an app
/// that never wires this (the challan apps) keeps.
class WorkspaceStore extends ChangeNotifier {
  WorkspaceStore({ConfigService? config})
    : _config = config ?? ConfigService.instance;

  static final WorkspaceStore instance = WorkspaceStore();

  final ConfigService _config;

  WorkspaceSetting? _setting;
  String? _server;

  /// What the server said, or null if none has.
  WorkspaceSetting? get setting => _setting;

  /// What the screens are drawn from. [WorkspaceProfile.manufacturing] until
  /// a server says otherwise, and for a type this build does not know.
  WorkspaceProfile get profile => WorkspaceProfile.forMode(_setting?.mode);

  /// A server set to a type added after this build: the layout shown is the
  /// manufacturing one, and it is wrong for them until the app is updated.
  bool get typeIsUnknownHere =>
      _setting != null && !WorkspaceProfile.knows(_setting!.mode);

  static String _lastDbKey(String server) => 'workspace_last_db.$server';

  static String _cacheKey(String server, {String? dbId}) {
    final trimmed = dbId?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      return 'workspace_setting.$server.$trimmed';
    }
    return 'workspace_setting.$server';
  }

  /// Names the server (and optionally database [dbId]) this app talks to,
  /// applying what it last said so an offline cold start opens in the right
  /// layout. A sign-in that answered first is newer and is left alone.
  Future<void> open(String baseUrl, {String? dbId}) async {
    _server = baseUrl;
    try {
      final prefs = await SharedPreferences.getInstance();
      final resolvedDbId = (dbId != null && dbId.trim().isNotEmpty)
          ? dbId.trim()
          : prefs.getString(_lastDbKey(baseUrl));
      final kept =
          prefs.getString(_cacheKey(baseUrl, dbId: resolvedDbId)) ??
          (resolvedDbId != null ? prefs.getString(_cacheKey(baseUrl)) : null);
      if (kept == null || _setting != null) return;
      _take(WorkspaceSetting.tryParse(jsonDecode(kept)));
    } catch (_) {
      // Nothing kept, or unreadable: the next sign-in says.
    }
  }

  /// Applies what the server said: the `workspace` of a sign-in, of
  /// `/api/workspace`, or of a `workspace_changed` event. Anything else is
  /// ignored — a server from before workspace types sends none, and must not
  /// undo what is applied.
  void apply(Object? answer) {
    // The latest answer stands, whatever its version: a factory reset takes
    // a server back to version 0, and that is news, not an old answer.
    final setting = WorkspaceSetting.tryParse(answer);
    if (!_take(setting)) return;
    final server = _server;
    if (server == null) return;
    unawaited(_keep(server, setting!));
  }

  bool _take(WorkspaceSetting? setting) {
    if (setting == null || setting == _setting) return false;
    _setting = setting;
    _config.applyWorkspace(profile);
    notifyListeners();
    return true;
  }

  Future<void> _keep(String server, WorkspaceSetting setting) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _cacheKey(server, dbId: setting.dbId),
        jsonEncode(setting.toJson()),
      );
      if (setting.dbId != null && setting.dbId!.isNotEmpty) {
        await prefs.setString(_lastDbKey(server), setting.dbId!);
      }
    } catch (_) {
      // Not kept: the next sign-in says again.
    }
  }

  void Function(dynamic)? _onChanged;
  void Function(dynamic)? _onReconnected;
  SocketService? _socket;

  /// Follows the server's live events: a change by a super admin reaches
  /// every signed-in computer at once. The stream does not replay what it
  /// missed while down, so on every reconnect [refresh] asks again.
  void follow(SocketService socket, {required Future<void> Function() refresh}) {
    unfollow();
    _socket = socket;
    _onChanged = apply;
    _onReconnected = (_) => unawaited(refresh().catchError((_) {}));
    socket.on('workspace_changed', _onChanged!);
    socket.on('realtime:reconnected', _onReconnected!);
  }

  void unfollow() {
    final socket = _socket;
    if (socket == null) return;
    if (_onChanged != null) socket.off('workspace_changed', _onChanged);
    if (_onReconnected != null) {
      socket.off('realtime:reconnected', _onReconnected);
    }
    _socket = null;
  }

  /// Back to no workspace type at all (tests).
  @visibleForTesting
  void reset() {
    unfollow();
    _setting = null;
    _server = null;
    _config.applyWorkspace(null);
    notifyListeners();
  }
}
