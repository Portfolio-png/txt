import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../../core/sync/generic_upload_step.dart';
import '../../../../core/sync/outbox.dart';
import '../../../../core/sync/outbox_session.dart';
import '../../../../core/sync/queued_save.dart';
import '../../../../core/sync/replica_reader.dart';
import '../../domain/sub_contractor_definition.dart';
import '../../domain/sub_contractor_inputs.dart';
import 'api_sub_contractor_repository.dart' show SubContractorApiException;
import 'sub_contractor_repository.dart';

/// Serves sub-contractor reads from the local replica and queues writes
/// through [OutboxSyncEngine] (Docs/architecture/18-local-first-writes.md,
/// Phase 2).
///
/// A sub-contractor created under a company that is itself queued in the
/// outbox resolves its parent with `{ref:}` at send time, and a photo picked
/// with it rides through [GenericUploadStep] (`paper-file:`).
class LocalFirstSubContractorRepository implements SubContractorRepository {
  LocalFirstSubContractorRepository({
    required SubContractorRepository remote,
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

  final SubContractorRepository _remote;
  final ReplicaReader _reader;
  final OutboxSyncEngine? Function() _outbox;
  final DateTime Function() _clock;

  static const String _table = 'local_sub_contractors';
  static const String _clientsTable = 'local_clients';

  @override
  Future<void> init() => _remote.init();

  @override
  Future<List<SubContractorDefinition>> getAllSubContractors() async {
    final local = await _reader.readAll<SubContractorDefinition>(
      _table,
      orderBy: 'LOWER(name) ASC, id ASC',
      fromJson: SubContractorDefinition.fromJson,
    );
    return local ?? _remote.getAllSubContractors();
  }

  @override
  Future<List<SubContractorDefinition>> getSubContractors(int clientId) async {
    final all = await _reader.readAll<SubContractorDefinition>(
      _table,
      orderBy: 'LOWER(name) ASC, id ASC',
      fromJson: SubContractorDefinition.fromJson,
    );
    if (all == null) return _remote.getSubContractors(clientId);
    final engine = _outbox();
    final key = engine == null
        ? clientId
        : (await QueuedSave(engine).keyOf(clientId) ?? clientId);
    return all
        .where((s) => s.clientId == clientId || s.clientId == key)
        .toList(growable: false);
  }

  Future<Map<String, dynamic>?> _stored(int id) => _reader.readOne(
    _table,
    keyColumn: 'id',
    key: id,
    fromJson: (json) => json,
    evenIfBehind: true,
  );

  @override
  Future<SubContractorDefinition> createSubContractor(
    int clientId,
    CreateSubContractorInput input,
  ) async {
    final engine = _outbox();
    if (engine == null) {
      GenericUploadStep.refuseWaitingFiles([input.photoUrl]);
      return _wrote(_remote.createSubContractor(clientId, input));
    }
    final name = input.name.trim();
    if (name.isEmpty) {
      throw const SubContractorApiException('Name is required');
    }
    final q = QueuedSave(engine);
    final clientKey = await q.keyOf(clientId) ?? clientId;
    final clientRow = await _reader.readOne<Map<String, dynamic>>(
      _clientsTable,
      keyColumn: 'id',
      key: clientId,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    final body = input.toJson();
    final stamp = _clock().toUtc().toIso8601String();
    final saved = await q.save(
      table: _table,
      operationType: 'clients.subContractors.create',
      method: 'POST',
      endpoint: '/api/clients/${await q.ref(clientId)}/sub-contractors',
      body: body,
      row: (_) => <String, dynamic>{
        ...body,
        'clientId': clientKey,
        'clientName': clientRow?['name'] as String?,
        'name': name,
        'address': input.addressParts?.oneLine ?? input.address,
        'createdAt': stamp,
        'updatedAt': stamp,
      },
      label: 'Sub-contractor $name',
    );
    return SubContractorDefinition.fromJson(saved.row);
  }

  @override
  Future<SubContractorDefinition> updateSubContractor(
    int id,
    UpdateSubContractorInput input,
  ) async {
    final engine = _outbox();
    final stored = engine == null ? null : await _stored(id);
    if (engine == null || stored == null) {
      GenericUploadStep.refuseWaitingFiles([input.photoUrl]);
      return _wrote(_remote.updateSubContractor(id, input));
    }
    final name = input.name?.trim();
    if (name != null && name.isEmpty) {
      throw const SubContractorApiException('Name is required');
    }
    final body = input.toJson();
    final q = QueuedSave(engine);
    final labelName = name ?? '${stored['name'] ?? 'sub-contractor'}'.trim();
    final saved = await q.save(
      table: _table,
      operationType: 'clients.subContractors.update',
      method: 'PUT',
      endpoint: '/api/sub-contractors/${await q.ref(id)}',
      body: body,
      id: id,
      row: (_) => <String, dynamic>{
        ...stored,
        ...body,
        'name': ?name,
        if (input.addressParts != null)
          'address': input.addressParts!.oneLine,
        'updatedAt': _clock().toUtc().toIso8601String(),
      },
      label: 'Sub-contractor $labelName',
    );
    return SubContractorDefinition.fromJson(saved.row);
  }

  @override
  Future<void> deleteSubContractor(int id) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.deleteSubContractor(id));
    final stored = await _stored(id);
    final key = await QueuedSave(engine).keyOf(id) ?? id;
    await engine.record(
      operationType: 'clients.subContractors.delete',
      method: 'DELETE',
      endpoint: '/api/sub-contractors/${await engine.pathId(id)}',
      body: null,
      preview: (_) => OutboxPreview.delete(
        table: _table,
        key: key,
        label: 'Removed ${stored?['name'] ?? 'sub-contractor'}',
      ),
    );
  }

  Future<T> _wrote<T>(Future<T> write) => write.whenComplete(() {
    for (final table in const <String>[_table]) {
      _reader.wrote(table);
    }
  });
}
