import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/spring.dart';

/// Remembers the last naming-format order saved for each raw-material form
/// (e.g. `'rivet'` or `'spring:Double Hook'`), so new forms start with it and
/// edits can offer to switch to the last order the operator used.
class NamingFormatMemory {
  NamingFormatMemory._();

  static const String _prefix = 'raw_form_name_format:';
  static final Map<String, List<NameToken>> _cache =
      <String, List<NameToken>>{};

  /// Synchronously returns the cached last-used format for [key], if any.
  static List<NameToken>? cached(String key) {
    final hit = _cache[key];
    return hit == null ? null : List<NameToken>.of(hit);
  }

  /// Loads the last-used format for [key] from cache or [SharedPreferences].
  static Future<List<NameToken>?> load(String key) async {
    final hit = _cache[key];
    if (hit != null) return List<NameToken>.of(hit);
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_prefix$key');
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      final tokens = decoded
          .whereType<Map>()
          .map((e) => NameToken.fromJson(Map<String, dynamic>.from(e)))
          .where((t) => t.block.isNotEmpty)
          .toList();
      if (tokens.isEmpty) return null;
      _cache[key] = tokens;
      return List<NameToken>.of(tokens);
    } catch (_) {
      return null;
    }
  }

  /// Saves [tokens] as the last-used format for [key] in memory and storage.
  static Future<void> save(String key, List<NameToken> tokens) async {
    if (tokens.isEmpty) return;
    final copy = List<NameToken>.of(tokens);
    _cache[key] = copy;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        '$_prefix$key',
        jsonEncode(copy.map((t) => t.toJson()).toList()),
      );
    } catch (_) {
      // Ignore storage failures (e.g. headless tests without platform channel).
    }
  }

  @visibleForTesting
  static void clearCache() => _cache.clear();
}
