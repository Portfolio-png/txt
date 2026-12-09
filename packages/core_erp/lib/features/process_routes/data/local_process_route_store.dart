import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../core/sync/outbox.dart';
import '../../../core/sync/outbox_session.dart';
import '../../../core/sync/queued_save.dart';
import '../../../core/sync/replica_reader.dart';
import '../../../core/sync/same_record.dart';
import '../domain/part_route.dart';
import '../domain/process_stage.dart';
import 'process_route_service.dart';

/// Local-first stage master and standing-routes read/write helper backed by
/// [ReplicaReader] and [OutboxSyncEngine] (Docs/architecture/18-local-first-
/// writes.md, Phase 3).
class LocalProcessRouteStore {
  LocalProcessRouteStore({
    required Future<Database?> Function() replica,
    required bool Function() isHydrated,
    OutboxSyncEngine? Function()? outbox,
    ReplicaReader? reader,
  }) : _reader =
           reader ?? ReplicaReader(replica: replica, isHydrated: isHydrated),
       _outbox = outbox ?? (() => OutboxSession.instance.engine);

  final ReplicaReader _reader;
  final OutboxSyncEngine? Function() _outbox;

  static const String _stagesTable = 'local_process_stages';
  static const String _itemsTable = 'local_items';

  Future<List<ProcessStage>?> stages({bool includeInactive = false}) async {
    final all = await _reader.readAll<ProcessStage>(
      _stagesTable,
      orderBy: 'position ASC, id ASC',
      fromJson: ProcessStage.fromJson,
    );
    if (all == null) return null;
    if (includeInactive) return all;
    return [
      for (final stage in all)
        if (stage.active) stage,
    ];
  }

  Future<ProcessStage?> createStage(String cleanName) async {
    final engine = _outbox();
    if (engine == null) return null;
    final existing = await stages(includeInactive: true);
    if (existing == null) return null;
    final needle = cleanName.toLowerCase();
    for (final stage in existing) {
      if (stage.name.trim().toLowerCase() == needle && stage.active) {
        return stage;
      }
    }
    final maxPos = existing.fold<int>(
      0,
      (max, s) => s.position > max ? s.position : max,
    );
    final code =
        cleanName
            .toLowerCase()
            .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
            .replaceAll(RegExp(r'^-+|-+$'), '')
            .ifEmpty('stage');
    final saved = await QueuedSave(engine).save(
      table: _stagesTable,
      operationType: 'processStages.create',
      method: 'POST',
      endpoint: '/api/process-stages',
      body: <String, dynamic>{'name': cleanName},
      row: (_) => <String, dynamic>{
        'code': code,
        'name': cleanName,
        'position': maxPos + 1,
        'repeatable': false,
        'active': true,
        'uses': 0,
      },
      label: 'Stage $cleanName',
    );
    return ProcessStage.fromJson(saved.row);
  }

  Future<bool> retireStage(int id) async {
    final engine = _outbox();
    if (engine == null) return false;
    final q = QueuedSave(engine);
    final key = await q.keyOf(id) ?? id;
    final stored = await _reader.readOne<Map<String, dynamic>>(
      _stagesTable,
      keyColumn: 'id',
      key: id,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    if (stored == null) return false;
    final stage = ProcessStage.fromJson(stored);
    if (stage == null || !stage.active) {
      throw ProcessRouteException(
        'That stage is not in the list.',
        code: 'stage_not_found',
      );
    }
    final items = await _reader.readAll<Map<String, dynamic>>(
      _itemsTable,
      orderBy: 'id',
      fromJson: (json) => json,
    );
    var uses = 0;
    if (items != null) {
      for (final item in items) {
        for (final rawRoute in (item['routes'] as List<dynamic>? ?? const [])) {
          if (rawRoute is! Map) continue;
          if ('${rawRoute['status'] ?? ''}' == 'retired') continue;
          final steps = rawRoute['steps'] as List<dynamic>? ?? const [];
          // The server's routes carry stage_id, a route saved here stageId;
          // either may be a stage made here and numbered since (Q2). Read
          // as stageId only, a stage in use counted as unused and retired.
          var matches = false;
          for (final s in steps) {
            if (s is! Map) continue;
            final raw = s['stageId'] ?? s['stage_id'];
            final stepStage = raw is num ? raw.toInt() : int.tryParse('$raw');
            if (await q.sameRecord(stepStage, key)) {
              matches = true;
              break;
            }
          }
          if (matches) uses += 1;
        }
      }
    }
    if (uses > 0) {
      throw ProcessRouteException(
        '${stage.name} is in $uses route${uses == 1 ? '' : 's'}. '
        'Take it out of ${uses == 1 ? 'that route' : 'them'} first.',
        code: 'stage_in_use',
      );
    }
    await engine.record(
      operationType: 'processStages.retire',
      method: 'DELETE',
      endpoint: '/api/process-stages/${await engine.pathId(id)}',
      body: null,
      preview: (_) => OutboxPreview.upsert(
        table: _stagesTable,
        key: key,
        row: <String, dynamic>{...stored, 'active': false},
        label: 'Retired stage ${stage.name}',
        answerIsRecord: false,
      ),
    );
    return true;
  }

  /// Standing route per part (active, or newest draft if no active route)
  /// extracted from the full item records in `local_items`.
  Future<List<PartRoute>?> standingRoutes() async {
    final items = await _reader.readAll<Map<String, dynamic>>(
      _itemsTable,
      orderBy: 'id',
      fromJson: (json) => json,
    );
    if (items == null) return null;
    if (items.isNotEmpty && !items.any((i) => i.containsKey('routes'))) {
      return null;
    }
    final out = <PartRoute>[];
    for (final item in items) {
      final rawRoutes = item['routes'] as List<dynamic>? ?? const [];
      PartRoute? standing;
      for (final r in rawRoutes) {
        if (r is! Map) continue;
        final route = PartRoute.fromJson(r.cast<String, dynamic>());
        if (route == null || route.status == RouteStatus.retired) continue;
        standing ??= route;
        if (route.isActive) {
          standing = route;
          break;
        }
      }
      if (standing != null) out.add(standing);
    }
    return out;
  }
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}
