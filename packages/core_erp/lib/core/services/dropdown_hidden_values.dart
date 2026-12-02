import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'socket_service.dart';

/// Values hidden from dropdown lists, for the whole workspace (owner,
/// 2026-12-02: "give a delete × in dropdown so that wrong entries can be
/// deleted from the dropdown across app").
///
/// Most lists are the values records already carry ("Machine Made By" is every
/// make a machine has), so a wrong one cannot be deleted without changing real
/// records. It is hidden from its list instead — on every computer, kept on
/// the server (`/api/lists/hidden`); the records keep it.
///
/// One instance for the app: a dropdown is drawn in many places that have no
/// provider in common. Until [attach] there is nothing hidden and no ×.
class DropdownHiddenValues extends ChangeNotifier {
  DropdownHiddenValues._();

  static final DropdownHiddenValues instance = DropdownHiddenValues._();

  http.Client? _client;
  String _baseUrl = '';
  Map<String, Set<String>> _hidden = const {};

  /// Whether lists can be edited here — signed in, with a server.
  bool get attached => _client != null;

  /// Reads the hidden values for [baseUrl] with [client] (signed in), and
  /// reads them again whenever the live stream comes back.
  void attach({required http.Client client, required String baseUrl}) {
    _client = client;
    _baseUrl = baseUrl;
    SocketService.instance.off('realtime:reconnected', _onReconnected);
    SocketService.instance.on('realtime:reconnected', _onReconnected);
    refresh();
  }

  /// Signed out: nothing hidden, no ×.
  void detach() {
    _client = null;
    SocketService.instance.off('realtime:reconnected', _onReconnected);
    _hidden = const {};
    notifyListeners();
  }

  void _onReconnected(dynamic _) => refresh();

  Future<void> refresh() async {
    final client = _client;
    if (client == null) return;
    try {
      final response = await client.get(Uri.parse('$_baseUrl/api/lists/hidden'));
      if (response.statusCode != 200) return;
      final body = jsonDecode(response.body);
      final hidden = body is Map ? body['hidden'] : null;
      if (hidden is! Map) return;
      _hidden = {
        for (final entry in hidden.entries)
          '${entry.key}': {
            for (final value in (entry.value as List? ?? const []))
              '$value'.trim().toLowerCase(),
          },
      };
      notifyListeners();
    } catch (_) {
      // Offline: the lists show what they showed.
    }
  }

  bool isHidden(String list, String value) =>
      _hidden[list]?.contains(value.trim().toLowerCase()) ?? false;

  /// Hides [value] from [list] for everyone. Null when done; the reason when
  /// not (only someone who may change settings can).
  Future<String?> hide(String list, String value) async {
    final client = _client;
    if (client == null) return 'Not signed in.';
    try {
      final response = await client.post(
        Uri.parse('$_baseUrl/api/lists/hidden'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'list': list, 'value': value}),
      );
      if (response.statusCode == 401 || response.statusCode == 403) {
        return 'Only someone who can change settings can remove entries from a list.';
      }
      if (response.statusCode >= 300) {
        final body = jsonDecode(response.body);
        return (body is Map ? body['error'] as String? : null) ??
            'The entry could not be removed.';
      }
      _hidden = {
        ..._hidden,
        list: {...?_hidden[list], value.trim().toLowerCase()},
      };
      notifyListeners();
      return null;
    } catch (error) {
      return 'The entry could not be removed: $error';
    }
  }

  @visibleForTesting
  void debugSet(Map<String, Set<String>> hidden, {http.Client? client, String baseUrl = ''}) {
    _hidden = hidden;
    _client = client;
    _baseUrl = baseUrl;
    notifyListeners();
  }
}
