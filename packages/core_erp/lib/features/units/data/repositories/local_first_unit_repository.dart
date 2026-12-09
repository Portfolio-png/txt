import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../../core/sync/outbox.dart';
import '../../../../core/sync/outbox_session.dart';
import '../../../../core/sync/queued_save.dart';
import '../../../../core/sync/replica_reader.dart';
import '../../../../core/sync/same_record.dart';
import '../../domain/unit_definition.dart';
import '../../domain/unit_inputs.dart';
import '../models/unit_api_models.dart';
import 'api_unit_repository.dart' show UnitApiException;
import 'unit_repository.dart';

/// Serves units reads from the local replica and queues writes through
/// [OutboxSyncEngine] (Docs/architecture/18-local-first-writes.md, Phase 2).
///
/// Without a queue (before sign-in, or when the row is not in the copy yet),
/// writes go straight to [_remote] as before.
class LocalFirstUnitRepository implements UnitRepository {
  LocalFirstUnitRepository({
    required UnitRepository remote,
    required Future<Database?> Function() replica,
    required bool Function() isHydrated,
    OutboxSyncEngine? Function()? outbox,
    ReplicaReader? reader,
    DateTime Function()? clock,
  }) : _remote = remote,
       _reader =
           reader ?? ReplicaReader(replica: replica, isHydrated: isHydrated),
       _outbox = outbox ?? (() => OutboxSession.instance.engine),
       _clock = clock ?? DateTime.now;

  final UnitRepository _remote;
  final ReplicaReader _reader;
  final OutboxSyncEngine? Function() _outbox;

  /// [other] is the record [self] names, whichever id each goes by (Q3).
  Future<bool> _isSelf(int other, int? self) async {
    if (self == null) return false;
    if (other == self) return true;
    final engine = _outbox();
    return engine != null && await QueuedSave(engine).sameRecord(other, self);
  }
  final DateTime Function() _clock;

  static const String _table = 'local_units';

  @override
  Future<void> init() => _remote.init();

  // The server's order: archived last, then unit group, name and symbol.
  @override
  Future<List<UnitDefinition>> getUnits() async {
    final local = await _reader.readAll<UnitDefinition>(
      _table,
      orderBy:
          "json_extract(raw_payload_json, '\$.isArchived') ASC, "
          "LOWER(COALESCE(json_extract(raw_payload_json, '\$.unitGroupName'), '')) ASC, "
          'LOWER(name) ASC, LOWER(symbol) ASC',
      fromJson: (json) => UnitDto.fromJson(json).toDomain(),
    );
    return local ?? _remote.getUnits();
  }

  // Not replicated: the gauge table has no local copy.
  @override
  Future<List<ConversionPoint>> getGaugePoints() => _remote.getGaugePoints();

  static String _norm(String value) =>
      value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

  Future<List<UnitDefinition>?> _knownUnits() => _reader.readAll<UnitDefinition>(
    _table,
    orderBy: 'id',
    fromJson: (json) => UnitDto.fromJson(json).toDomain(),
  );

  Future<void> _refuseDuplicate({
    required String name,
    required String symbol,
    int? excludeId,
  }) async {
    final known = await _knownUnits();
    if (known == null) return;
    final n = _norm(name);
    final s = _norm(symbol);
    for (final unit in known) {
      if (await _isSelf(unit.id, excludeId)) continue;
      if (_norm(unit.name) == n && _norm(unit.symbol) == s) {
        throw const UnitApiException(
          'A unit with the same name and symbol already exists.',
        );
      }
    }
  }

  /// Resolves family metadata from known units so a newly created or updated
  /// unit groups and sorts accurately offline before the server answers.
  Future<({int? groupId, int? baseId, String? baseName, double factor})>
  _resolveFamily({
    required String groupName,
    required double factor,
    int? excludeId,
  }) async {
    final trimmed = groupName.trim();
    if (trimmed.isEmpty) {
      return (groupId: null, baseId: null, baseName: null, factor: 1.0);
    }
    final known = await _knownUnits();
    if (known == null) {
      return (groupId: null, baseId: null, baseName: null, factor: factor);
    }
    final target = _norm(trimmed);
    int? groupId;
    UnitDefinition? base;
    for (final unit in known) {
      if (_norm(unit.unitGroupName ?? '') != target) continue;
      groupId ??= unit.unitGroupId;
      if (await _isSelf(unit.id, excludeId)) continue;
      if (unit.conversionBaseUnitId == null) {
        base ??= unit;
      }
    }
    if (base == null) {
      return (groupId: groupId, baseId: null, baseName: null, factor: 1.0);
    }
    if (factor <= 0) {
      throw const UnitApiException(
        'conversionFactor must be greater than 0 for grouped units.',
      );
    }
    return (
      groupId: groupId,
      baseId: base.id,
      baseName: base.name,
      factor: factor,
    );
  }

  @override
  Future<UnitDefinition> createUnit(CreateUnitInput input) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.createUnit(input));
    final name = input.name.trim();
    final symbol = input.symbol.trim();
    if (name.isEmpty || symbol.isEmpty) {
      throw const UnitApiException('name and symbol are required.');
    }
    await _refuseDuplicate(name: name, symbol: symbol);
    final family = await _resolveFamily(
      groupName: input.unitGroupName,
      factor: input.conversionFactor,
    );
    final body = CreateUnitRequest.fromInput(input).toJson();
    final stamp = _clock().toUtc().toIso8601String();
    final groupName = input.unitGroupName.trim();
    final saved = await QueuedSave(engine).save(
      table: _table,
      operationType: 'units.create',
      method: 'POST',
      endpoint: '/api/units',
      body: body,
      row: (_) => <String, dynamic>{
        'name': name,
        'symbol': symbol,
        'notes': input.notes.trim(),
        'unitGroupId': family.groupId,
        'unitGroupName': groupName.isEmpty ? null : groupName,
        'conversionFactor': family.factor,
        'conversionBaseUnitId': family.baseId,
        'conversionBaseUnitName': family.baseName,
        'conversionType': 'linear',
        'isArchived': false,
        'usageCount': 0,
        'createdAt': stamp,
        'updatedAt': stamp,
      },
      label: 'Unit $name ($symbol)',
    );
    return UnitDto.fromJson(saved.row).toDomain();
  }

  @override
  Future<UnitDefinition> updateUnit(UpdateUnitInput input) async {
    final engine = _outbox();
    final stored = engine == null ? null : await _stored(input.id);
    if (engine == null || stored == null) {
      return _wrote(_remote.updateUnit(input));
    }
    final name = input.name.trim();
    final symbol = input.symbol.trim();
    if (name.isEmpty || symbol.isEmpty) {
      throw const UnitApiException('name and symbol are required.');
    }
    await _refuseDuplicate(name: name, symbol: symbol, excludeId: input.id);
    final family = await _resolveFamily(
      groupName: input.unitGroupName,
      factor: input.conversionFactor,
      excludeId: input.id,
    );
    final groupName = input.unitGroupName.trim();
    final usageCount = (stored['usageCount'] as num?)?.toInt() ?? 0;
    if (usageCount > 0) {
      final changed =
          _norm('${stored['name'] ?? ''}') != _norm(name) ||
          _norm('${stored['symbol'] ?? ''}') != _norm(symbol) ||
          _norm('${stored['unitGroupName'] ?? ''}') != _norm(groupName) ||
          ((stored['conversionFactor'] as num?)?.toDouble() ?? 1.0) !=
              family.factor;
      if (changed) {
        throw const UnitApiException(
          'Used units cannot change identity or conversion details.',
        );
      }
    }
    final body = UpdateUnitRequest.fromInput(input).toJson();
    final q = QueuedSave(engine);
    final saved = await q.save(
      table: _table,
      operationType: 'units.update',
      method: 'PATCH',
      endpoint: '/api/units/${await q.ref(input.id)}',
      body: body,
      id: input.id,
      row: (_) => <String, dynamic>{
        ...stored,
        'name': name,
        'symbol': symbol,
        'notes': input.notes.trim(),
        'unitGroupId': family.groupId,
        'unitGroupName': groupName.isEmpty ? null : groupName,
        'conversionFactor': family.factor,
        'conversionBaseUnitId': family.baseId,
        'conversionBaseUnitName': family.baseName,
        'updatedAt': _clock().toUtc().toIso8601String(),
      },
      label: 'Unit $name ($symbol)',
    );
    return UnitDto.fromJson(saved.row).toDomain();
  }

  @override
  Future<void> deleteUnit(int id) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.deleteUnit(id));
    final stored = await _stored(id);
    final key = await QueuedSave(engine).keyOf(id) ?? id;
    await engine.record(
      operationType: 'units.delete',
      method: 'DELETE',
      endpoint: '/api/units/${await engine.pathId(id)}',
      body: null,
      preview: (_) => OutboxPreview.delete(
        table: _table,
        key: key,
        label: 'Removed ${stored?['name'] ?? 'unit'}',
      ),
    );
  }

  Future<Map<String, dynamic>?> _stored(int id) => _reader.readOne(
    _table,
    keyColumn: 'id',
    key: id,
    fromJson: (json) => json,
    evenIfBehind: true,
  );

  /// A write just went to the server: until the replica has applied it, reads
  /// of what it touched go to the network.
  Future<T> _wrote<T>(Future<T> write) => write.whenComplete(() {
    for (final table in const <String>[_table]) {
      _reader.wrote(table);
    }
  });
}
