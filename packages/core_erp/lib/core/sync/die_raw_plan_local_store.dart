import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../features/production_pipelines/domain/pen_paper_baseline.dart';

/// A part's die raw plans as this computer last had them.
class CachedDiePlans {
  const CachedDiePlans({required this.plans, required this.at});

  /// By die id.
  final Map<int, PenPaperBaseline> plans;

  /// When they were last read from, or saved to, the server.
  final DateTime at;
}

/// The raw material saved per die, kept on this computer for a month after it
/// was last read or saved (owner, 2026-12-04: "keep the recent a months data
/// on client's computer"), so a part opened on a slow connection shows its
/// plan at once instead of an empty panel.
///
/// What is kept here is a VIEW: the sheet shows it read only and lets it be
/// typed into only once the server has answered, so a copy that is behind the
/// server is never saved over a newer plan.
///
/// One file per workspace (server + user, see `workspaceNamespace`), so one
/// person's copy is never shown to another or on another server. Off until a
/// workspace is set — tests and the demo never touch the disk.
class DieRawPlanLocalStore {
  DieRawPlanLocalStore({Directory? directory, DateTime Function()? clock})
    : _directory = directory,
      _clock = clock ?? DateTime.now;

  /// Where the files go instead of the app's support folder — for tests,
  /// where that folder cannot be asked for.
  set directory(Directory? value) {
    _directory = value;
    _entries = null;
    _loading = null;
  }

  static final DieRawPlanLocalStore instance = DieRawPlanLocalStore();

  /// How long a part's plans are kept after they were last read or saved.
  static const Duration keepFor = Duration(days: 30);

  Directory? _directory;
  final DateTime Function() _clock;

  String? _namespace;
  Map<int, _Entry>? _entries;
  Future<void>? _loading;
  Future<void> _writing = Future<void>.value();

  /// The workspace whose copies these are; null switches the store off.
  set namespace(String? value) {
    final next = (value == null || value.trim().isEmpty) ? null : value.trim();
    if (next == _namespace) return;
    _namespace = next;
    _entries = null;
    _loading = null;
  }

  bool get enabled => _namespace != null;

  /// The part's plans as last read or saved here, or null when there are
  /// none from the last month.
  Future<CachedDiePlans?> read(int itemId) async {
    if (!enabled) return null;
    await _load();
    final entry = _entries?[itemId];
    if (entry == null || _expired(entry.at)) return null;
    return CachedDiePlans(plans: Map.of(entry.plans), at: entry.at);
  }

  /// Every plan of the part, as the server just gave them.
  Future<void> putAll(int itemId, Map<int, PenPaperBaseline> plans) async {
    if (!enabled) return;
    await _load();
    _entries?[itemId] = _Entry(plans: Map.of(plans), at: _clock());
    _save();
  }

  /// One die's plan, as the server just stored it.
  Future<void> putOne(int itemId, int dieId, PenPaperBaseline plan) async {
    if (!enabled) return;
    await _load();
    final entries = _entries;
    if (entries == null) return;
    final plans = {...?entries[itemId]?.plans, dieId: plan};
    entries[itemId] = _Entry(plans: plans, at: _clock());
    _save();
  }

  bool _expired(DateTime at) => _clock().difference(at) > keepFor;

  Future<File?> _file() async {
    final namespace = _namespace;
    if (namespace == null) return null;
    try {
      final base = _directory ?? await getApplicationSupportDirectory();
      final dir = Directory('${base.path}/die_raw_plans');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      return File('${dir.path}/$namespace.json');
    } catch (_) {
      // No place to keep it (no plugin, read-only disk): memory only.
      return null;
    }
  }

  Future<void> _load() {
    if (_entries != null) return Future<void>.value();
    return _loading ??= () async {
      final entries = <int, _Entry>{};
      try {
        final file = await _file();
        if (file != null && file.existsSync()) {
          final json = jsonDecode(await file.readAsString());
          if (json is Map<String, dynamic>) {
            for (final e in json.entries) {
              final id = int.tryParse(e.key);
              final entry = _Entry.fromJson(e.value);
              if (id != null && entry != null && !_expired(entry.at)) {
                entries[id] = entry;
              }
            }
          }
        }
      } catch (_) {
        // A damaged file is a cache miss, not an error: it is rewritten on
        // the next save.
      }
      _entries = entries;
    }();
  }

  /// Written in order, the month's old entries dropped first.
  void _save() {
    final entries = _entries;
    if (entries == null) return;
    entries.removeWhere((_, entry) => _expired(entry.at));
    final body = jsonEncode({
      for (final e in entries.entries) '${e.key}': e.value.toJson(),
    });
    _writing = _writing.then((_) async {
      try {
        final file = await _file();
        if (file == null) return;
        final temp = File('${file.path}.tmp');
        await temp.writeAsString(body, flush: true);
        await temp.rename(file.path);
      } catch (_) {
        // Kept in memory for this session; the disk copy catches up on the
        // next save.
      }
    });
  }

  /// Done writing — for tests.
  Future<void> get settled => _writing;
}

class _Entry {
  const _Entry({required this.plans, required this.at});

  final Map<int, PenPaperBaseline> plans;
  final DateTime at;

  Map<String, dynamic> toJson() => {
    'at': at.toUtc().toIso8601String(),
    'plans': {for (final e in plans.entries) '${e.key}': e.value.toJson()},
  };

  static _Entry? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final at = DateTime.tryParse(json['at']?.toString() ?? '');
    final raw = json['plans'];
    if (at == null || raw is! Map<String, dynamic>) return null;
    final plans = <int, PenPaperBaseline>{};
    for (final e in raw.entries) {
      final id = int.tryParse(e.key);
      if (id != null && e.value is Map<String, dynamic>) {
        plans[id] = PenPaperBaseline.fromJson(e.value as Map<String, dynamic>);
      }
    }
    return _Entry(plans: plans, at: at.toLocal());
  }
}
