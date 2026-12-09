import 'package:core_erp/core/sync/generic_upload_step.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/outbox_session.dart';
import 'package:core_erp/core/sync/queued_save.dart';
import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../domain/machine.dart';
import 'machine_repository.dart';

/// Serves the machines list from the local replica, everything else from the
/// network — the pattern of LocalFirstItemRepository.
///
/// The row is the server's own list payload, parsed by the same `fromJson` the
/// network path uses. The replica answers only once hydrated, only when it has
/// rows, and only when it is not known to be behind on this table (a live change
/// it has not applied, or a write this client just made) — see
/// ReplicaFreshness. Otherwise the network answers, as it always did.
class LocalFirstMachineRepository implements MachineRepository {
  LocalFirstMachineRepository({
    required MachineRepository remote,
    required Future<Database?> Function() replica,
    required bool Function() isHydrated,
    required Machine Function(Map<String, dynamic>) fromJson,
    Map<String, dynamic> Function(Machine)? toJson,
    OutboxSyncEngine? Function()? outbox,
    ReplicaReader? reader,
    DateTime Function()? clock,
  }) : _remote = remote,
       _reader =
           reader ?? ReplicaReader(replica: replica, isHydrated: isHydrated),
       _fromJson = fromJson,
       _toJson = toJson,
       _outbox = outbox ?? (() => OutboxSession.instance.engine),
       _clock = clock ?? DateTime.now;

  final MachineRepository _remote;
  final ReplicaReader _reader;
  final Machine Function(Map<String, dynamic>) _fromJson;

  /// What a save sends; without it saves go to the server and wait.
  final Map<String, dynamic> Function(Machine)? _toJson;
  final OutboxSyncEngine? Function() _outbox;
  final DateTime Function() _clock;

  @override
  Future<void> init() => _remote.init();

  // The server's order: `created_at DESC`. The provider does not re-sort, and
  // the local table has no created_at column, so it is read from the payload
  // (ISO strings sort as text).
  @override
  Future<List<Machine>> fetchMachines() async {
    final local = await _reader.readAll<Machine>(
      'local_machines',
      orderBy: "json_extract(raw_payload_json, '\$.createdAt') DESC",
      fromJson: _fromJson,
    );
    return local ?? _remote.fetchMachines();
  }

  @override
  Future<Machine> getMachine(String id) async {
    final key = int.tryParse(id);
    final local = key == null
        ? null
        : await _reader.readOne<Machine>('local_machines', keyColumn: 'id', key: key, fromJson: _fromJson);
    return local ?? _remote.getMachine(id);
  }

  // A machine's sheet is shown on every part it runs, so a part's row changes too.
  /// Saved on this computer, sent by the queue (Docs/architecture/18-local-
  /// first-writes.md): a machine made beside its part on the item sheet is
  /// there at once and is linked to the part in the same Save, line up or
  /// down. A machine number already used is refused here and now, from the copy;
  /// the server still checks everything when the save arrives.
  @override
  Future<Machine> saveMachine(Machine machine) async {
    final engine = _outbox();
    final toJson = _toJson;
    if (engine == null || toJson == null) {
      GenericUploadStep.refuseWaitingFiles([machine.primaryPhotoUrl]);
      return _wrote(_remote.saveMachine(machine));
    }
    final q = QueuedSave(engine);
    final id = machine.id.trim();
    final key = id.isEmpty ? null : int.tryParse(id);
    final selfKey = key == null ? id : '${(await q.keyOf(key)) ?? key}';
    final all = await _reader.readAll<Machine>(
      'local_machines',
      orderBy: 'id',
      fromJson: _fromJson,
    );
    final wanted = machine.assetId.trim().toUpperCase();
    Machine? clash;
    if (wanted.isNotEmpty && all != null) {
      for (final other in all) {
        final otherKey = '${(await q.keyOf(other.id)) ?? other.id}';
        if (other.id != id &&
            otherKey != selfKey &&
            other.assetId.trim().toUpperCase() == wanted) {
          clash = other;
          break;
        }
      }
    }
    if (clash != null) {
      throw MachineSaveException(
        'Machine "${machine.assetId.trim()}" is already used by machine #${clash.id}.',
        code: 'machine_asset_id_duplicate',
      );
    }
    final stored = key == null
        ? null
        : await _reader.readOne<Map<String, dynamic>>(
            'local_machines',
            keyColumn: 'id',
            key: key,
            fromJson: (json) => json,
            evenIfBehind: true,
          );
    final body = toJson(machine);
    body['id'] = await q.ref(key);
    body['groupId'] = await q.ref(body['groupId']);
    final stamp = _clock().toUtc().toIso8601String();
    final saved = await q.save(
      table: 'local_machines',
      operationType: 'machines.save',
      method: 'POST',
      endpoint: '/api/machines',
      body: body,
      id: key,
      idAsText: true,
      row: (_) => <String, dynamic>{
        ...?stored,
        for (final e in toJson(machine).entries)
          if (e.value != null || stored == null) e.key: e.value,
        'createdAt': stored?['createdAt'] ?? stamp,
        'updatedAt': stamp,
      },
      label: 'Machine ${machine.assetId.trim()}',
    );
    return _fromJson(saved.row);
  }

  @override
  Future<void> deleteMachine(String id) async {
    final engine = _outbox();
    final parsed = int.tryParse(id.trim());
    if (engine == null || parsed == null) {
      return _wrote(_remote.deleteMachine(id));
    }
    final stored = await _reader.readOne<Map<String, dynamic>>(
      'local_machines',
      keyColumn: 'id',
      key: parsed,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    final key = await QueuedSave(engine).keyOf(parsed) ?? parsed;
    await engine.record(
      operationType: 'machines.delete',
      method: 'DELETE',
      endpoint: '/api/machines/${await engine.pathId(parsed)}',
      body: null,
      preview: (_) => OutboxPreview.delete(
        table: 'local_machines',
        key: key,
        label: 'Removed ${stored?['assetId'] ?? stored?['name'] ?? 'machine'}',
      ),
    );
  }

  @override
  Future<MachineAssetUploadIntent?> createAssetUploadIntent(MachineAssetUploadIntentInput input) =>
      _remote.createAssetUploadIntent(input);

  @override
  Future<String?> completeAssetUpload(CompleteMachineAssetUploadInput input) =>
      _wrote(_remote.completeAssetUpload(input));

  @override
  Future<List<MachineQueueItem>> fetchMachineQueue(String machineId) => _remote.fetchMachineQueue(machineId);

  /// A write just went to the server: until the replica has applied it, reads
  /// of what it touched go to the network.
  Future<T> _wrote<T>(Future<T> write) =>
      write.whenComplete(() {
        for (final table in const <String>['local_machines', 'local_items']) {
          _reader.wrote(table);
        }
      });
}
