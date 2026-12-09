import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../../core/sync/generic_upload_step.dart';
import '../../../../core/sync/outbox.dart';
import '../../../../core/sync/outbox_session.dart';
import '../../../../core/sync/queued_save.dart';
import '../../../../core/sync/replica_reader.dart';
import '../../../../core/sync/same_record.dart';
import '../domain/die_maker.dart';
import 'die_maker_repository.dart';

/// Serves die maker reads from the local replica and queues writes through
/// [OutboxSyncEngine] (Docs/architecture/18-local-first-writes.md, Phase 3).
class LocalFirstDieMakerRepository implements DieMakerRepository {
  LocalFirstDieMakerRepository({
    required DieMakerRepository remote,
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

  final DieMakerRepository _remote;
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

  static const String _table = 'local_die_makers';
  static const String _diesTable = 'local_dies';

  @override
  Future<List<DieMaker>> list({bool includeArchived = false}) async {
    final local = await _reader.readAll<DieMaker>(
      _table,
      orderBy: 'is_archived ASC, LOWER(name) ASC, id ASC',
      fromJson: DieMaker.fromJson,
    );
    if (local == null) return _remote.list(includeArchived: includeArchived);
    if (includeArchived) return local;
    return [
      for (final m in local)
        if (!m.isArchived) m,
    ];
  }

  static String _norm(String value) => value.trim().toLowerCase();

  void _checkGst(String? gst) {
    final trimmed = (gst ?? '').trim();
    if (trimmed.isNotEmpty && trimmed.length != 15) {
      throw DieMakerException('A GST number is 15 characters.');
    }
  }

  Future<void> _refuseDuplicate(String name, {int? excludeId}) async {
    final known = await _reader.readAll<DieMaker>(
      _table,
      orderBy: 'id',
      fromJson: DieMaker.fromJson,
    );
    if (known == null) return;
    final needle = _norm(name);
    for (final m in known) {
      if (await _isSelf(m.id, excludeId)) continue;
      if (_norm(m.name) == needle) {
        throw DieMakerException(
          excludeId == null
              ? '"${m.name}" is already a die maker.'
              : 'Another die maker already has that name.',
          code: 'die_maker_duplicate',
          existingId: m.id,
        );
      }
    }
  }

  Future<Map<String, dynamic>?> _stored(int id) => _reader.readOne(
    _table,
    keyColumn: 'id',
    key: id,
    fromJson: (json) => json,
    evenIfBehind: true,
  );

  @override
  Future<DieMaker> create(DieMakerInput input) async {
    final engine = _outbox();
    if (engine == null) {
      GenericUploadStep.refuseWaitingFiles([input.logoUrl, input.photoUrl]);
      return _wrote(_remote.create(input));
    }
    final name = (input.name ?? '').trim();
    if (name.isEmpty) {
      throw DieMakerException('A die maker needs a name.');
    }
    _checkGst(input.gstNumber);
    await _refuseDuplicate(name);
    final body = input.toJson();
    final stamp = _clock().toUtc().toIso8601String();
    final saved = await QueuedSave(engine).save(
      table: _table,
      operationType: 'dieMakers.create',
      method: 'POST',
      endpoint: '/api/die-makers',
      body: body,
      row: (_) => <String, dynamic>{
        ...body,
        'name': name,
        if (input.addressParts != null) 'address': input.addressParts!.oneLine,
        'isArchived': false,
        'usageCount': 0,
        'createdAt': stamp,
        'updatedAt': stamp,
      },
      label: 'Die maker $name',
    );
    return DieMaker.fromJson(saved.row);
  }

  @override
  Future<DieMaker> update(DieMakerInput input) async {
    final id = input.id;
    if (id == null) {
      throw DieMakerException('An update needs the die maker it is updating.');
    }
    final engine = _outbox();
    final stored = engine == null ? null : await _stored(id);
    if (engine == null || stored == null) {
      GenericUploadStep.refuseWaitingFiles([input.logoUrl, input.photoUrl]);
      return _wrote(_remote.update(input));
    }
    final name = input.name?.trim();
    if (name != null && name.isEmpty) {
      throw DieMakerException('A die maker needs a name.');
    }
    _checkGst(input.gstNumber);
    if (name != null) await _refuseDuplicate(name, excludeId: id);
    final body = input.toJson();
    final q = QueuedSave(engine);
    final labelName = name ?? '${stored['name'] ?? 'die maker'}'.trim();
    final saved = await q.save(
      table: _table,
      operationType: 'dieMakers.update',
      method: 'PATCH',
      endpoint: '/api/die-makers/${await q.ref(id)}',
      body: body,
      id: id,
      row: (_) => <String, dynamic>{
        ...stored,
        ...body,
        'name': ?name,
        if (input.addressParts != null) 'address': input.addressParts!.oneLine,
        'updatedAt': _clock().toUtc().toIso8601String(),
      },
      label: 'Die maker $labelName',
    );
    return DieMaker.fromJson(saved.row);
  }

  @override
  Future<bool> remove(int id) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.remove(id));
    final q = QueuedSave(engine);
    final key = await q.keyOf(id) ?? id;
    final stored = await _stored(id);
    var inUse = ((stored?['usageCount'] as num?)?.toInt() ?? 0) > 0;
    if (!inUse) {
      final dies = await _reader.readAll<Map<String, dynamic>>(
        _diesTable,
        orderBy: 'id',
        fromJson: (json) => json,
      );
      if (dies != null) {
        inUse = dies.any(
          (d) => (d['dieMakerId'] as num?)?.toInt() == key,
        );
      }
    }
    final name = '${stored?['name'] ?? 'die maker'}';
    final stamp = _clock().toUtc().toIso8601String();
    await engine.record(
      operationType: 'dieMakers.remove',
      method: 'DELETE',
      endpoint: '/api/die-makers/${await engine.pathId(id)}',
      body: null,
      preview: (_) => inUse && stored != null
          ? OutboxPreview.upsert(
              table: _table,
              key: key,
              row: <String, dynamic>{
                ...stored,
                'isArchived': true,
                'updatedAt': stamp,
              },
              label: 'Archived $name',
              answerIsRecord: false,
            )
          : OutboxPreview.delete(
              table: _table,
              key: key,
              label: 'Removed $name',
            ),
    );
    return inUse;
  }

  Future<T> _wrote<T>(Future<T> write) => write.whenComplete(() {
    _reader.wrote(_table);
  });
}
