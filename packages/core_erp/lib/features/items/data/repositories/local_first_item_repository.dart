import '../../domain/part_code.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../../core/sync/generic_upload_step.dart';
import '../../../../core/sync/outbox.dart';
import '../../../../core/sync/outbox_session.dart';
import '../../../../core/sync/pending_overlay.dart';
import '../../../../core/sync/queued_save.dart';
import '../../../../core/sync/replica_reader.dart';

import '../../../production_pipelines/domain/pen_paper_baseline.dart';
import '../../../production_pipelines/domain/pipeline_stage_node.dart';
import '../../domain/item_asset.dart';
import '../../domain/item_definition.dart';
import '../../domain/item_inputs.dart';
import '../../domain/item_master_data.dart';
import '../../domain/item_usage_record.dart';
import '../models/item_api_models.dart';
import '../models/item_record_preview.dart';
import 'item_repository.dart';

/// Serves item reads from the local replica, everything else from the network.
///
/// A decorator rather than a replacement, deliberately. Of the twenty-three
/// methods on [ItemRepository], three can be answered from a mirror of the list
/// endpoint; the rest are writes, signed-URL mints, asset uploads and usage
/// reports that only the server can do. Wrapping means those keep working
/// untouched, and the local path is a strict addition that can be removed by
/// deleting one line of wiring.
///
/// **The payload is returned verbatim.** `ItemDto` has `fromJson` and no
/// `toJson`, and `updateItem` sends the whole variation tree as a destructive
/// replace — so an item reconstructed from the replica's extracted columns and
/// then saved would delete every variation the reconstruction missed. What is
/// stored is exactly what the server sent, and what is returned is that map
/// parsed by the same `fromJson` the network path uses.
class LocalFirstItemRepository implements ItemRepository {
  LocalFirstItemRepository({
    required ItemRepository remote,
    required Future<Database?> Function() replica,
    required bool Function() isHydrated,
    OutboxSyncEngine? Function()? outbox,
    DateTime Function()? clock,
    ReplicaReader? reader,
  }) : _remote = remote,
       _reader =
           reader ?? ReplicaReader(replica: replica, isHydrated: isHydrated),
       _outbox = outbox ?? (() => OutboxSession.instance.engine),
       _clock = clock ?? DateTime.now;

  final ItemRepository _remote;
  final ReplicaReader _reader;

  /// The signed-in user's queue; null before sign-in, and then a save goes
  /// to the server and waits, as it always did.
  final OutboxSyncEngine? Function() _outbox;
  final DateTime Function() _clock;

  static const String _table = 'local_items';

  @override
  Future<void> init() => _remote.init();

  @override
  Future<List<ItemDefinition>> getItems() async {
    // The server's ordering exactly: `ORDER BY items.is_archived ASC,
    // LOWER(items.name) ASC`. Archived items are RETURNED, not filtered —
    // getItemsWithUsage has no WHERE clause — so a local `WHERE is_archived = 0`
    // would quietly drop rows the app expects to render.
    final local = await _reader.readAll<ItemDefinition>(
      'local_items',
      orderBy: 'is_archived ASC, LOWER(name) ASC',
      fromJson: (json) => ItemDto.fromJson(json).toDomain(),
    );
    return local ?? _remote.getItems();
  }

  @override
  Future<ItemDefinition?> getItem(int id) async {
    final local = await _reader.readOne<ItemDefinition>(
      'local_items',
      keyColumn: 'id',
      key: id,
      fromJson: (json) => ItemDto.fromJson(json).toDomain(),
    );
    // A miss is not proof of absence: the replica may not have caught up with a
    // just-created item. Asking is cheap and being wrong here is not.
    return local ?? _remote.getItem(id);
  }

  /// The part's whole record from the copy — the one a save starts from,
  /// with its raw plans and routes (Docs/architecture/18-local-first-writes.md)
  /// — or null when the copy does not hold it whole (a row stored by an older
  /// build, or a part not caught up yet).
  ///
  /// [evenIfBehind] for a save's starting row: the copy marks the part's
  /// table behind after every change to it (your own saves too) until its
  /// refetch lands; a save that skipped the queue then went straight with
  /// ids made here, which the server dropped (L26).
  Future<Map<String, dynamic>?> localFullRecord(int id, {bool evenIfBehind = false}) =>
      _reader.readOne<Map<String, dynamic>>(
        'local_items',
        keyColumn: 'id',
        key: id,
        evenIfBehind: evenIfBehind,
        fromJson: (json) => json.containsKey('dieRawPlans') ? json : null,
      );

  /// A save going straight to the server may not name what only this
  /// computer has numbered (negative): the server cannot know it, and drops
  /// or refuses it without saying which.
  static void _refuseMadeHere(Iterable<Object?> ids) {
    for (final id in ids) {
      final n = id is int ? id : int.tryParse('$id');
      if (n != null && n < 0) {
        throw StateError(
          'Something in this save is still waiting to reach the server. '
          'Save again once it has (the sync pill shows it).',
        );
      }
    }
  }

  /// The part to save from: this computer's copy, no server asked. The
  /// server only when the copy does not hold the part whole. A save is never
  /// refused because a read before it could not get through.
  @override
  Future<ItemDefinition?> getItemFresh(int id) async {
    final local = await localFullRecord(id);
    if (local != null) return ItemDto.fromJson(local).toDomain();
    return _remote.getItemFresh(id);
  }

  /// The part as the server has it now, for a change the server announced
  /// — unless a save of it is still in this computer's queue, which is newer
  /// than anything the server holds: then the copy.
  Future<ItemDefinition?> announcedItem(int id) async {
    final mine = await _reader.pending(_table, id);
    if (mine != null && mine.state != PendingState.saved) {
      return getItemFresh(id);
    }
    return _remote.getItemFresh(id);
  }

  /// The part's raw plan per die from the copy; null when the copy does not
  /// hold the part whole.
  Future<Map<int, PenPaperBaseline>?> localDieRawPlans(int itemId) async {
    final local = await localFullRecord(itemId);
    if (local == null) return null;
    return dieRawPlansOf(local['dieRawPlans']);
  }

  /// The part's routes from the copy, active first (the server's order);
  /// null when the copy does not hold the part whole.
  Future<List<Map<String, dynamic>>?> localRoutes(int itemId) async {
    final local = await localFullRecord(itemId);
    if (local == null) return null;
    return [
      for (final route in (local['routes'] as List<dynamic>? ?? const []))
        if (route is Map) route.cast<String, dynamic>(),
    ];
  }

  /// Die id → plan, from the `plans` / `dieRawPlans` rows the server sends.
  static Map<int, PenPaperBaseline> dieRawPlansOf(Object? rows) => {
    for (final row in (rows as List<dynamic>? ?? const []))
      if (row is Map && row['baseline'] is Map && row['dieId'] is num)
        (row['dieId'] as num).toInt(): PenPaperBaseline.fromJson(
          (row['baseline'] as Map).cast<String, dynamic>(),
        ),
  };

  // --- everything below only the server can do -------------------------------

  @override
  Future<void> archiveItem(int id) async {
    final engine = _outbox();
    if (engine == null) {
      _refuseMadeHere([id]);
      return _wrote(_remote.archiveItem(id));
    }
    final q = QueuedSave(engine);
    final key = await q.keyOf(id) ?? id;
    final stored = await _reader.readOne<Map<String, dynamic>>(
      _table,
      keyColumn: 'id',
      key: key,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    if (stored == null) {
      _refuseMadeHere([id]);
      return _wrote(_remote.archiveItem(id));
    }
    final row = <String, dynamic>{
      ...stored,
      'id': key,
      'isArchived': true,
      'updatedAt': _clock().toUtc().toIso8601String(),
    };
    await engine.record(
      operationType: 'items.archive',
      method: 'PATCH',
      endpoint: '/api/items/${await engine.pathId(id)}/archive',
      body: null,
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: key,
        row: row,
        label: 'Archive ${_label('${row['name'] ?? ''}', '${row['partCode'] ?? ''}')}',
        answerIsRecord: false,
      ),
    );
  }

  // --- saves: finished on this computer, sent by the queue -------------------
  //
  // Docs/architecture/18-local-first-writes.md. Each save is one outbox entry
  // and a preview — the part's full record with the save applied — that reads
  // show until the replica has the server's own. Nothing here waits for the
  // network: a save made with the line down is on screen at once, marked
  // waiting, and reaches the server when the line comes back. Without a
  // queue (before sign-in), or for a part this computer does not hold whole,
  // the save goes to the server as before.

  @override
  Future<ItemDefinition> createItem(CreateItemInput input) async {
    final engine = _outbox();
    if (engine == null) {
      GenericUploadStep.refuseWaitingFiles(
        _waitingFileFields(
          photoUrl: input.photoUrl,
          cadFileKey: input.cadFileKey,
          attachments: input.attachments,
          variationTree: input.variationTree,
        ),
      );
      return _wrote(_remote.createItem(input));
    }
    final dies = await _copies('local_dies', input.dieIds);
    final machines = await _copies('local_machines', input.machineIds);
    late Map<String, dynamic> row;
    await engine.record(
      operationType: 'items.create',
      method: 'POST',
      endpoint: '/api/items',
      body: await _withRefs(engine, CreateItemRequest.fromInput(input).toJson()),
      preview: (tempId) {
        row = ItemRecordPreview.created(
          tempId: tempId,
          input: input,
          now: _clock(),
          dies: dies,
          machines: machines,
        );
        return OutboxPreview.upsert(
          table: _table,
          key: tempId,
          row: row,
          label: _label(input.name, input.partCode),
        );
      },
    );
    return ItemDto.fromJson(row).toDomain();
  }

  @override
  Future<ItemDefinition> updateItem(UpdateItemInput input) async {
    final engine = _outbox();
    final base = engine == null ? null : await localFullRecord(input.id, evenIfBehind: true);
    if (engine == null || base == null) {
      GenericUploadStep.refuseWaitingFiles(
        _waitingFileFields(
          photoUrl: input.photoUrl,
          cadFileKey: input.cadFileKey,
          attachments: input.attachments,
          variationTree: input.variationTree,
        ),
      );
      _refuseMadeHere([input.id, ...input.dieIds, ...input.machineIds]);
      return _wrote(_remote.updateItem(input));
    }
    final target = await engine.bodyId(input.id);
    final key = target is int ? target : input.id;
    final row = ItemRecordPreview.updated(
      base: base,
      id: key,
      input: input,
      now: _clock(),
      dies: await _copies('local_dies', input.dieIds),
      machines: await _copies('local_machines', input.machineIds),
    );
    if (key < 0) {
      final createJson = Map<String, dynamic>.of(
        UpdateItemRequest.fromInput(input).toJson(),
      )..remove('partIdentitySpecified');
      if (!input.partIdentitySpecified) {
        if (input.partNo == null) createJson.remove('partNo');
        if (input.partCode == null) createJson.remove('partCode');
      }
      final amended = await engine.amendUnsentCreate(
        tempId: key,
        body: await _withRefs(engine, createJson),
        preview: (_) => OutboxPreview.upsert(
          table: _table,
          key: key,
          row: row,
          label: _label(input.name, '${row['partCode'] ?? ''}'),
        ),
        mergeExistingBody: false,
      );
      if (amended != null) {
        return ItemDto.fromJson(row).toDomain();
      }
    }
    await engine.record(
      operationType: 'items.update',
      method: 'PATCH',
      endpoint: '/api/items/$target',
      body: await _withRefs(engine, UpdateItemRequest.fromInput(input).toJson()),
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: key,
        row: row,
        label: _label(input.name, '${row['partCode'] ?? ''}'),
      ),
    );
    return ItemDto.fromJson(row).toDomain();
  }

  @override
  Future<ItemDefinition> saveSectionTree(
    int itemId,
    Map<String, String> tree,
  ) async {
    final engine = _outbox();
    final base = engine == null ? null : await localFullRecord(itemId, evenIfBehind: true);
    if (engine == null || base == null) {
      _refuseMadeHere([itemId]);
      return _wrote(_remote.saveSectionTree(itemId, tree));
    }
    final target = await engine.bodyId(itemId);
    final key = target is int ? target : itemId;
    final row = ItemRecordPreview.withSectionTree(
      {...base, 'id': key},
      tree,
      _clock(),
    );
    await engine.record(
      operationType: 'items.sectionTree',
      method: 'PUT',
      endpoint: '/api/items/$target/section-tree',
      body: <String, dynamic>{'tree': tree},
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: key,
        row: row,
        label: _label('${row['name'] ?? ''}', '${row['partCode'] ?? ''}'),
      ),
    );
    return ItemDto.fromJson(row).toDomain();
  }

  // From the part's full record in the copy; the server when the copy does
  // not hold it whole. Written to the server.
  @override
  Future<Map<int, PenPaperBaseline>> getDieRawPlans(int itemId) async =>
      await localDieRawPlans(itemId) ?? await _remote.getDieRawPlans(itemId);

  /// The server's answer alone, never the copy: a background check after the
  /// copy has been shown.
  Future<Map<int, PenPaperBaseline>> serverDieRawPlans(int itemId) =>
      _remote.getDieRawPlans(itemId);

  @override
  Future<PenPaperBaseline> saveDieRawPlan(
    int itemId,
    int dieId,
    PenPaperBaseline baseline,
  ) async {
    final engine = _outbox();
    final base = engine == null ? null : await localFullRecord(itemId, evenIfBehind: true);
    if (engine == null || base == null) {
      _refuseMadeHere([itemId, dieId]);
      return _remote.saveDieRawPlan(itemId, dieId, baseline);
    }
    final target = await engine.bodyId(itemId);
    final key = target is int ? target : itemId;
    final row = ItemRecordPreview.withDieRawPlan(
      {...base, 'id': key},
      key,
      dieId,
      baseline,
      _clock(),
    );
    await engine.record(
      operationType: 'items.dieRawPlan',
      method: 'PUT',
      // The die may be one made in this same Save, still waiting too.
      endpoint:
          '/api/items/$target/die-raw-plans/${await QueuedSave(engine).ref(dieId)}',
      body: <String, dynamic>{'baseline': baseline.toJson()},
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: key,
        row: row,
        label:
            '${_label('${row['name'] ?? ''}', '${row['partCode'] ?? ''}')}'
            ' — raw material',
        // The server answers with the plan / the routes, not the part.
        answerIsRecord: false,
      ),
    );
    return baseline;
  }

  @override
  Future<ItemDefinition> updateShortCode(int id, String shortCode) =>
      _wrote(_remote.updateShortCode(id, shortCode));

  // The replica holds no set tables at all, so this is remote like the sets
  // list itself.
  @override
  Future<List<ItemSetMembership>> itemSets(int itemId) =>
      _remote.itemSets(itemId);

  // Not answerable from the replica: the number counts across items, sets and
  // set membership, and a stale local copy would hand out a number already
  // spent.
  @override
  Future<PartIdentitySuggestion> nextPartIdentity({
    required int groupId,
    int? setId,
    bool setPending = false,
    String setName = '',
    String name = '',
  }) => _remote.nextPartIdentity(
    groupId: groupId,
    setId: setId,
    setPending: setPending,
    setName: setName,
    name: name,
  );

  @override
  Future<void> deleteItem(int id) async {
    final engine = _outbox();
    if (engine == null) {
      _refuseMadeHere([id]);
      return _wrote(_remote.deleteItem(id));
    }
    final q = QueuedSave(engine);
    final key = await q.keyOf(id) ?? id;
    if (key < 0) {
      final createEntry = await engine.store.byTempId(key);
      if (createEntry != null &&
          ((createEntry.status == OutboxStatus.pending &&
                  createEntry.retryCount == 0) ||
              createEntry.status == OutboxStatus.conflict) &&
          !await engine.store.isNamed(createEntry.id)) {
        await engine.discard(createEntry.id);
        return;
      }
    }
    final stored = await _reader.readOne<Map<String, dynamic>>(
      _table,
      keyColumn: 'id',
      key: key,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    final name = '${stored?['name'] ?? ''}';
    final code = '${stored?['partCode'] ?? ''}';
    await engine.record(
      operationType: 'items.delete',
      method: 'DELETE',
      endpoint: '/api/items/${await engine.pathId(id)}',
      body: null,
      preview: (_) => OutboxPreview.delete(
        table: _table,
        key: key,
        label: name.isEmpty ? 'Delete item' : 'Delete ${_label(name, code)}',
      ),
    );
  }

  @override
  Future<ItemDefinition> reassignItemGroup(int id, int groupId) async {
    final engine = _outbox();
    final q = engine == null ? null : QueuedSave(engine);
    final key = q == null ? id : (await q.keyOf(id) ?? id);
    final stored =
        engine == null
            ? null
            : await _reader.readOne<Map<String, dynamic>>(
                _table,
                keyColumn: 'id',
                key: key,
                fromJson: (json) => json,
                evenIfBehind: true,
              );
    if (engine == null || q == null || stored == null) {
      _refuseMadeHere([id, groupId]);
      return _wrote(_remote.reassignItemGroup(id, groupId));
    }
    final shownGroup = await q.keyOf(groupId) ?? groupId;
    final row = <String, dynamic>{
      ...stored,
      'id': key,
      'groupId': shownGroup,
      'updatedAt': _clock().toUtc().toIso8601String(),
    };
    await engine.record(
      operationType: 'items.reassignGroup',
      method: 'PATCH',
      endpoint: '/api/items/${await engine.pathId(id)}/group',
      body: <String, dynamic>{'groupId': await q.ref(groupId)},
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: key,
        row: row,
        label:
            'Move ${_label('${row['name'] ?? ''}', '${row['partCode'] ?? ''}')}',
      ),
    );
    return ItemDto.fromJson(row).toDomain();
  }

  @override
  Future<Uri> createCadFileReadUrl(int itemId) =>
      _remote.createCadFileReadUrl(itemId);

  @override
  Future<Uri> createAttachmentReadUrl(int itemId, int attachmentId) =>
      _remote.createAttachmentReadUrl(itemId, attachmentId);

  @override
  Future<List<ItemAsset>> getItemAssets(int itemId) =>
      _remote.getItemAssets(itemId);

  @override
  Future<ItemAssetUploadIntent> createAssetUploadIntent(
    ItemAssetUploadIntentInput input,
  ) => _remote.createAssetUploadIntent(input);

  @override
  Future<ItemAsset> completeAssetUpload(CompleteItemAssetUploadInput input) =>
      _wrote(_remote.completeAssetUpload(input));

  @override
  Future<ItemAsset> setPrimaryAsset(int assetId) =>
      _wrote(_remote.setPrimaryAsset(assetId));

  @override
  Future<void> deleteAsset(int assetId) => _wrote(_remote.deleteAsset(assetId));

  @override
  Future<List<ItemUsageRecord>> getItemUsage(int itemId) =>
      _remote.getItemUsage(itemId);

  @override
  Future<List<Map<String, String>>> getPipelineTemplates() =>
      _remote.getPipelineTemplates();

  @override
  Future<Map<String, List<PipelineStageNode>>> getPipelineStageNodes() =>
      _remote.getPipelineStageNodes();

  @override
  Future<MasterDataResolution> resolveMasterData({
    required int itemId,
    String? pipelineId,
    bool adopt = false,
  }) => _remote.resolveMasterData(
    itemId: itemId,
    pipelineId: pipelineId,
    adopt: adopt,
  );

  @override
  Future<List<ItemMasterDataRecord>> getItemMasterData(int itemId) =>
      _remote.getItemMasterData(itemId);

  @override
  Future<ItemMasterDataRecord> saveMasterData({
    required int itemId,
    required String pipelineId,
    required PenPaperBaseline baseline,
  }) => _remote.saveMasterData(
    itemId: itemId,
    pipelineId: pipelineId,
    baseline: baseline,
  );

  @override
  Future<void> deleteMasterData({
    required int itemId,
    required String pipelineId,
  }) => _remote.deleteMasterData(itemId: itemId, pipelineId: pipelineId);

  @override
  Future<PipelineMasterDataRoster> getPipelineMasterData(String pipelineId) =>
      _remote.getPipelineMasterData(pipelineId);

  /// Queues a route write for [partId] — `POST /api/items/:id/<path>` —
  /// with [routes] as the part's routes until the server has it
  /// (ProcessRouteService.recordRoutes). False when there is no queue or the
  /// copy does not hold the part whole.
  Future<bool> recordRoutes(
    int partId,
    String path,
    Map<String, dynamic> body,
    List<Map<String, dynamic>> routes,
  ) async {
    final engine = _outbox();
    final base = engine == null ? null : await localFullRecord(partId, evenIfBehind: true);
    if (engine == null || base == null) return false;
    final target = await engine.bodyId(partId);
    final key = target is int ? target : partId;
    final row = <String, dynamic>{...base, 'id': key, 'routes': routes};
    // A step's die or machine may be one made in this same Save.
    final q = QueuedSave(engine);
    final sent = Map<String, dynamic>.of(body);
    if (sent['steps'] is List) {
      sent['steps'] = [
        for (final step in sent['steps'] as List)
          if (step is Map)
            <String, dynamic>{
              ...step.cast<String, dynamic>(),
              if (step.containsKey('stageId'))
                'stageId': await q.ref(step['stageId']),
              if (step.containsKey('dieId')) 'dieId': await q.ref(step['dieId']),
              if (step.containsKey('machineId'))
                'machineId': await q.ref(step['machineId']),
            }
          else
            step,
      ];
    }
    await engine.record(
      operationType: 'items.routes',
      method: 'POST',
      endpoint: '/api/items/$target/$path',
      body: sent,
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: key,
        row: row,
        label:
            '${_label('${row['name'] ?? ''}', '${row['partCode'] ?? ''}')}'
            ' — route',
        // The server answers with the plan / the routes, not the part.
        answerIsRecord: false,
      ),
    );
    return true;
  }

  /// [body] with every record it names that is still waiting in the queue
  /// for its number — a group, company, person, die or machine made in the
  /// same Save — as `{ref:}`, filled in when sent.
  static Future<Map<String, dynamic>> _withRefs(
    OutboxSyncEngine engine,
    Map<String, dynamic> body,
  ) async {
    final q = QueuedSave(engine);
    Future<Map<String, dynamic>> deal(Object? raw) async {
      final d = Map<String, dynamic>.of((raw as Map).cast<String, dynamic>());
      d['clientId'] = await q.ref(d['clientId']);
      d['subContractorId'] = await q.ref(d['subContractorId']);
      if (d['contactIds'] is List) {
        d['contactIds'] = await q.refs(d['contactIds'] as List);
      }
      return d;
    }

    final out = Map<String, dynamic>.of(body);
    out['groupId'] = await q.ref(out['groupId']);
    if (out.containsKey('unitId')) {
      out['unitId'] = await q.ref(out['unitId']);
    }
    if (out['unitConversions'] is List) {
      out['unitConversions'] = [
        for (final raw in out['unitConversions'] as List)
          if (raw is Map)
            <String, dynamic>{
              ...raw.cast<String, dynamic>(),
              if (raw.containsKey('unitId')) 'unitId': await q.ref(raw['unitId']),
            }
          else
            raw,
      ];
    }
    if (out.containsKey('baseItemId')) {
      out['baseItemId'] = await q.ref(out['baseItemId']);
    }
    if (out.containsKey('developedForClientId')) {
      out['developedForClientId'] = await q.ref(out['developedForClientId']);
    }
    for (final key in const ['dieIds', 'machineIds']) {
      if (out[key] is! List) continue;
      // Sent as text, as the sheet sends them; a reference becomes the number.
      out[key] = [
        for (final id in out[key] as List)
          switch (await q.ref(id)) {
            final int n => '$n',
            final other => other,
          },
      ];
    }
    if (out['developedFor'] is Map) {
      out['developedFor'] = await deal(out['developedFor']);
    }
    if (out['deals'] is List) {
      out['deals'] = [for (final d in out['deals'] as List) await deal(d)];
    }
    return out;
  }

  /// The copies of the [ids] records of [table] this computer holds, by id —
  /// how a die or machine linked for the first time shows its name before
  /// the server answers.
  Future<Map<String, Map<String, dynamic>>> _copies(
    String table,
    List<String> ids,
  ) async {
    final out = <String, Map<String, dynamic>>{};
    for (final id in ids) {
      final key = int.tryParse(id);
      if (key == null) continue;
      try {
        final row = await _reader.readOne<Map<String, dynamic>>(
          table,
          keyColumn: 'id',
          key: key,
          fromJson: (json) => json,
        );
        if (row != null) out[id] = {...row, 'id': id};
      } catch (_) {
        // No copy: the link shows its id until the server answers.
      }
    }
    return out;
  }

  static Iterable<String?> _waitingFileFields({
    required String photoUrl,
    required String cadFileKey,
    required List<ItemAttachmentInput> attachments,
    required List<ItemVariationNodeInput> variationTree,
  }) sync* {
    yield photoUrl;
    yield cadFileKey;
    for (final attachment in attachments) {
      yield attachment.objectKey;
    }
    Iterable<String> walk(List<ItemVariationNodeInput> nodes) sync* {
      for (final node in nodes) {
        yield node.name;
        yield* walk(node.children);
      }
    }
    yield* walk(variationTree);
  }

  /// How the Action Center names a part's save.
  static String _label(String name, String? code) {
    final c = (code ?? '').trim();
    return c.isEmpty ? 'Part $name' : 'Part $name ($c)';
  }

  /// A write just went to the server: until the replica has applied it, reads
  /// of what it touched go to the network, or the refresh that follows a save
  /// shows the row as it was before.
  Future<T> _wrote<T>(Future<T> write) => write.whenComplete(() {
    for (final table in const <String>['local_items']) {
      _reader.wrote(table);
    }
  });
}
