import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/outbox_session.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/core/sync/queued_save.dart';
import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../domain/barcode_input.dart';
import '../../domain/material_batch.dart';
import '../../domain/node_run_status.dart';
import '../../domain/pipeline_run.dart';
import '../../domain/pipeline_template.dart';
import '../../domain/run_overrides.dart';
import '../../domain/stock_source.dart';
import 'pipeline_run_repository.dart';

/// Serves pipeline templates and runs from the local replica and queues
/// authoring and floor mutations via [OutboxSyncEngine.record]
/// (Docs/architecture/18-local-first-writes.md, Phase 4).
class LocalFirstPipelineRunRepository implements PipelineRunRepository {
  LocalFirstPipelineRunRepository({
    required PipelineRunRepository remote,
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
       _outbox = outbox ?? (() => OutboxSession.instance.engine),
       _clock = clock ?? DateTime.now;

  final PipelineRunRepository _remote;
  final ReplicaReader _reader;
  final OutboxSyncEngine? Function() _outbox;
  final DateTime Function() _clock;
  int _runSeq = 0;

  static const String _templatesTable = 'local_pipeline_templates';
  static const String _runsTable = 'local_pipeline_runs';

  @override
  Future<List<PipelineTemplate>> getTemplates() async {
    final local = await _reader.readAll<PipelineTemplate>(
      _templatesTable,
      orderBy: 'id ASC',
      fromJson: PipelineTemplate.fromJson,
    );
    return local ?? _remote.getTemplates();
  }

  @override
  Future<PipelineTemplate?> getTemplate(String id) async {
    final pending = await _reader.pending(_templatesTable, id);
    if (pending != null &&
        pending.deleted &&
        pending.state != PendingState.refused) {
      return null;
    }
    final local = await _reader.readOne<PipelineTemplate>(
      _templatesTable,
      keyColumn: 'id',
      key: id,
      fromJson: PipelineTemplate.fromJson,
    );
    return local ?? _remote.getTemplate(id);
  }

  @override
  Future<List<PipelineRun>> getRuns({String? templateId}) async {
    final local = await _reader.readAll<PipelineRun>(
      _runsTable,
      orderBy: 'rowid DESC',
      fromJson: PipelineRun.fromJson,
      overlaySort: (a, b) => b.createdAt.compareTo(a.createdAt),
    );
    if (local != null) {
      if (templateId == null) return local;
      return local
          .where((run) => run.templateId == templateId)
          .toList(growable: false);
    }
    return _remote.getRuns(templateId: templateId);
  }

  @override
  Future<PipelineRun?> getRun(String id) async {
    final pending = await _reader.pending(_runsTable, id);
    if (pending != null &&
        pending.deleted &&
        pending.state != PendingState.refused) {
      return null;
    }
    final local = await _reader.readOne<PipelineRun>(
      _runsTable,
      keyColumn: 'id',
      key: id,
      fromJson: PipelineRun.fromJson,
    );
    return local ?? _remote.getRun(id);
  }

  @override
  Future<List<PipelineRun>> getRunsForOrder(String orderNo) async {
    final local = await _reader.readAll<PipelineRun>(
      _runsTable,
      orderBy: 'rowid DESC',
      fromJson: PipelineRun.fromJson,
      overlaySort: (a, b) => b.createdAt.compareTo(a.createdAt),
    );
    if (local != null) {
      return local
          .where((run) => run.orderNo == orderNo)
          .toList(growable: false);
    }
    return _remote.getRunsForOrder(orderNo);
  }

  Future<PipelineRun?> _storedRun(String runId) => _reader.readOne<PipelineRun>(
    _runsTable,
    keyColumn: 'id',
    key: runId,
    fromJson: PipelineRun.fromJson,
    evenIfBehind: true,
  );

  @override
  Future<PipelineTemplate> createTemplate(PipelineTemplate template) async {
    final engine = _outbox();
    if (engine == null) return _wroteTemplates(_remote.createTemplate(template));
    final body = template.toJson();
    await engine.record(
      operationType: 'pipelines.templates.create',
      method: 'POST',
      endpoint: '/templates',
      body: body,
      preview: (_) => OutboxPreview.upsert(
        table: _templatesTable,
        key: template.id,
        row: body,
        label: 'Create pipeline ${template.name}',
      ),
    );
    return template;
  }

  @override
  Future<PipelineTemplate> updateTemplate(PipelineTemplate template) async {
    final engine = _outbox();
    if (engine == null) return _wroteTemplates(_remote.updateTemplate(template));
    final body = template.toJson();
    await engine.record(
      operationType: 'pipelines.templates.update',
      method: 'PUT',
      endpoint: '/templates/${Uri.encodeComponent(template.id)}',
      body: body,
      preview: (_) => OutboxPreview.upsert(
        table: _templatesTable,
        key: template.id,
        row: body,
        label: 'Save pipeline ${template.name}',
      ),
    );
    return template;
  }

  @override
  Future<void> deleteTemplate(String id) async {
    final engine = _outbox();
    if (engine == null) return _wroteTemplates(_remote.deleteTemplate(id));
    final stored = await _reader.readOne<PipelineTemplate>(
      _templatesTable,
      keyColumn: 'id',
      key: id,
      fromJson: PipelineTemplate.fromJson,
      evenIfBehind: true,
    );
    await engine.record(
      operationType: 'pipelines.templates.delete',
      method: 'DELETE',
      endpoint: '/templates/${Uri.encodeComponent(id)}',
      body: null,
      preview: (_) => OutboxPreview.delete(
        table: _templatesTable,
        key: id,
        label: 'Delete pipeline ${stored?.name ?? id}',
      ),
    );
  }

  @override
  Future<PipelineRun> createRun(
    String templateId, {
    String? name,
    String? orderNo,
    int? orderItemId,
    String? scrapRouting,
    int? outputVariationLeafNodeId,
    String? outputVariationPathLabel,
  }) async {
    final engine = _outbox();
    if (engine == null) {
      return _wroteRuns(
        _remote.createRun(
          templateId,
          name: name,
          orderNo: orderNo,
          orderItemId: orderItemId,
          scrapRouting: scrapRouting,
          outputVariationLeafNodeId: outputVariationLeafNodeId,
          outputVariationPathLabel: outputVariationPathLabel,
        ),
      );
    }
    final now = _clock();
    final runId = 'run-${now.millisecondsSinceEpoch}-${++_runSeq}';
    final template = await getTemplate(templateId);
    final initialStatuses = <String, NodeRunStatus>{
      if (template != null)
        for (final node in template.nodes) node.id: NodeRunStatus.pending,
    };
    final runName = (name != null && name.trim().isNotEmpty)
        ? name.trim()
        : 'Run ${now.day}/${now.month}/${now.year}';
    final q = QueuedSave(engine);
    final previewRun = PipelineRun(
      id: runId,
      templateId: templateId,
      templateVersion: 1,
      name: runName,
      status: 'planned',
      overrides: const RunOverrides(),
      nodeStatuses: initialStatuses,
      attachedBarcodeInputs: const <String, List<BarcodeInput>>{},
      createdAt: now,
      orderNo: orderNo,
      orderItemId: orderItemId,
      scrapRouting: scrapRouting ?? 'inventory',
    );
    await engine.record(
      operationType: 'production.runs.create',
      method: 'POST',
      endpoint: '/runs',
      body: <String, dynamic>{
        'id': runId,
        'templateId': templateId,
        'name': runName,
        'orderNo': orderNo,
        'orderItemId': await q.ref(orderItemId),
        'scrapRouting': scrapRouting ?? 'inventory',
        'outputVariationLeafNodeId': outputVariationLeafNodeId,
        'outputVariationPathLabel': outputVariationPathLabel,
      },
      preview: (_) => OutboxPreview.upsert(
        table: _runsTable,
        key: runId,
        row: previewRun.toJson(),
        label: 'Start run $runName',
      ),
    );
    return previewRun;
  }

  @override
  Future<void> deleteRun(String id) async {
    final engine = _outbox();
    if (engine == null) return _wroteRuns(_remote.deleteRun(id));
    final stored = await _storedRun(id);
    await engine.record(
      operationType: 'production.runs.delete',
      method: 'DELETE',
      endpoint: '/runs/${Uri.encodeComponent(id)}',
      body: null,
      preview: (_) => OutboxPreview.delete(
        table: _runsTable,
        key: id,
        label: 'Delete run ${stored?.name ?? id}',
      ),
    );
  }

  @override
  Future<PipelineRun> updateNodeStatus({
    required String runId,
    required String nodeId,
    required NodeRunStatus status,
    double? actualDurationHours,
    int? batchQuantity,
    String? machineOverride,
  }) async {
    final engine = _outbox();
    if (engine == null) {
      return _wroteRuns(
        _remote.updateNodeStatus(
          runId: runId,
          nodeId: nodeId,
          status: status,
          actualDurationHours: actualDurationHours,
          batchQuantity: batchQuantity,
          machineOverride: machineOverride,
        ),
      );
    }
    final stored = await _storedRun(runId);
    if (stored == null) {
      return _wroteRuns(
        _remote.updateNodeStatus(
          runId: runId,
          nodeId: nodeId,
          status: status,
          actualDurationHours: actualDurationHours,
          batchQuantity: batchQuantity,
          machineOverride: machineOverride,
        ),
      );
    }
    final nextStatuses = Map<String, NodeRunStatus>.from(stored.nodeStatuses)
      ..[nodeId] = status;
    final nextHours = Map<String, double>.from(
      stored.overrides.actualDurationHoursByNode,
    );
    if (actualDurationHours != null) nextHours[nodeId] = actualDurationHours;
    final nextQty = Map<String, int>.from(stored.overrides.batchQuantityByNode);
    if (batchQuantity != null) nextQty[nodeId] = batchQuantity;
    final nextMachine = Map<String, String>.from(
      stored.overrides.machineOverrideByNode,
    );
    if (machineOverride != null) nextMachine[nodeId] = machineOverride;

    final values = nextStatuses.values;
    final nextOverall = values.isNotEmpty &&
            values.every((s) => s == NodeRunStatus.done)
        ? 'completed'
        : (values.any(
                  (s) =>
                      s == NodeRunStatus.active ||
                      s == NodeRunStatus.done,
                )
                ? 'in_progress'
                : stored.status);
    final updated = stored.copyWith(
      status: nextOverall,
      nodeStatuses: nextStatuses,
      overrides: stored.overrides.copyWith(
        actualDurationHoursByNode: nextHours,
        batchQuantityByNode: nextQty,
        machineOverrideByNode: nextMachine,
      ),
    );
    await engine.record(
      operationType: 'production.runs.nodeStatus',
      method: 'PUT',
      endpoint: '/runs/${Uri.encodeComponent(runId)}/node-status',
      body: <String, dynamic>{
        'nodeId': nodeId,
        'status': status.value,
        'actualDurationHours': actualDurationHours,
        'batchQuantity': batchQuantity,
        'machineOverride': machineOverride,
      },
      preview: (_) => OutboxPreview.upsert(
        table: _runsTable,
        key: runId,
        row: updated.toJson(),
        label: 'Update stage ${status.value} on ${stored.name}',
      ),
    );
    return updated;
  }

  @override
  Future<List<StockSource>> stockSources({
    required int itemId,
    required int variationLeafNodeId,
  }) => _remote.stockSources(
    itemId: itemId,
    variationLeafNodeId: variationLeafNodeId,
  );

  @override
  Future<PipelineRun> attachQuantityToRunNode({
    required String runId,
    required String nodeId,
    required int itemId,
    required int variationLeafNodeId,
    required double quantity,
    required List<StockAllocation> allocations,
  }) async {
    final engine = _outbox();
    if (engine == null) {
      return _wroteRuns(
        _remote.attachQuantityToRunNode(
          runId: runId,
          nodeId: nodeId,
          itemId: itemId,
          variationLeafNodeId: variationLeafNodeId,
          quantity: quantity,
          allocations: allocations,
        ),
      );
    }
    final stored = await _storedRun(runId);
    if (stored == null) {
      return _wroteRuns(
        _remote.attachQuantityToRunNode(
          runId: runId,
          nodeId: nodeId,
          itemId: itemId,
          variationLeafNodeId: variationLeafNodeId,
          quantity: quantity,
          allocations: allocations,
        ),
      );
    }
    final q = QueuedSave(engine);
    final nextAttached = Map<String, List<BarcodeInput>>.from(
      stored.attachedBarcodeInputs,
    );
    final nodeList = List<BarcodeInput>.from(nextAttached[nodeId] ?? const []);
    for (final alloc in allocations) {
      nodeList.add(
        BarcodeInput(
          barcode: alloc.barcode,
          materialName: alloc.barcode,
          materialType: 'raw_material',
          scanCount: 0,
          quantity: alloc.quantity,
        ),
      );
    }
    nextAttached[nodeId] = nodeList;
    final updated = stored.copyWith(attachedBarcodeInputs: nextAttached);
    await engine.record(
      operationType: 'production.runs.assignQuantity',
      method: 'POST',
      endpoint: '/runs/${Uri.encodeComponent(runId)}/barcodes',
      body: <String, dynamic>{
        'nodeId': nodeId,
        'itemId': await q.ref(itemId),
        'variationLeafNodeId': variationLeafNodeId,
        'quantity': quantity,
        'allocations': allocations.map((a) => a.toJson()).toList(),
      },
      preview: (_) => OutboxPreview.upsert(
        table: _runsTable,
        key: runId,
        row: updated.toJson(),
        label: 'Assign stock to ${stored.name}',
      ),
    );
    return updated;
  }

  @override
  Future<PipelineRun> attachBarcodeToRunNode({
    required String runId,
    required String nodeId,
    required String barcode,
    double? quantity,
  }) async {
    final engine = _outbox();
    if (engine == null) {
      return _wroteRuns(
        _remote.attachBarcodeToRunNode(
          runId: runId,
          nodeId: nodeId,
          barcode: barcode,
          quantity: quantity,
        ),
      );
    }
    final stored = await _storedRun(runId);
    if (stored == null) {
      return _wroteRuns(
        _remote.attachBarcodeToRunNode(
          runId: runId,
          nodeId: nodeId,
          barcode: barcode,
          quantity: quantity,
        ),
      );
    }
    final nextAttached = Map<String, List<BarcodeInput>>.from(
      stored.attachedBarcodeInputs,
    );
    final nodeList = List<BarcodeInput>.from(nextAttached[nodeId] ?? const [])
      ..add(
        BarcodeInput(
          barcode: barcode,
          materialName: barcode,
          materialType: 'raw_material',
          scanCount: 0,
          quantity: quantity,
        ),
      );
    nextAttached[nodeId] = nodeList;
    final updated = stored.copyWith(attachedBarcodeInputs: nextAttached);
    await engine.record(
      operationType: 'production.runs.attachBarcode',
      method: 'POST',
      endpoint: '/runs/${Uri.encodeComponent(runId)}/barcodes',
      body: <String, dynamic>{
        'nodeId': nodeId,
        'barcode': barcode,
        'quantity': ?quantity,
      },
      preview: (_) => OutboxPreview.upsert(
        table: _runsTable,
        key: runId,
        row: updated.toJson(),
        label: 'Attach $barcode to ${stored.name}',
      ),
    );
    return updated;
  }

  @override
  Future<PipelineRun> updateAttachedBarcodeQuantity({
    required String runId,
    required String nodeId,
    required String barcode,
    required double quantity,
  }) async {
    final engine = _outbox();
    if (engine == null) {
      return _wroteRuns(
        _remote.updateAttachedBarcodeQuantity(
          runId: runId,
          nodeId: nodeId,
          barcode: barcode,
          quantity: quantity,
        ),
      );
    }
    final stored = await _storedRun(runId);
    if (stored == null) {
      return _wroteRuns(
        _remote.updateAttachedBarcodeQuantity(
          runId: runId,
          nodeId: nodeId,
          barcode: barcode,
          quantity: quantity,
        ),
      );
    }
    final nextAttached = Map<String, List<BarcodeInput>>.from(
      stored.attachedBarcodeInputs,
    );
    nextAttached[nodeId] = [
      for (final item in nextAttached[nodeId] ?? const <BarcodeInput>[])
        item.barcode == barcode
            ? BarcodeInput(
                barcode: item.barcode,
                materialName: item.materialName,
                materialType: item.materialType,
                scanCount: item.scanCount,
                quantity: quantity,
                unit: item.unit,
                sourceKind: item.sourceKind,
                sheetWeight: item.sheetWeight,
              )
            : item,
    ];
    final updated = stored.copyWith(attachedBarcodeInputs: nextAttached);
    await engine.record(
      operationType: 'production.runs.updateBarcodeQty',
      method: 'PUT',
      endpoint: '/runs/${Uri.encodeComponent(runId)}/barcodes',
      body: <String, dynamic>{
        'nodeId': nodeId,
        'barcode': barcode,
        'quantity': quantity,
      },
      preview: (_) => OutboxPreview.upsert(
        table: _runsTable,
        key: runId,
        row: updated.toJson(),
        label: 'Update $barcode qty on ${stored.name}',
      ),
    );
    return updated;
  }

  @override
  Future<PipelineRun> detachBarcodeFromRunNode({
    required String runId,
    required String nodeId,
    required String barcode,
  }) async {
    final engine = _outbox();
    if (engine == null) {
      return _wroteRuns(
        _remote.detachBarcodeFromRunNode(
          runId: runId,
          nodeId: nodeId,
          barcode: barcode,
        ),
      );
    }
    final stored = await _storedRun(runId);
    if (stored == null) {
      return _wroteRuns(
        _remote.detachBarcodeFromRunNode(
          runId: runId,
          nodeId: nodeId,
          barcode: barcode,
        ),
      );
    }
    final nextAttached = Map<String, List<BarcodeInput>>.from(
      stored.attachedBarcodeInputs,
    );
    nextAttached[nodeId] = (nextAttached[nodeId] ?? const <BarcodeInput>[])
        .where((item) => item.barcode != barcode)
        .toList(growable: false);
    final updated = stored.copyWith(attachedBarcodeInputs: nextAttached);
    await engine.record(
      operationType: 'production.runs.detachBarcode',
      method: 'DELETE',
      endpoint:
          '/runs/${Uri.encodeComponent(runId)}/barcodes/${Uri.encodeComponent(nodeId)}/${Uri.encodeComponent(barcode)}',
      body: null,
      preview: (_) => OutboxPreview.upsert(
        table: _runsTable,
        key: runId,
        row: updated.toJson(),
        label: 'Detach $barcode from ${stored.name}',
      ),
    );
    return updated;
  }

  @override
  Future<PipelineRun> updateNodeMetrics({
    required String runId,
    required String nodeId,
    required Map<String, dynamic> metrics,
  }) async {
    final engine = _outbox();
    if (engine == null) {
      return _wroteRuns(
        _remote.updateNodeMetrics(
          runId: runId,
          nodeId: nodeId,
          metrics: metrics,
        ),
      );
    }
    final stored = await _storedRun(runId);
    if (stored == null) {
      return _wroteRuns(
        _remote.updateNodeMetrics(
          runId: runId,
          nodeId: nodeId,
          metrics: metrics,
        ),
      );
    }
    final nextMetrics = Map<String, Map<String, dynamic>>.from(
      stored.nodeMetrics,
    )..[nodeId] = Map<String, dynamic>.from(metrics);
    final updated = stored.copyWith(nodeMetrics: nextMetrics);
    await engine.record(
      operationType: 'production.runs.nodeMetrics',
      method: 'PUT',
      endpoint: '/runs/${Uri.encodeComponent(runId)}/node-metrics',
      body: <String, dynamic>{'nodeId': nodeId, 'metrics': metrics},
      preview: (_) => OutboxPreview.upsert(
        table: _runsTable,
        key: runId,
        row: updated.toJson(),
        label: 'Save stage metrics on ${stored.name}',
      ),
    );
    return updated;
  }

  @override
  Future<void> logProductionScrap({
    required String runId,
    required String nodeId,
    required String materialBarcode,
    required double scrapQty,
    String? orderNo,
    int? scrapItemId,
    String? scrapItemName,
  }) async {
    final engine = _outbox();
    if (engine == null) {
      return _remote.logProductionScrap(
        runId: runId,
        nodeId: nodeId,
        materialBarcode: materialBarcode,
        scrapQty: scrapQty,
        orderNo: orderNo,
        scrapItemId: scrapItemId,
        scrapItemName: scrapItemName,
      );
    }
    final q = QueuedSave(engine);
    final stored = await _storedRun(runId);
    await engine.record(
      operationType: 'production.scrap.log',
      method: 'POST',
      endpoint: '/api/production-scrap',
      body: <String, dynamic>{
        'pipelineRunId': runId,
        'nodeId': nodeId,
        'materialBarcode': materialBarcode,
        'scrapQty': scrapQty,
        'orderNo': orderNo,
        if (scrapItemId != null) 'scrapItemId': await q.ref(scrapItemId),
        'scrapItemName': ?scrapItemName,
      },
      preview: stored == null
          ? null
          : (_) => OutboxPreview.upsert(
                table: _runsTable,
                key: runId,
                row: stored.toJson(),
                label: 'Log scrap ($scrapQty) on ${stored.name}',
                answerIsRecord: false,
              ),
    );
  }

  @override
  Future<PipelineRun> saveBatches({
    required String runId,
    required List<MaterialBatch> batches,
  }) async {
    final engine = _outbox();
    if (engine == null) {
      return _wroteRuns(_remote.saveBatches(runId: runId, batches: batches));
    }
    final stored = await _storedRun(runId);
    if (stored == null) {
      return _wroteRuns(_remote.saveBatches(runId: runId, batches: batches));
    }
    final updated = stored.copyWith(batches: batches);
    await engine.record(
      operationType: 'production.runs.batches',
      method: 'PUT',
      endpoint: '/runs/${Uri.encodeComponent(runId)}/batches',
      body: <String, dynamic>{
        'batches': batches.map((b) => b.toJson()).toList(),
      },
      preview: (_) => OutboxPreview.upsert(
        table: _runsTable,
        key: runId,
        row: updated.toJson(),
        label: 'Save batches on ${stored.name}',
      ),
    );
    return updated;
  }

  Future<T> _wroteTemplates<T>(Future<T> write) => write.whenComplete(() {
    _reader.wrote(_templatesTable);
  });

  Future<T> _wroteRuns<T>(Future<T> write) => write.whenComplete(() {
    _reader.wrote(_runsTable);
  });
}
