import 'package:core_erp/core/sync/generic_upload_step.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/outbox_session.dart';
import 'package:core_erp/core/sync/queued_save.dart';
import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../domain/die.dart';
import 'die_repository.dart';

/// Serves the dies list from the local replica, everything else from the
/// network — the pattern of LocalFirstItemRepository.
///
/// The row is the server's own list payload, parsed by the same `fromJson` the
/// network path uses. The replica answers only once hydrated, only when it has
/// rows, and only when it is not known to be behind on this table (a live change
/// it has not applied, or a write this client just made) — see
/// ReplicaFreshness. Otherwise the network answers, as it always did.
class LocalFirstDieRepository implements DieRepository {
  LocalFirstDieRepository({
    required DieRepository remote,
    required Future<Database?> Function() replica,
    required bool Function() isHydrated,
    required Die Function(Map<String, dynamic>) fromJson,
    Map<String, dynamic> Function(Die)? toJson,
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

  final DieRepository _remote;
  final ReplicaReader _reader;
  final Die Function(Map<String, dynamic>) _fromJson;

  /// What a save sends; without it saves go to the server and wait.
  final Map<String, dynamic> Function(Die)? _toJson;
  final OutboxSyncEngine? Function() _outbox;
  final DateTime Function() _clock;

  @override
  Future<void> init() => _remote.init();

  // The server's order: `created_at DESC`, read from the payload as for machines.
  @override
  Future<List<Die>> fetchDies() async {
    final local = await _reader.readAll<Die>(
      'local_dies',
      orderBy: "json_extract(raw_payload_json, '\$.createdAt') DESC",
      fromJson: _fromJson,
    );
    return local ?? _remote.fetchDies();
  }

  @override
  Future<Die> getDie(String id) async {
    final key = int.tryParse(id);
    final local = key == null
        ? null
        : await _reader.readOne<Die>('local_dies', keyColumn: 'id', key: key, fromJson: _fromJson);
    return local ?? _remote.getDie(id);
  }

  // A die's sheet is shown on every part it makes, so a part's row changes too.
  /// Saved on this computer, sent by the queue (Docs/architecture/18-local-
  /// first-writes.md): a die made beside its part on the item sheet is
  /// there at once and is linked to the part in the same Save, line up or
  /// down. A die code already used is refused here and now, from the copy;
  /// the server still checks everything when the save arrives.
  @override
  Future<Die> saveDie(Die die) async {
    final engine = _outbox();
    final toJson = _toJson;
    if (engine == null || toJson == null) {
      GenericUploadStep.refuseWaitingFiles(die.photoUrls);
      return _wrote(_remote.saveDie(die));
    }
    final q = QueuedSave(engine);
    final id = die.id.trim();
    final key = id.isEmpty ? null : int.tryParse(id);
    final selfKey = key == null ? id : '${(await q.keyOf(key)) ?? key}';
    final all = await _reader.readAll<Die>(
      'local_dies',
      orderBy: 'id',
      fromJson: _fromJson,
    );
    final wanted = die.toolCode.trim().toUpperCase();
    Die? clash;
    if (wanted.isNotEmpty && all != null) {
      for (final other in all) {
        final otherKey = '${(await q.keyOf(other.id)) ?? other.id}';
        if (other.id != id &&
            otherKey != selfKey &&
            other.toolCode.trim().toUpperCase() == wanted) {
          clash = other;
          break;
        }
      }
    }
    if (clash != null) {
      throw DieSaveException(
        'Die "${die.toolCode.trim()}" is already used by die #${clash.id}.',
        code: 'die_tool_code_duplicate',
      );
    }
    final stored = key == null
        ? null
        : await _reader.readOne<Map<String, dynamic>>(
            'local_dies',
            keyColumn: 'id',
            key: key,
            fromJson: (json) => json,
            evenIfBehind: true,
          );
    final body = toJson(die);
    body['id'] = await q.ref(key);
    body['clientId'] = await q.ref(body['clientId']);
    body['dieMakerId'] = await q.ref(body['dieMakerId']);
    // A machine group made here and not sent yet goes by its temp id; sent
    // as that, the server kept a die compatible with a group that is not
    // there (Q6).
    if (body['compatibleMachineGroupIds'] is List) {
      body['compatibleMachineGroupIds'] =
          await q.refs(body['compatibleMachineGroupIds'] as List);
    }
    final stamp = _clock().toUtc().toIso8601String();
    final saved = await q.save(
      table: 'local_dies',
      operationType: 'dies.save',
      method: 'POST',
      endpoint: '/api/dies',
      body: body,
      id: key,
      idAsText: true,
      row: (_) => <String, dynamic>{
        ...?stored,
        for (final e in toJson(die).entries)
          if (e.value != null || stored == null) e.key: e.value,
        'createdAt': stored?['createdAt'] ?? stamp,
        'updatedAt': stamp,
      },
      label: die.toolCode.trim().isEmpty
          ? 'New die'
          : 'Die ${die.toolCode.trim()}',
    );
    return _fromJson(saved.row);
  }

  @override
  Future<void> deleteDie(String id) async {
    final engine = _outbox();
    final parsed = int.tryParse(id.trim());
    if (engine == null || parsed == null) {
      return _wrote(_remote.deleteDie(id));
    }
    final stored = await _reader.readOne<Map<String, dynamic>>(
      'local_dies',
      keyColumn: 'id',
      key: parsed,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    final key = await QueuedSave(engine).keyOf(parsed) ?? parsed;
    await engine.record(
      operationType: 'dies.delete',
      method: 'DELETE',
      endpoint: '/api/dies/${await engine.pathId(parsed)}',
      body: null,
      preview: (_) => OutboxPreview.delete(
        table: 'local_dies',
        key: key,
        label: 'Removed ${stored?['toolCode'] ?? 'die'}',
      ),
    );
  }

  @override
  Future<DieAssetUploadIntent?> createAssetUploadIntent(DieAssetUploadIntentInput input) =>
      _remote.createAssetUploadIntent(input);

  @override
  Future<String?> completeAssetUpload(CompleteDieAssetUploadInput input) =>
      _wrote(_remote.completeAssetUpload(input));

  /// A write just went to the server: until the replica has applied it, reads
  /// of what it touched go to the network.
  Future<T> _wrote<T>(Future<T> write) =>
      write.whenComplete(() {
        for (final table in const <String>['local_dies', 'local_items']) {
          _reader.wrote(table);
        }
      });
}
