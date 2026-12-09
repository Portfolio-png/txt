import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../../core/sync/generic_upload_step.dart';
import '../../../../core/sync/outbox.dart';
import '../../../../core/sync/pending_overlay.dart';
import '../../../../core/sync/queued_save.dart';
import '../../../../core/sync/replica_reader.dart';
import '../../domain/create_parent_material_input.dart';
import '../../domain/effective_group_schema.dart';
import '../../domain/group_property_draft.dart';
import '../../domain/inventory_control_tower.dart';
import '../../domain/inventory_set_definition.dart';
import '../../domain/material_activity_event.dart';
import '../../domain/material_control_tower_detail.dart';
import '../../domain/material_group_configuration.dart';
import '../../domain/material_inputs.dart';
import '../../domain/material_record.dart';
import '../../domain/variation_stock_record.dart';
import '../models/api_models.dart';
import 'api_inventory_repository.dart';
import 'inventory_repository.dart';

/// Serves materials and inventory sets from the local replica and queues
/// stock, material, and set mutations via [OutboxSyncEngine.record]
/// (Docs/architecture/18-local-first-writes.md, Phase 4).
class LocalFirstInventoryRepository
    implements InventoryRepository, InventoryOverviewReader {
  LocalFirstInventoryRepository({
    required InventoryRepository remote,
    required Future<Database?> Function() replica,
    required bool Function() isHydrated,
    OutboxSyncEngine? Function()? outbox,
    PendingOverlay? overlay,
    DateTime Function()? clock,
  }) : _remote = remote,
       _reader = ReplicaReader(
         replica: replica,
         isHydrated: isHydrated,
         overlay: overlay ?? PendingOverlay.instance,
       ),
       _outbox = outbox ?? (() => null),
       _clock = clock ?? DateTime.now;

  final InventoryRepository _remote;
  final ReplicaReader _reader;
  final OutboxSyncEngine? Function() _outbox;
  final DateTime Function() _clock;
  static const String _materialsTable = 'local_materials';
  static const String _setsTable = 'local_inventory_sets';

  @override
  Future<List<MaterialRecord>> getAllMaterials() async {
    // `ORDER BY kind ASC, created_at DESC, barcode ASC`, which is why the
    // replica stores `kind` at all — the endpoint sorted by a column it did not
    // expose until this needed it. Keyed by barcode so queued mutations map to
    // the same key across replica and outbox.
    final local = await _reader.readAll<MaterialRecord>(
      _materialsTable,
      keyColumn: 'barcode',
      orderBy: 'kind ASC, created_at DESC, barcode ASC',
      fromJson: (json) => MaterialDto.fromJson(json).toRecord(),
    );
    return local ?? _remote.getAllMaterials();
  }

  /// The screen in one request. With a hydrated replica the materials and sets
  /// come off disk and the server is asked for variation stock and health; if
  /// offline while hydrated, falls back to local materials and sets.
  @override
  Future<InventoryOverview> getOverview({bool includeMaterials = true}) async {
    final localMaterials = includeMaterials
        ? await _reader.readAll<MaterialRecord>(
            _materialsTable,
            keyColumn: 'barcode',
            orderBy: 'kind ASC, created_at DESC, barcode ASC',
            fromJson: (json) => MaterialDto.fromJson(json).toRecord(),
          )
        : null;
    final localSets = await _readLocalSets();
    final remote = _remote;
    try {
      if (remote case final InventoryOverviewReader reader) {
        final overview = await reader.getOverview(
          includeMaterials: includeMaterials && localMaterials == null,
        );
        return InventoryOverview(
          materials: localMaterials ?? overview.materials,
          variationStock: overview.variationStock,
          sets: localSets ?? overview.sets,
          health: overview.health,
        );
      }
      return InventoryOverview(
        materials: includeMaterials
            ? (localMaterials ?? await remote.getAllMaterials())
            : null,
        variationStock: await remote.getVariationStock(),
        sets: localSets ?? await remote.getSets(),
        health: await remote.getInventoryHealth(),
      );
    } catch (error) {
      if (_isUnreachable(error) && (localMaterials != null || localSets != null)) {
        return InventoryOverview(
          materials: localMaterials,
          variationStock: const <VariationStockRecord>[],
          sets: localSets ?? const <InventorySetDefinition>[],
          health: null,
        );
      }
      rethrow;
    }
  }

  static bool _isUnreachable(Object error) =>
      error is SocketException ||
      error is http.ClientException ||
      error is TimeoutException ||
      error is HandshakeException;

  Future<List<InventorySetDefinition>?> _readLocalSets() =>
      _reader.readAll<InventorySetDefinition>(
        _setsTable,
        orderBy: 'LOWER(name) ASC, id ASC',
        fromJson: (json) => InventorySetDto.fromJson(json).toDomain(),
      );

  @override
  Future<MaterialRecord?> getMaterialByBarcode(String barcode) async {
    final local = await _reader.readOne<MaterialRecord>(
      _materialsTable,
      keyColumn: 'barcode',
      key: barcode,
      fromJson: (json) => MaterialDto.fromJson(json).toRecord(),
    );
    // A miss means "not replicated yet", not "does not exist" — and a scanned
    // barcode that the app says is unknown is the worst answer it could give.
    return local ?? _remote.getMaterialByBarcode(barcode);
  }

  Future<Map<String, dynamic>?> _storedMaterial(String barcode) =>
      _reader.readOne<Map<String, dynamic>>(
        _materialsTable,
        keyColumn: 'barcode',
        key: barcode,
        fromJson: (json) => json,
        evenIfBehind: true,
      );

  @override
  Future<List<InventorySetDefinition>> getSets() async {
    final local = await _readLocalSets();
    return local ?? _remote.getSets();
  }

  @override
  Future<InventorySetDefinition> saveSet(SaveInventorySetInput input) async {
    final engine = _outbox();
    if (engine == null) {
      GenericUploadStep.refuseWaitingFiles([input.photoUrl]);
      return _remote.saveSet(input);
    }
    final q = QueuedSave(engine);
    final key = await q.keyOf(input.id);
    final stored = key == null
        ? null
        : await _reader.readOne<Map<String, dynamic>>(
            _setsTable,
            keyColumn: 'id',
            key: key,
            fromJson: (json) => json,
            evenIfBehind: true,
          );
    if (input.id != null &&
        input.expectedVersion != null &&
        stored != null) {
      final storedVersion = (stored['version'] as num?)?.toInt() ?? 0;
      if (storedVersion != input.expectedVersion) {
        final name = '${stored['name'] ?? input.name}';
        throw InventoryApiException(
          '"$name" changed since you opened it. '
          'Reload it and make your change again — saving now would replace '
          "someone else's edit.",
          code: 'set_changed',
          statusCode: 409,
        );
      }
    }

    final mergedLines = <String, SaveInventorySetLineInput>{};
    for (final line in input.lines) {
      final k = '${line.itemId}:${line.variationLeafNodeId}';
      final prev = mergedLines[k];
      mergedLines[k] = SaveInventorySetLineInput(
        itemId: line.itemId,
        variationLeafNodeId: line.variationLeafNodeId,
        quantity: (prev?.quantity ?? 0) + line.quantity,
        position: prev?.position ?? line.position,
        itemName: prev != null && prev.itemName.isNotEmpty
            ? prev.itemName
            : line.itemName,
        itemDisplayName: prev != null && prev.itemDisplayName.isNotEmpty
            ? prev.itemDisplayName
            : line.itemDisplayName,
        variationPathLabel: prev != null && prev.variationPathLabel.isNotEmpty
            ? prev.variationPathLabel
            : line.variationPathLabel,
        variationPathNodeIds: prev != null && prev.variationPathNodeIds.isNotEmpty
            ? prev.variationPathNodeIds
            : line.variationPathNodeIds,
      );
    }
    final cleanLines = mergedLines.values.toList(growable: false)
      ..sort((a, b) => a.position.compareTo(b.position));

    final wireLines = <Map<String, dynamic>>[
      for (final line in cleanLines)
        <String, dynamic>{
          'itemId': await q.ref(line.itemId),
          'variationLeafNodeId': line.variationLeafNodeId,
          'quantity': line.quantity,
          'position': line.position,
        },
    ];
    final body = <String, dynamic>{
      'name': input.name.trim(),
      'photoUrl': input.photoUrl.trim(),
      if (input.expectedVersion != null)
        'expectedVersion': input.expectedVersion,
      if (input.groupIdSpecified) 'groupId': await q.ref(input.groupId),
      'lines': wireLines,
    };

    final stamp = _clock().toUtc().toIso8601String();
    final nextVersion = stored == null
        ? 0
        : ((stored['version'] as num?)?.toInt() ?? 0) + 1;
    final totalItemCount = cleanLines.fold<int>(
      0,
      (sum, line) => sum + line.quantity,
    );
    final previewLines = <Map<String, dynamic>>[
      for (final line in cleanLines)
        <String, dynamic>{
          'id': line.position + 1,
          'itemId': line.itemId,
          'variationLeafNodeId': line.variationLeafNodeId,
          'quantity': line.quantity,
          'position': line.position,
          'itemName': line.itemName,
          'itemDisplayName': line.itemDisplayName,
          'variationPathLabel': line.variationPathLabel,
          'variationPathNodeIds': line.variationPathNodeIds,
        },
    ];

    final saved = await q.save(
      table: _setsTable,
      operationType: 'inventory.sets.save',
      method: key == null ? 'POST' : 'PATCH',
      endpoint: key == null
          ? '/api/inventory/sets'
          : '/api/inventory/sets/${await engine.pathId(input.id!)}',
      body: body,
      id: key,
      row: (tempId) => <String, dynamic>{
        ...?stored,
        'id': key ?? tempId,
        'name': input.name.trim(),
        'photoUrl': input.photoUrl.trim(),
        'totalItemCount': totalItemCount,
        'lines': previewLines,
        if (input.groupIdSpecified) 'groupId': input.groupId,
        'version': nextVersion,
        'createdAt': stored?['createdAt'] ?? stamp,
        'updatedAt': stamp,
      },
      label: '${key == null ? 'Create' : 'Save'} set ${input.name.trim()}',
    );
    return InventorySetDto.fromJson(saved.row).toDomain();
  }

  @override
  Future<void> deleteSet(int setId) async {
    final engine = _outbox();
    if (engine == null) return _remote.deleteSet(setId);
    final q = QueuedSave(engine);
    final key = await q.keyOf(setId) ?? setId;
    final stored = await _reader.readOne<Map<String, dynamic>>(
      _setsTable,
      keyColumn: 'id',
      key: key,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    final name = '${stored?['name'] ?? 'set'}';
    await engine.record(
      operationType: 'inventory.sets.delete',
      method: 'DELETE',
      endpoint: '/api/inventory/sets/${await engine.pathId(setId)}',
      body: null,
      preview: (_) => OutboxPreview.delete(
        table: _setsTable,
        key: key,
        label: 'Delete set $name',
      ),
    );
  }

  @override
  Future<MaterialRecord> updateMaterial(UpdateMaterialInput input) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.updateMaterial(input));
    final stored = await _storedMaterial(input.barcode);
    if (stored == null) return _wrote(_remote.updateMaterial(input));
    final q = QueuedSave(engine);
    final stamp = _clock().toUtc().toIso8601String();
    final nextRow = <String, dynamic>{
      ...stored,
      'name': input.name.trim(),
      'type': input.type.trim(),
      'grade': input.grade.trim(),
      'thickness': input.thickness.trim(),
      'supplier': input.supplier.trim(),
      'location': input.location.trim(),
      'unitId': input.unitId,
      'unit': input.unit.trim(),
      'notes': input.notes.trim(),
      'updatedAt': stamp,
    };
    await engine.record(
      operationType: 'materials.update',
      method: 'PATCH',
      endpoint: '/api/materials/${Uri.encodeComponent(input.barcode)}',
      body: <String, dynamic>{
        'name': input.name,
        'type': input.type,
        'grade': input.grade,
        'thickness': input.thickness,
        'supplier': input.supplier,
        'location': input.location,
        'unitId': await q.ref(input.unitId),
        'unit': input.unit,
        'notes': input.notes,
      },
      preview: (_) => OutboxPreview.upsert(
        table: _materialsTable,
        key: input.barcode,
        row: nextRow,
        label: 'Save ${input.name.trim()}',
      ),
    );
    return MaterialDto.fromJson(nextRow).toRecord();
  }

  @override
  Future<void> deleteMaterial(String barcode) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.deleteMaterial(barcode));
    final stored = await _storedMaterial(barcode);
    final name = '${stored?['name'] ?? barcode}';
    await engine.record(
      operationType: 'materials.delete',
      method: 'DELETE',
      endpoint: '/api/materials/${Uri.encodeComponent(barcode)}',
      body: null,
      preview: (_) => OutboxPreview.delete(
        table: _materialsTable,
        key: barcode,
        label: 'Delete $name',
      ),
    );
  }

  @override
  Future<MaterialRecord> linkMaterialToGroup(String barcode, int groupId) async {
    final engine = _outbox();
    if (engine == null) {
      return _wrote(_remote.linkMaterialToGroup(barcode, groupId));
    }
    final stored = await _storedMaterial(barcode);
    if (stored == null) {
      return _wrote(_remote.linkMaterialToGroup(barcode, groupId));
    }
    final q = QueuedSave(engine);
    final stamp = _clock().toUtc().toIso8601String();
    final nextRow = <String, dynamic>{
      ...stored,
      'linkedGroupId': groupId,
      'linkedItemId': null,
      'linkedVariationLeafNodeId': null,
      'updatedAt': stamp,
    };
    await engine.record(
      operationType: 'materials.linkGroup',
      method: 'PATCH',
      endpoint: '/api/materials/${Uri.encodeComponent(barcode)}/link-group',
      body: <String, dynamic>{'groupId': await q.ref(groupId)},
      preview: (_) => OutboxPreview.upsert(
        table: _materialsTable,
        key: barcode,
        row: nextRow,
        label: 'Link ${stored['name'] ?? barcode} to group',
      ),
    );
    return MaterialDto.fromJson(nextRow).toRecord();
  }

  @override
  Future<MaterialRecord> linkMaterialToItem(
    String barcode,
    int itemId, {
    int? variationLeafNodeId,
  }) async {
    final engine = _outbox();
    if (engine == null) {
      return _wrote(
        _remote.linkMaterialToItem(
          barcode,
          itemId,
          variationLeafNodeId: variationLeafNodeId,
        ),
      );
    }
    final stored = await _storedMaterial(barcode);
    if (stored == null) {
      return _wrote(
        _remote.linkMaterialToItem(
          barcode,
          itemId,
          variationLeafNodeId: variationLeafNodeId,
        ),
      );
    }
    final q = QueuedSave(engine);
    final stamp = _clock().toUtc().toIso8601String();
    final nextRow = <String, dynamic>{
      ...stored,
      'linkedGroupId': null,
      'linkedItemId': itemId,
      'linkedVariationLeafNodeId': variationLeafNodeId,
      'updatedAt': stamp,
    };
    await engine.record(
      operationType: 'materials.linkItem',
      method: 'PATCH',
      endpoint: '/api/materials/${Uri.encodeComponent(barcode)}/link-item',
      body: <String, dynamic>{
        'itemId': await q.ref(itemId),
        'variationLeafNodeId': ?variationLeafNodeId,
      },
      preview: (_) => OutboxPreview.upsert(
        table: _materialsTable,
        key: barcode,
        row: nextRow,
        label: 'Link ${stored['name'] ?? barcode} to item',
      ),
    );
    return MaterialDto.fromJson(nextRow).toRecord();
  }

  @override
  Future<MaterialRecord> unlinkMaterial(String barcode) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.unlinkMaterial(barcode));
    final stored = await _storedMaterial(barcode);
    if (stored == null) return _wrote(_remote.unlinkMaterial(barcode));
    final stamp = _clock().toUtc().toIso8601String();
    final nextRow = <String, dynamic>{
      ...stored,
      'linkedGroupId': null,
      'linkedItemId': null,
      'linkedVariationLeafNodeId': null,
      'updatedAt': stamp,
    };
    await engine.record(
      operationType: 'materials.unlink',
      method: 'PATCH',
      endpoint: '/api/materials/${Uri.encodeComponent(barcode)}/unlink',
      body: const <String, dynamic>{},
      preview: (_) => OutboxPreview.upsert(
        table: _materialsTable,
        key: barcode,
        row: nextRow,
        label: 'Unlink ${stored['name'] ?? barcode}',
      ),
    );
    return MaterialDto.fromJson(nextRow).toRecord();
  }

  @override
  Future<MaterialRecord?> resetScanTrace(String barcode) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.resetScanTrace(barcode));
    final stored = await _storedMaterial(barcode);
    if (stored == null) return _wrote(_remote.resetScanTrace(barcode));
    final stamp = _clock().toUtc().toIso8601String();
    final nextRow = <String, dynamic>{
      ...stored,
      'scanCount': 0,
      'lastScannedAt': null,
      'updatedAt': stamp,
    };
    await engine.record(
      operationType: 'materials.resetScan',
      method: 'PATCH',
      endpoint: '/api/materials/${Uri.encodeComponent(barcode)}/scan/reset',
      body: const <String, dynamic>{},
      preview: (_) => OutboxPreview.upsert(
        table: _materialsTable,
        key: barcode,
        row: nextRow,
        label: 'Reset scan trace for ${stored['name'] ?? barcode}',
      ),
    );
    return MaterialDto.fromJson(nextRow).toRecord();
  }

  @override
  Future<MaterialControlTowerDetail> createInventoryMovement(
    CreateInventoryMovementInput input,
  ) async {
    final engine = _outbox();
    if (engine == null) {
      return _wrote(_remote.createInventoryMovement(input));
    }
    final stored = await _storedMaterial(input.materialBarcode);
    if (stored == null) {
      return _wrote(_remote.createInventoryMovement(input));
    }
    final now = _clock();
    final stamp = now.toUtc().toIso8601String();
    var onHand = (stored['onHand'] as num?)?.toDouble() ?? 0;
    var reserved = (stored['reserved'] as num?)?.toDouble() ?? 0;
    // As the server moves it (backend/modules/inventory/service.js
    // applyInventoryMovementCore): adjust, split and merge ADD the quantity
    // (the form takes a positive amount, not the new total — P5); a
    // transfer moves stock between places and leaves the total.
    switch (input.movementType) {
      case InventoryMovementType.receive:
      case InventoryMovementType.adjust:
      case InventoryMovementType.split:
      case InventoryMovementType.merge:
        onHand += input.qty;
      case InventoryMovementType.issue:
      case InventoryMovementType.consume:
        onHand -= input.qty;
      case InventoryMovementType.reserve:
        reserved += input.qty;
      case InventoryMovementType.release:
        reserved = (reserved - input.qty).clamp(0, double.infinity);
      case InventoryMovementType.transfer:
        break;
    }
    final atp = onHand - reserved;
    final unit = '${stored['unit'] ?? ''}'.trim();
    final nextRow = <String, dynamic>{
      ...stored,
      'onHand': onHand,
      'reserved': reserved,
      'availableToPromise': atp,
      'displayStock': unit.isEmpty ? '$onHand' : '$onHand $unit',
      'updatedAt': stamp,
    };
    await engine.record(
      operationType: 'inventory.movements.record',
      method: 'POST',
      endpoint: '/api/inventory/movements',
      body: CreateInventoryMovementRequest.fromInput(input).toJson(),
      preview: (_) => OutboxPreview.upsert(
        table: _materialsTable,
        key: input.materialBarcode,
        row: nextRow,
        label: 'Stock ${input.movementType.name} (${input.qty}) on ${stored['name'] ?? input.materialBarcode}',
        answerIsRecord: false,
      ),
    );
    final updated = MaterialDto.fromJson(nextRow).toRecord();
    return MaterialControlTowerDetail(
      material: updated,
      stockPositions: <StockPosition>[
        StockPosition(
          locationId: input.toLocationId ?? input.fromLocationId ?? (updated.location.isEmpty ? 'MAIN' : updated.location),
          locationName: updated.location.isEmpty ? 'Main Warehouse' : updated.location,
          lotCode: input.lotCode ?? updated.barcode,
          unitId: updated.unitId,
          onHandQty: onHand,
          reservedQty: reserved,
          damagedQty: 0,
          updatedAt: now,
        ),
      ],
      movements: const <InventoryMovement>[],
      reservations: const <InventoryReservation>[],
      alerts: const <InventoryAlert>[],
      linkedOrderDemand: updated.linkedOrderCount.toDouble(),
      linkedPipelineDemand: updated.linkedPipelineCount.toDouble(),
      pendingAlertsCount: updated.pendingAlertCount,
    );
  }

  @override
  Future<MaterialGroupConfiguration> updateGroupConfiguration(
    String barcode, {
    required bool inheritanceEnabled,
    required List<int> selectedItemIds,
    required List<GroupPropertyDraft> propertyDrafts,
    required List<GroupUnitGovernance> unitGovernance,
    required GroupUiPreferences uiPreferences,
    required List<String> discardedPropertyKeys,
  }) async {
    final engine = _outbox();
    if (engine == null) {
      return _wrote(
        _remote.updateGroupConfiguration(
          barcode,
          inheritanceEnabled: inheritanceEnabled,
          selectedItemIds: selectedItemIds,
          propertyDrafts: propertyDrafts,
          unitGovernance: unitGovernance,
          uiPreferences: uiPreferences,
          discardedPropertyKeys: discardedPropertyKeys,
        ),
      );
    }
    final stored = await _storedMaterial(barcode);
    if (stored == null) {
      return _wrote(
        _remote.updateGroupConfiguration(
          barcode,
          inheritanceEnabled: inheritanceEnabled,
          selectedItemIds: selectedItemIds,
          propertyDrafts: propertyDrafts,
          unitGovernance: unitGovernance,
          uiPreferences: uiPreferences,
          discardedPropertyKeys: discardedPropertyKeys,
        ),
      );
    }
    final q = QueuedSave(engine);
    final stamp = _clock().toUtc().toIso8601String();
    final nextRow = <String, dynamic>{
      ...stored,
      'inheritanceEnabled': inheritanceEnabled,
      'updatedAt': stamp,
    };
    await engine.record(
      operationType: 'materials.groupConfig',
      method: 'PATCH',
      endpoint: '/api/materials/${Uri.encodeComponent(barcode)}/group-config',
      body: <String, dynamic>{
        'inheritanceEnabled': inheritanceEnabled,
        'selectedItemIds': await q.refs(selectedItemIds),
        'propertyDrafts': propertyDrafts
            .map((draft) => GroupPropertyDraftDto.fromDomain(draft).toJson())
            .toList(growable: false),
        'unitGovernance': unitGovernance
            .map((row) => GroupUnitGovernanceDto.fromDomain(row).toJson())
            .toList(growable: false),
        'uiPreferences':
            GroupUiPreferencesDto.fromDomain(uiPreferences).toJson(),
        'discardedPropertyKeys': discardedPropertyKeys,
      },
      preview: (_) => OutboxPreview.upsert(
        table: _materialsTable,
        key: barcode,
        row: nextRow,
        label: 'Update group config for ${stored['name'] ?? barcode}',
      ),
    );
    return MaterialGroupConfiguration(
      inheritanceEnabled: inheritanceEnabled,
      selectedItemIds: selectedItemIds,
      propertyDrafts: propertyDrafts,
      unitGovernance: unitGovernance,
      uiPreferences: uiPreferences,
      discardedPropertyKeys: discardedPropertyKeys,
    );
  }

  // --- below: server creates barcodes / reads control tower -----------------

  @override
  Future<void> init() => _remote.init();

  @override
  Future<void> seedIfEmpty() => _remote.seedIfEmpty();

  @override
  Future<List<VariationStockRecord>> getVariationStock() => _remote.getVariationStock();

  @override
  Future<SaveParentResult> saveParentWithChildren(
    CreateParentMaterialInput input,
  ) => _wrote(_remote.saveParentWithChildren(input));

  @override
  Future<MaterialRecord?> incrementScanCount(String barcode) =>
      _wrote(_remote.incrementScanCount(barcode));

  @override
  Future<MaterialRecord> createChildMaterial(CreateChildMaterialInput input) =>
      _wrote(_remote.createChildMaterial(input));

  @override
  Future<List<MaterialActivityEvent>> getMaterialActivity(String barcode) =>
      _remote.getMaterialActivity(barcode);

  @override
  Future<InventoryHealthSnapshot> getInventoryHealth() => _remote.getInventoryHealth();

  @override
  Future<MaterialControlTowerDetail?> getMaterialControlTowerDetail(String barcode) =>
      _remote.getMaterialControlTowerDetail(barcode);

  @override
  Future<MaterialGroupConfiguration> getGroupConfiguration(String barcode) =>
      _remote.getGroupConfiguration(barcode);

  @override
  Future<EffectiveGroupSchema> getEffectiveSchema(int groupId) =>
      _remote.getEffectiveSchema(groupId);

  /// A write just went to the server: until the replica has applied it, reads
  /// of what it touched go to the network, or the refresh that follows a save
  /// shows the row as it was before.
  Future<T> _wrote<T>(Future<T> write) =>
      write.whenComplete(() {
        for (final table in const <String>[_materialsTable]) {
          _reader.wrote(table);
        }
      });
}
