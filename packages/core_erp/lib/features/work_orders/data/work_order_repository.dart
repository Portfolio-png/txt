import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../core/sync/outbox.dart';
import '../../../core/sync/pending_overlay.dart';
import '../../../core/sync/queued_save.dart';
import '../../../core/sync/replica_reader.dart';
import '../../process_routes/domain/stage_pipeline.dart';
import '../../units/domain/mass.dart';
import '../domain/work_order_models.dart';

abstract class WorkOrderRepository {
  Future<List<WorkOrderRecord>> listWorkOrders({
    String status = '',
    int? machineId,
    String search = '',
  });

  Future<WorkOrderRecord?> getWorkOrder(int id);

  Future<List<WorkOrderRecord>> createFromOrder(int orderItemId);

  /// Takes an order in from a customer's file: the server makes its part
  /// record, order line and job together.
  Future<WorkOrderRecord> intakeOrder(WorkOrderIntake intake);

  /// The sections orders' files are kept in, as the shop made them.
  Future<List<OrderFileSection>> fileSections();

  Future<OrderFileSection> createFileSection(String name);

  Future<OrderFileSection> renameFileSection(int id, String name);

  /// Gives a file of an order that was taken another name, and answers with
  /// it: the extension is kept.
  Future<String> renameOrderFile(int id, String name);

  /// The benches a stage can be done at.
  Future<List<OrderBench>> benches();

  Future<OrderBench> createBench(String name);

  /// Takes a bench off the list; jobs already at it keep its name.
  Future<void> deleteBench(int id);

  /// Takes a section off the list; orders with files in it keep them.
  Future<void> deleteFileSection(int id);

  /// The customer's files on an order, by section.
  Future<List<OrderFileRecord>> orderFiles(String orderNo);

  /// More files for an order already taken; answers all of its files.
  Future<List<OrderFileRecord>> addOrderFiles(
    String orderNo,
    List<OrderFileRecord> files,
  );

  /// Attaches or replaces the CNC program or the part's 3D file, or corrects
  /// the PO. A field left null is kept as it is.
  Future<WorkOrderRecord> updateDetails(
    int id, {
    String? programFileKey,
    String? programFileName,
    String? cadFileKey,
    String? cadFileName,
    String? poNumber,
    String? poDate,
  });

  Future<WorkOrderRecord> assignMachine(
    int id, {
    int? machineId,
    String machineName = '',
  });

  /// Gives [machineId] [quantity] pieces of the job: how many it holds after
  /// this, not how many more, so saying it twice is the same as once. 0 takes
  /// back what it has not made. On a job kept as lots, [nodeKey] is the stage
  /// whose waiting pieces it takes.
  Future<WorkOrderRecord> setMachinePieces(
    int id, {
    required int machineId,
    required String machineName,
    required int quantity,
    String? nodeKey,
  });

  /// Moves a job's pieces on the floor (doc 21 P4): finished, scrapped,
  /// divided at a split or a floor decision, or a move taken back.
  Future<WorkOrderRecord> moveLots(int id, LotAction action);

  /// Puts the job at stage [seq] of its pipeline; one past the last finishes
  /// it. Said as where it is to be, so saying it twice is the same as once.
  Future<WorkOrderRecord> moveToStage(int id, int seq);

  /// Gives the job [pipeline], while it is not past the first stage of the
  /// one it has.
  Future<WorkOrderRecord> setPipeline(int id, StagePipeline pipeline);

  /// Says which stages of its pipeline the job does without: all of them each
  /// time, so one not in [stageIds] is gone through.
  Future<WorkOrderRecord> skipStages(int id, Set<int> stageIds);

  /// Puts the part this job makes into the Items master, named [name].
  Future<SavedItem> saveAsItem(int id, {required String name});

  /// Pieces made, or a machine started or paused. [machineId] says which
  /// machine; a job on one machine does not need it. [nodeKey] is the stage
  /// the machine holds pieces at, on a job kept as lots.
  Future<WorkOrderRecord> recordProgress(
    int id, {
    int? machineId,
    int? completedDelta,
    int? scrapDelta,
    int? completedQty,
    int? scrapQty,
    WorkOrderStatus? status,
    String note = '',
    String? nodeKey,
  });

  /// Records scrap weighed for a job; [entry]'s id is the server's to give.
  Future<WorkOrderRecord> addScrap(int id, ScrapEntry entry);

  /// Takes back scrap recorded by mistake.
  Future<WorkOrderRecord> takeBackScrap(int id, int scrapId);

  Future<WorkOrderDispatchResult> dispatchWorkOrder(
    int id, {
    int? quantity,
    String notes = '',
  });

  Future<void> deleteWorkOrder(int id);
}

class ApiWorkOrderRepository implements WorkOrderRepository {
  ApiWorkOrderRepository({
    http.Client? client,
    this.baseUrl = 'http://localhost:8080',
    this.useMockResponses = true,
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final String baseUrl;
  final bool useMockResponses;

  static final List<WorkOrderRecord> _mockOrders = <WorkOrderRecord>[];
  static int _mockChallanId = 500;
  static final List<OrderFileSection> _mockSections = <OrderFileSection>[
    const OrderFileSection(id: 1, name: '3D files'),
    const OrderFileSection(id: 2, name: '2D files'),
    const OrderFileSection(id: 3, name: 'G code'),
  ];
  static int _mockSectionId = 3;
  static final List<OrderBench> _mockBenches = <OrderBench>[];
  static final Map<String, List<OrderFileRecord>> _mockFiles =
      <String, List<OrderFileRecord>>{};

  String get _root => baseUrl.replaceFirst(RegExp(r'/$'), '');

  Map<String, dynamic> _decodeJson(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return decoded.cast<String, dynamic>();
    throw const FormatException('Unexpected JSON payload from work_orders API');
  }

  String _extractError(http.Response res, String fallback) {
    try {
      final map = _decodeJson(res.body);
      final err = map['error'];
      if (err is String && err.trim().isNotEmpty) return err;
    } catch (_) {}
    return fallback;
  }

  @override
  Future<List<WorkOrderRecord>> listWorkOrders({
    String status = '',
    int? machineId,
    String search = '',
  }) async {
    if (useMockResponses) {
      return _mockOrders.where((w) {
        if (status.isNotEmpty && w.status.apiValue != status) return false;
        if (machineId != null && w.heldBy(machineId) == null) return false;
        final needle = search.trim().toLowerCase();
        if (needle.isNotEmpty) {
          return w.woNo.toLowerCase().contains(needle) ||
              w.orderNo.toLowerCase().contains(needle) ||
              w.itemName.toLowerCase().contains(needle) ||
              w.clientName.toLowerCase().contains(needle) ||
              w.machineName.toLowerCase().contains(needle);
        }
        return true;
      }).toList(growable: false);
    }

    final query = <String, String>{};
    if (status.trim().isNotEmpty) query['status'] = status.trim();
    if (machineId != null) query['machineId'] = '$machineId';
    if (search.trim().isNotEmpty) query['search'] = search.trim();
    final uri = Uri.parse('$_root/api/work-orders').replace(
      queryParameters: query.isEmpty ? null : query,
    );
    final res = await _client.get(uri);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'Failed to load work orders (${res.statusCode})'));
    }
    final map = _decodeJson(res.body);
    final raw = map['workOrders'];
    if (raw is! List) return const <WorkOrderRecord>[];
    return raw
        .whereType<Map>()
        .map((e) => WorkOrderRecord.fromJson(e.cast<String, dynamic>()))
        .toList(growable: false);
  }

  Map<String, dynamic> _answer(http.Response res, String fallback) {
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, fallback));
    }
    return _decodeJson(res.body);
  }

  static List<Map<String, dynamic>> _rows(Object? raw) => [
    if (raw is List)
      for (final one in raw)
        if (one is Map) one.cast<String, dynamic>(),
  ];

  @override
  Future<List<OrderFileSection>> fileSections() async {
    if (useMockResponses) return List.of(_mockSections);
    final res = await _client.get(
      Uri.parse('$_root/api/work-orders/file-sections'),
    );
    final map = _answer(res, 'The folders could not be read.');
    return _rows(map['sections']).map(OrderFileSection.fromJson).toList();
  }

  @override
  Future<OrderFileSection> createFileSection(String name) async {
    if (useMockResponses) {
      final made = OrderFileSection(id: _mockSectionId += 1, name: name.trim());
      _mockSections.add(made);
      return made;
    }
    final res = await _client.post(
      Uri.parse('$_root/api/work-orders/file-sections'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{'name': name}),
    );
    final map = _answer(res, 'The folder could not be made.');
    return OrderFileSection.fromJson(
      (map['section'] as Map).cast<String, dynamic>(),
    );
  }

  @override
  Future<OrderFileSection> renameFileSection(int id, String name) async {
    if (useMockResponses) {
      final at = _mockSections.indexWhere((s) => s.id == id);
      return _mockSections[at] = OrderFileSection(id: id, name: name.trim());
    }
    final res = await _client.patch(
      Uri.parse('$_root/api/work-orders/file-sections/$id'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{'name': name}),
    );
    final map = _answer(res, 'The folder could not be renamed.');
    return OrderFileSection.fromJson(
      (map['section'] as Map).cast<String, dynamic>(),
    );
  }

  @override
  Future<String> renameOrderFile(int id, String name) async {
    if (useMockResponses) return name.trim();
    final res = await _client.patch(
      Uri.parse('$_root/api/work-orders/files/$id'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{'name': name}),
    );
    final map = _answer(res, 'The file could not be renamed.');
    return '${(map['orderFile'] as Map)['fileName']}';
  }

  @override
  Future<List<OrderBench>> benches() async {
    if (useMockResponses) return List.of(_mockBenches);
    final res = await _client.get(Uri.parse('$_root/api/work-orders/benches'));
    final map = _answer(res, 'The benches could not be read.');
    return _rows(map['benches']).map(OrderBench.fromJson).toList();
  }

  @override
  Future<OrderBench> createBench(String name) async {
    if (useMockResponses) {
      final made = OrderBench(id: _mockBenches.length + 1, name: name.trim());
      _mockBenches.add(made);
      return made;
    }
    final res = await _client.post(
      Uri.parse('$_root/api/work-orders/benches'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{'name': name}),
    );
    final map = _answer(res, 'The bench could not be made.');
    return OrderBench.fromJson((map['bench'] as Map).cast<String, dynamic>());
  }

  @override
  Future<void> deleteBench(int id) async {
    if (useMockResponses) return _mockBenches.removeWhere((b) => b.id == id);
    final res = await _client.delete(
      Uri.parse('$_root/api/work-orders/benches/$id'),
    );
    _answer(res, 'The bench could not be deleted.');
  }

  @override
  Future<void> deleteFileSection(int id) async {
    if (useMockResponses) {
      _mockSections.removeWhere((s) => s.id == id);
      return;
    }
    final res = await _client.delete(
      Uri.parse('$_root/api/work-orders/file-sections/$id'),
    );
    _answer(res, 'The folder could not be deleted.');
  }

  @override
  Future<List<OrderFileRecord>> orderFiles(String orderNo) async {
    if (useMockResponses) return List.of(_mockFiles[orderNo] ?? const []);
    final res = await _client.get(
      Uri.parse(
        '$_root/api/work-orders/files',
      ).replace(queryParameters: <String, String>{'orderNo': orderNo}),
    );
    final map = _answer(res, 'The files could not be read.');
    return _rows(map['files']).map(OrderFileRecord.fromJson).toList();
  }

  @override
  Future<List<OrderFileRecord>> addOrderFiles(
    String orderNo,
    List<OrderFileRecord> files,
  ) async {
    if (useMockResponses) {
      final had = _mockFiles[orderNo] ?? const <OrderFileRecord>[];
      return _mockFiles[orderNo] = [
        ...had,
        for (final (i, f) in files.indexed)
          OrderFileRecord(
            id: had.length + i + 1,
            sectionId: f.sectionId,
            fileKey: f.fileKey,
            fileName: f.fileName,
            sizeBytes: f.sizeBytes,
          ),
      ];
    }
    final res = await _client.post(
      Uri.parse('$_root/api/work-orders/files'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{
        'orderNo': orderNo,
        'files': [for (final f in files) f.toJson()],
      }),
    );
    final map = _answer(res, 'The files were not added.');
    return _rows(map['files']).map(OrderFileRecord.fromJson).toList();
  }

  @override
  Future<WorkOrderRecord?> getWorkOrder(int id) async {
    if (useMockResponses) {
      return _mockOrders.where((w) => w.id == id).firstOrNull;
    }
    final res = await _client.get(Uri.parse('$_root/api/work-orders/$id'));
    if (res.statusCode == 404) return null;
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'Failed to load work order ($id)'));
    }
    final map = _decodeJson(res.body);
    final raw = map['workOrder'];
    if (raw is! Map) return null;
    return WorkOrderRecord.fromJson(raw.cast<String, dynamic>());
  }

  @override
  Future<List<WorkOrderRecord>> createFromOrder(int orderItemId) async {
    if (useMockResponses) {
      final now = DateTime.now().toUtc().toIso8601String();
      final nextId = _mockOrders.length + 1;
      final created = WorkOrderRecord(
        id: nextId,
        woNo: 'WO-DEMO-${nextId.toString().padLeft(4, '0')}',
        orderItemId: orderItemId,
        orderNo: 'ORD-DEMO-$orderItemId',
        itemId: 1,
        itemName: 'CNC Part #$orderItemId',
        clientName: 'Demo Client',
        targetQty: 5,
        createdAt: now,
        updatedAt: now,
      );
      _mockOrders.insert(0, created);
      return <WorkOrderRecord>[created];
    }

    final res = await _client.post(
      Uri.parse('$_root/api/work-orders/from-order'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{'orderItemId': orderItemId}),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'Failed to queue work order (${res.statusCode})'));
    }
    final map = _decodeJson(res.body);
    final raw = map['workOrders'];
    if (raw is! List) return const <WorkOrderRecord>[];
    return raw
        .whereType<Map>()
        .map((e) => WorkOrderRecord.fromJson(e.cast<String, dynamic>()))
        .toList(growable: false);
  }

  @override
  Future<WorkOrderRecord> intakeOrder(WorkOrderIntake intake) async {
    if (useMockResponses) {
      final id = _mockOrders.length + 1;
      final no = id.toString().padLeft(4, '0');
      final now = DateTime.now().toUtc().toIso8601String();
      final name = intake.partName.trim().isNotEmpty
          ? intake.partName.trim()
          : intake.cadFileName.replaceFirst(RegExp(r'\.[^.]+$'), '');
      final made = WorkOrderRecord(
        id: id,
        woNo: 'WO-DEMO-$no',
        orderItemId: 9000 + id,
        orderNo: 'ORD-DEMO-$no',
        itemId: 9000 + id,
        itemName: name.isEmpty ? 'CNC part' : name,
        cadFileKey: intake.cadFileKey,
        cadFileName: intake.cadFileName,
        clientId: intake.clientId,
        targetQty: intake.quantity,
        programFileKey: intake.programFileKey,
        programFileName: intake.programFileName,
        poNumber: intake.poNumber,
        poDate: intake.poDate,
        createdAt: now,
        updatedAt: now,
      );
      final pipeline = intake.pipeline;
      final taken = pipeline == null
          ? made
          : made.withPipeline(
              pipeline,
              skip: intake.skipStageIds,
              choices: intake.stageChoices,
              start: !intake.draft,
              updatedAt: now,
            );
      _mockOrders.insert(0, taken);
      _mockFiles[taken.orderNo] = intake.files;
      return taken;
    }
    final res = await _client.post(
      Uri.parse('$_root/api/work-orders/intake'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(intake.toJson()),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'The order was not taken in'));
    }
    final map = _decodeJson(res.body);
    return WorkOrderRecord.fromJson(
      (map['workOrder'] as Map).cast<String, dynamic>(),
    );
  }

  @override
  Future<WorkOrderRecord> updateDetails(
    int id, {
    String? programFileKey,
    String? programFileName,
    String? cadFileKey,
    String? cadFileName,
    String? poNumber,
    String? poDate,
  }) async {
    if (useMockResponses) {
      final idx = _mockOrders.indexWhere((w) => w.id == id);
      if (idx < 0) throw StateError('Work order not found');
      return _mockOrders[idx] = _mockOrders[idx].copyWith(
        programFileKey: programFileKey,
        programFileName: programFileName,
        cadFileKey: cadFileKey,
        cadFileName: cadFileName,
        poNumber: poNumber,
        poDate: poDate,
        updatedAt: DateTime.now().toUtc().toIso8601String(),
      );
    }
    final res = await _client.patch(
      Uri.parse('$_root/api/work-orders/$id/details'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{
        'programFileKey': ?programFileKey,
        'programFileName': ?programFileName,
        'cadFileKey': ?cadFileKey,
        'cadFileName': ?cadFileName,
        'poNumber': ?poNumber,
        'poDate': ?poDate,
      }),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'The order was not updated'));
    }
    final map = _decodeJson(res.body);
    return WorkOrderRecord.fromJson(
      (map['workOrder'] as Map).cast<String, dynamic>(),
    );
  }

  @override
  Future<WorkOrderRecord> assignMachine(
    int id, {
    int? machineId,
    String machineName = '',
  }) async {
    if (useMockResponses) {
      final idx = _mockOrders.indexWhere((w) => w.id == id);
      if (idx < 0) throw StateError('Work order not found');
      return _mockOrders[idx] = _onOneMachine(
        _mockOrders[idx],
        machineId,
        machineName,
        DateTime.now().toUtc().toIso8601String(),
      );
    }

    final res = await _client.patch(
      Uri.parse('$_root/api/work-orders/$id/machine'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{
        'machineId': machineId,
        if (machineName.trim().isNotEmpty) 'machineName': machineName.trim(),
      }),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'Failed to assign machine'));
    }
    final map = _decodeJson(res.body);
    return WorkOrderRecord.fromJson((map['workOrder'] as Map).cast<String, dynamic>());
  }

  @override
  Future<WorkOrderRecord> setMachinePieces(
    int id, {
    required int machineId,
    required String machineName,
    required int quantity,
    String? nodeKey,
  }) async {
    if (useMockResponses && nodeKey != null) throw StateError(_lotsNeedServer);
    if (useMockResponses) {
      final idx = _mockOrders.indexWhere((w) => w.id == id);
      if (idx < 0) throw StateError('Work order not found');
      return _mockOrders[idx] = _mockOrders[idx].withMachinePieces(
        machineId,
        machineName: machineName,
        quantity: quantity,
        updatedAt: DateTime.now().toUtc().toIso8601String(),
      );
    }
    final res = await _client.put(
      Uri.parse('$_root/api/work-orders/$id/machines/$machineId'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{'quantity': quantity, 'nodeKey': ?nodeKey}),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'The pieces were not handed out'));
    }
    final map = _decodeJson(res.body);
    return WorkOrderRecord.fromJson(
      (map['workOrder'] as Map).cast<String, dynamic>(),
    );
  }

  static const _lotsNeedServer = 'Where pieces go on the floor needs the server.';

  @override
  Future<WorkOrderRecord> moveLots(int id, LotAction action) {
    final (method, what, body, fallback) = switch (action) {
      FinishPieces(:final nodeKey, :final pieces, :final machineId, :final pass) => (
        'POST',
        'lots/finish',
        <String, dynamic>{'nodeKey': nodeKey, 'pieces': pieces, 'machineId': ?machineId, if (pass > 0) 'pass': pass},
        'The pieces were not moved on',
      ),
      ScrapPieces(:final nodeKey, :final pieces, :final machineId, :final pass) => (
        'POST',
        'lots/scrap',
        <String, dynamic>{'nodeKey': nodeKey, 'pieces': pieces, 'machineId': ?machineId, if (pass > 0) 'pass': pass},
        'The pieces were not scrapped',
      ),
      ReportNode() => (
        'POST',
        'lots/report',
        <String, dynamic>{
          'nodeKey': action.nodeKey,
          'state': action.state.wire,
          'pieces': action.pieces,
          'weightMg': ?action.weightMg,
          if (action.note.isNotEmpty) 'note': action.note,
          if (action.photoKey.isNotEmpty) 'photoKey': action.photoKey,
          if (action.photoKeys.isNotEmpty) 'photoKeys': action.photoKeys,
          if (action.pass > 0) 'pass': action.pass,
          'source': action.source.name,
          'requestKey': action.requestKey,
        },
        'The report was not sent',
      ),
      TakePieces(:final nodeKey, :final pieces, :final pass, :final requestKey) => (
        'POST',
        'lots/take',
        <String, dynamic>{
          'nodeKey': nodeKey,
          'pieces': pieces,
          if (pass > 0) 'pass': pass,
          if (requestKey.isNotEmpty) 'requestKey': requestKey,
        },
        'The pieces were not taken',
      ),
      DividePieces(:final nodeKey, :final ways, :final pass) => (
        'POST',
        'lots/divide',
        <String, dynamic>{'nodeKey': nodeKey, 'ways': ways, if (pass > 0) 'pass': pass},
        'The pieces were not divided',
      ),
      NoteNode() => (
        'POST',
        'notes',
        <String, dynamic>{
          'nodeKey': action.nodeKey,
          'text': action.text,
          if (action.pass > 0) 'pass': action.pass,
          'requestKey': action.requestKey,
        },
        'The note was not added',
      ),
      TakeBackMove(:final moveId) => (
        'DELETE',
        'moves/$moveId',
        const <String, dynamic>{},
        'The move was not taken back',
      ),
    };
    return _putOn(
      id,
      what,
      body,
      method: method,
      fallback: fallback,
      mock: (job, at) => throw StateError(_lotsNeedServer),
    );
  }

  @override
  Future<WorkOrderRecord> moveToStage(int id, int seq) => _putOn(
    id,
    'stage',
    <String, dynamic>{'seq': seq},
    fallback: 'The stage was not changed',
    mock: (job, at) => job.withStage(seq, updatedAt: at),
  );

  @override
  Future<WorkOrderRecord> setPipeline(int id, StagePipeline pipeline) => _putOn(
    id,
    'pipeline',
    <String, dynamic>{'pipelineId': pipeline.id},
    fallback: 'The pipeline was not changed',
    mock: (job, at) => job.withPipeline(pipeline, updatedAt: at),
  );

  @override
  Future<WorkOrderRecord> skipStages(int id, Set<int> stageIds) => _putOn(
    id,
    'skipped-stages',
    <String, dynamic>{'stageIds': stageIds.toList(growable: false)},
    fallback: 'The stages were not changed',
    mock: (job, at) => job.withSkipped(stageIds, updatedAt: at),
  );

  static Map<String, dynamic> _scrapBody(ScrapEntry entry) => <String, dynamic>{
    'weightMg': entry.weightMg,
    'stageId': ?entry.stageId,
    'machineId': ?entry.machineId,
    'occurredAt': entry.occurredAt,
  };

  @override
  Future<WorkOrderRecord> addScrap(int id, ScrapEntry entry) => _putOn(
    id,
    'scrap',
    _scrapBody(entry),
    method: 'POST',
    fallback: 'The scrap was not recorded',
    mock: (job, at) => job.copyWith(
      scrap: [
        ...job.scrap,
        ScrapEntry.fromJson({...entry.toJson(), 'id': job.scrap.length + 1}),
      ],
      updatedAt: at,
    ),
  );

  @override
  Future<WorkOrderRecord> takeBackScrap(int id, int scrapId) => _putOn(
    id,
    'scrap/$scrapId',
    const <String, dynamic>{},
    method: 'DELETE',
    fallback: 'The scrap was not taken back',
    mock: (job, at) => job.copyWith(
      scrap: [
        for (final one in job.scrap)
          if (one.id != scrapId) one,
      ],
      updatedAt: at,
    ),
  );

  Future<WorkOrderRecord> _putOn(
    int id,
    String what,
    Map<String, dynamic> body, {
    String method = 'PUT',
    required String fallback,
    required WorkOrderRecord Function(WorkOrderRecord job, String at) mock,
  }) async {
    if (useMockResponses) {
      final idx = _mockOrders.indexWhere((w) => w.id == id);
      if (idx < 0) throw StateError('Work order not found');
      return _mockOrders[idx] = mock(
        _mockOrders[idx],
        DateTime.now().toUtc().toIso8601String(),
      );
    }
    final request =
        http.Request(method, Uri.parse('$_root/api/work-orders/$id/$what'))
          ..headers['Content-Type'] = 'application/json'
          ..body = jsonEncode(body);
    final res = await http.Response.fromStream(await _client.send(request));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, fallback));
    }
    final map = _decodeJson(res.body);
    return WorkOrderRecord.fromJson(
      (map['workOrder'] as Map).cast<String, dynamic>(),
    );
  }

  @override
  Future<SavedItem> saveAsItem(int id, {required String name}) async {
    if (useMockResponses) {
      final found = _mockOrders.firstWhere(
        (w) => w.id == id,
        orElse: () => throw StateError('Work order not found'),
      );
      return SavedItem(
        itemId: found.itemId,
        itemName: name.trim().isEmpty ? found.itemName : name.trim(),
      );
    }
    final res = await _client.post(
      Uri.parse('$_root/api/work-orders/$id/save-as-item'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{'name': name.trim()}),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'The part was not saved as an item'));
    }
    final map = _decodeJson(res.body);
    return SavedItem(
      itemId: _int(map['itemId']) ?? 0,
      itemName: '${map['itemName'] ?? name}',
      alreadySaved: map['alreadySaved'] == true,
    );
  }

  @override
  Future<WorkOrderRecord> recordProgress(
    int id, {
    int? machineId,
    int? completedDelta,
    int? scrapDelta,
    int? completedQty,
    int? scrapQty,
    WorkOrderStatus? status,
    String note = '',
    String? nodeKey,
  }) async {
    if (useMockResponses && nodeKey != null) throw StateError(_lotsNeedServer);
    if (useMockResponses) {
      final idx = _mockOrders.indexWhere((w) => w.id == id);
      if (idx < 0) throw StateError('Work order not found');
      return _mockOrders[idx] = _mockOrders[idx].withProgress(
        machineId: machineId,
        completedDelta: completedDelta,
        scrapDelta: scrapDelta,
        completedQty: completedQty,
        scrapQty: scrapQty,
        status: status,
        updatedAt: DateTime.now().toUtc().toIso8601String(),
      );
    }

    final res = await _client.patch(
      Uri.parse('$_root/api/work-orders/$id/progress'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{
        'machineId': ?machineId,
        'completedDelta': ?completedDelta,
        'scrapDelta': ?scrapDelta,
        'completedQty': ?completedQty,
        'scrapQty': ?scrapQty,
        if (status != null) 'status': status.apiValue,
        if (note.trim().isNotEmpty) 'note': note.trim(),
        'nodeKey': ?nodeKey,
      }),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'Failed to update progress'));
    }
    final map = _decodeJson(res.body);
    return WorkOrderRecord.fromJson((map['workOrder'] as Map).cast<String, dynamic>());
  }

  @override
  Future<WorkOrderDispatchResult> dispatchWorkOrder(
    int id, {
    int? quantity,
    String notes = '',
  }) async {
    if (useMockResponses) {
      final idx = _mockOrders.indexWhere((w) => w.id == id);
      if (idx < 0) throw StateError('Work order not found');
      final prev = _mockOrders[idx];
      if (prev.challanId != null) {
        return WorkOrderDispatchResult(
          workOrder: prev,
          challanId: prev.challanId,
          challanNo: prev.challanNo,
          alreadyDispatched: true,
        );
      }
      final cId = _mockChallanId++;
      final cNo = 'DC-DEMO-$cId';
      final now = DateTime.now().toUtc().toIso8601String();
      final qty = quantity ?? (prev.completedQty > 0 ? prev.completedQty : prev.targetQty);
      final next = prev.copyWith(
        status: WorkOrderStatus.dispatched,
        dispatchedQty: qty,
        completedQty: prev.completedQty < qty ? qty : prev.completedQty,
        challanId: cId,
        challanNo: cNo,
        updatedAt: now,
      ).withPipelineOver(updatedAt: now);
      _mockOrders[idx] = next;
      return WorkOrderDispatchResult(
        workOrder: next,
        challanId: cId,
        challanNo: cNo,
        alreadyDispatched: false,
      );
    }

    final res = await _client.post(
      Uri.parse('$_root/api/work-orders/$id/dispatch'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(<String, dynamic>{
        'quantity': ?quantity,
        if (notes.trim().isNotEmpty) 'notes': notes.trim(),
      }),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'Failed to dispatch work order'));
    }
    final map = _decodeJson(res.body);
    return WorkOrderDispatchResult(
      workOrder: WorkOrderRecord.fromJson(
        (map['workOrder'] as Map).cast<String, dynamic>(),
      ),
      challanId: _int(map['challanId']),
      challanNo: '${map['challanNo'] ?? ''}',
      alreadyDispatched: map['alreadyDispatched'] == true,
    );
  }

  @override
  Future<void> deleteWorkOrder(int id) async {
    if (useMockResponses) {
      _mockOrders.removeWhere((w) => w.id == id);
      return;
    }
    final res = await _client.delete(Uri.parse('$_root/api/work-orders/$id'));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_extractError(res, 'Failed to delete work order'));
    }
  }
}

class LocalFirstWorkOrderRepository implements WorkOrderRepository {
  LocalFirstWorkOrderRepository({
    required WorkOrderRepository remote,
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

  final WorkOrderRepository _remote;

  /// The server itself: what the local copy does not keep, such as a job's
  /// log, is read from it.
  WorkOrderRepository get remote => _remote;
  final ReplicaReader _reader;
  final OutboxSyncEngine? Function() _outbox;
  final DateTime Function() _clock;
  static const String _table = 'local_work_orders';

  /// Where each of [files] still in the queue was stored, by the key it goes by
  /// on this computer. A save that goes straight to the server must name the
  /// file as the server knows it, or nobody else can ever open it: so what is
  /// waiting is sent first, and the save is refused when it cannot be.
  Future<Map<String, String>> _storedKeys(
    Iterable<(String key, String name)> files,
  ) async {
    final waiting = {
      for (final (key, name) in files)
        if (OutboxSyncEngine.isLocalFile(key)) key: name,
    };
    if (waiting.isEmpty) return const <String, String>{};
    final engine = _outbox();
    await engine?.flushNow();
    final stored = <String, String>{};
    for (final MapEntry(:key, value: name) in waiting.entries) {
      final id = key.substring(key.indexOf(':') + 1);
      final entry = await engine?.store.entry(id);
      if (entry?.status == OutboxStatus.conflict) {
        throw StateError(
          'The server did not take $name: '
          '${entry!.lastError ?? 'no reason was given'}.',
        );
      }
      final answer = entry?.status == OutboxStatus.synced
          ? jsonDecode(entry!.serverResponseJson ?? 'null')
          : null;
      final kept = answer is Map ? answer['objectKey'] : null;
      if (kept is! String || kept.isEmpty) {
        throw StateError(
          '$name has not reached the server yet. Check the connection and '
          'save again.',
        );
      }
      stored[key] = kept;
    }
    return stored;
  }

  // The files of an order, and the sections they are in, are the server's, as
  // taking the order in is.
  @override
  Future<List<OrderFileSection>> fileSections() => _remote.fileSections();

  @override
  Future<OrderFileSection> createFileSection(String name) =>
      _remote.createFileSection(name);

  @override
  Future<OrderFileSection> renameFileSection(int id, String name) =>
      _remote.renameFileSection(id, name);

  @override
  Future<String> renameOrderFile(int id, String name) =>
      _remote.renameOrderFile(id, name);

  @override
  Future<List<OrderBench>> benches() => _remote.benches();

  @override
  Future<OrderBench> createBench(String name) => _remote.createBench(name);

  @override
  Future<void> deleteBench(int id) => _remote.deleteBench(id);

  @override
  Future<void> deleteFileSection(int id) => _remote.deleteFileSection(id);

  @override
  Future<List<OrderFileRecord>> orderFiles(String orderNo) =>
      _remote.orderFiles(orderNo);

  /// Files picked with no connection are stored first, as an order's are.
  @override
  Future<List<OrderFileRecord>> addOrderFiles(
    String orderNo,
    List<OrderFileRecord> files,
  ) async {
    final keys = await _storedKeys([
      for (final f in files) (f.fileKey, f.fileName),
    ]);
    return _remote.addOrderFiles(orderNo, [
      for (final f in files)
        OrderFileRecord(
          sectionId: f.sectionId,
          fileKey: keys[f.fileKey] ?? f.fileKey,
          fileName: f.fileName,
          sizeBytes: f.sizeBytes,
        ),
    ]);
  }

  static bool _isUnreachable(Object error) =>
      error is SocketException ||
      error is http.ClientException ||
      error is TimeoutException ||
      error is HandshakeException;

  @override
  Future<List<WorkOrderRecord>> listWorkOrders({
    String status = '',
    int? machineId,
    String search = '',
  }) async {
    final local = await _reader.readAll<WorkOrderRecord>(
      _table,
      orderBy: 'datetime(updated_at) DESC, id DESC',
      fromJson: WorkOrderRecord.fromJson,
      overlaySort: (a, b) => b.updatedAt.compareTo(a.updatedAt),
    );
    if (local != null) {
      return local.where((w) {
        if (status.isNotEmpty && w.status.apiValue != status) return false;
        if (machineId != null && w.heldBy(machineId) == null) return false;
        final needle = search.trim().toLowerCase();
        if (needle.isNotEmpty) {
          return w.woNo.toLowerCase().contains(needle) ||
              w.orderNo.toLowerCase().contains(needle) ||
              w.itemName.toLowerCase().contains(needle) ||
              w.clientName.toLowerCase().contains(needle) ||
              w.machineName.toLowerCase().contains(needle);
        }
        return true;
      }).toList(growable: false);
    }
    return _remote.listWorkOrders(
      status: status,
      machineId: machineId,
      search: search,
    );
  }

  @override
  Future<WorkOrderRecord?> getWorkOrder(int id) async {
    final local = await _reader.readOne<WorkOrderRecord>(
      _table,
      key: id,
      keyColumn: 'id',
      fromJson: WorkOrderRecord.fromJson,
    );
    if (local != null) return local;
    return _remote.getWorkOrder(id);
  }

  @override
  Future<List<WorkOrderRecord>> createFromOrder(int orderItemId) async {
    final created = await _remote.createFromOrder(orderItemId);
    _reader.wrote(_table);
    return created;
  }

  // Taking an order in makes a part, an order line and a job together, with
  // numbers only the server gives: it needs the server (as createFromOrder).
  @override
  Future<WorkOrderRecord> intakeOrder(WorkOrderIntake intake) async {
    final keys = await _storedKeys(intake.fileKeys);
    final created = await _remote.intakeOrder(
      intake.withFileKeys((key) => keys[key] ?? key),
    );
    _reader.wrote(_table);
    return created;
  }

  @override
  Future<WorkOrderRecord> updateDetails(
    int id, {
    String? programFileKey,
    String? programFileName,
    String? cadFileKey,
    String? cadFileName,
    String? poNumber,
    String? poDate,
  }) async {
    final keys = await _storedKeys([
      if (programFileKey != null) (programFileKey, programFileName ?? ''),
      if (cadFileKey != null) (cadFileKey, cadFileName ?? ''),
    ]);
    final updated = await _remote.updateDetails(
      id,
      programFileKey: keys[programFileKey] ?? programFileKey,
      programFileName: programFileName,
      cadFileKey: keys[cadFileKey] ?? cadFileKey,
      cadFileName: cadFileName,
      poNumber: poNumber,
      poDate: poDate,
    );
    _reader.wrote(_table);
    return updated;
  }

  @override
  Future<WorkOrderRecord> assignMachine(
    int id, {
    int? machineId,
    String machineName = '',
  }) async {
    final engine = _outbox();
    try {
      final updated = await _remote.assignMachine(
        id,
        machineId: machineId,
        machineName: machineName,
      );
      _reader.wrote(_table);
      return updated;
    } catch (error) {
      if (engine == null || !_isUnreachable(error)) rethrow;
    }

    final updated = _onOneMachine(
      await _known(id),
      machineId,
      machineName,
      _clock().toUtc().toIso8601String(),
    );
    await engine.record(
      operationType: 'work_orders.machine',
      method: 'PATCH',
      endpoint: '/api/work-orders/$id/machine',
      body: <String, dynamic>{
        'machineId': await QueuedSave(engine).ref(machineId),
        'machineName': machineName,
      },
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: id,
        row: updated.toJson(),
        label: 'Assign ${updated.woNo} to $machineName',
      ),
    );
    return updated;
  }

  /// The job as this computer has it. Nothing can be worked out about one it
  /// has never seen, so that is said instead of guessed at.
  Future<WorkOrderRecord> _known(int id) async {
    final WorkOrderRecord? found;
    try {
      found = await getWorkOrder(id);
    } catch (error) {
      if (!_isUnreachable(error)) rethrow;
      throw StateError(
        'The server could not be reached, and this job is not on this '
        'computer yet. Check the connection and try again.',
      );
    }
    if (found == null) throw StateError('Work order not found');
    return found;
  }

  @override
  Future<WorkOrderRecord> setMachinePieces(
    int id, {
    required int machineId,
    required String machineName,
    required int quantity,
    String? nodeKey,
  }) async {
    final engine = _outbox();
    try {
      final updated = await _remote.setMachinePieces(
        id,
        machineId: machineId,
        machineName: machineName,
        quantity: quantity,
        nodeKey: nodeKey,
      );
      _reader.wrote(_table);
      return updated;
    } catch (error) {
      // Where a job kept as lots has its pieces is the server's to say.
      if (engine == null || nodeKey != null || !_isUnreachable(error)) rethrow;
    }
    final updated = (await _known(id)).withMachinePieces(
      machineId,
      machineName: machineName,
      quantity: quantity,
      updatedAt: _clock().toUtc().toIso8601String(),
    );
    await engine.record(
      operationType: 'work_orders.machine_pieces',
      method: 'PUT',
      endpoint:
          '/api/work-orders/$id/machines/${await engine.pathId(machineId)}',
      body: <String, dynamic>{'quantity': quantity},
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: id,
        row: updated.toJson(),
        label: '${updated.itemName}: $quantity pcs on $machineName',
      ),
    );
    return updated;
  }

  @override
  Future<WorkOrderRecord> moveToStage(int id, int seq) => _orQueued(
    id,
    () => _remote.moveToStage(id, seq),
    change: (job, at) => job.withStage(seq, updatedAt: at),
    operationType: 'work_orders.stage',
    what: 'stage',
    body: <String, dynamic>{'seq': seq},
    label: (job) => job.currentStage?.name ?? 'pipeline finished',
  );

  @override
  Future<WorkOrderRecord> skipStages(int id, Set<int> stageIds) => _orQueued(
    id,
    () => _remote.skipStages(id, stageIds),
    change: (job, at) => job.withSkipped(stageIds, updatedAt: at),
    operationType: 'work_orders.skipped_stages',
    what: 'skipped-stages',
    body: <String, dynamic>{'stageIds': stageIds.toList(growable: false)},
    label: (job) => 'its stages',
  );

  @override
  Future<WorkOrderRecord> addScrap(int id, ScrapEntry entry) => _orQueued(
    id,
    () => _remote.addScrap(id, entry),
    change: (job, at) =>
        job.copyWith(scrap: [...job.scrap, entry], updatedAt: at),
    operationType: 'work_orders.scrap',
    method: 'POST',
    what: 'scrap',
    body: ApiWorkOrderRepository._scrapBody(entry),
    label: (_) => '${kilogramsText(entry.weightMg)} scrap',
  );

  // Where pieces are on the floor is the server's to say (doc 21 P4): each
  // move needs the server.
  @override
  Future<WorkOrderRecord> moveLots(int id, LotAction action) async {
    final updated = await _remote.moveLots(id, action);
    _reader.wrote(_table);
    return updated;
  }

  // Which entry it is, is the server's to say: it needs the server.
  @override
  Future<WorkOrderRecord> takeBackScrap(int id, int scrapId) async {
    final updated = await _remote.takeBackScrap(id, scrapId);
    _reader.wrote(_table);
    return updated;
  }

  /// Changes a job on the server, or, with no connection, works [change] out
  /// here and leaves the request waiting.
  Future<WorkOrderRecord> _orQueued(
    int id,
    Future<WorkOrderRecord> Function() send, {
    required WorkOrderRecord Function(WorkOrderRecord job, String at) change,
    required String operationType,
    required String what,
    required Map<String, dynamic> body,
    required String Function(WorkOrderRecord job) label,
    String method = 'PUT',
  }) async {
    final engine = _outbox();
    try {
      final updated = await send();
      _reader.wrote(_table);
      return updated;
    } catch (error) {
      if (engine == null || !_isUnreachable(error)) rethrow;
    }
    final updated = change(
      await _known(id),
      _clock().toUtc().toIso8601String(),
    );
    await engine.record(
      operationType: operationType,
      method: method,
      endpoint: '/api/work-orders/$id/$what',
      body: body,
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: id,
        row: updated.toJson(),
        label: '${updated.itemName}: ${label(updated)}',
      ),
    );
    return updated;
  }

  // The pipelines are the server's, and so is whether this one can still be
  // given: it needs the server (as intakeOrder).
  @override
  Future<WorkOrderRecord> setPipeline(int id, StagePipeline pipeline) async {
    final updated = await _remote.setPipeline(id, pipeline);
    _reader.wrote(_table);
    return updated;
  }

  // The item is named and filed by the server, which answers whether it was
  // saved before: it needs the server (as intakeOrder).
  @override
  Future<SavedItem> saveAsItem(int id, {required String name}) async {
    final saved = await _remote.saveAsItem(id, name: name);
    _reader.wrote(_table);
    _reader.wrote('local_items');
    return saved;
  }

  @override
  Future<WorkOrderRecord> recordProgress(
    int id, {
    int? machineId,
    int? completedDelta,
    int? scrapDelta,
    int? completedQty,
    int? scrapQty,
    WorkOrderStatus? status,
    String note = '',
    String? nodeKey,
  }) async {
    final engine = _outbox();
    try {
      final updated = await _remote.recordProgress(
        id,
        machineId: machineId,
        completedDelta: completedDelta,
        scrapDelta: scrapDelta,
        completedQty: completedQty,
        scrapQty: scrapQty,
        status: status,
        note: note,
        nodeKey: nodeKey,
      );
      _reader.wrote(_table);
      return updated;
    } catch (error) {
      // Where a job kept as lots has its pieces is the server's to say.
      if (engine == null || nodeKey != null || !_isUnreachable(error)) rethrow;
    }

    final updated = (await _known(id)).withProgress(
      machineId: machineId,
      completedDelta: completedDelta,
      scrapDelta: scrapDelta,
      completedQty: completedQty,
      scrapQty: scrapQty,
      status: status,
      updatedAt: _clock().toUtc().toIso8601String(),
    );
    await engine.record(
      operationType: 'work_orders.progress',
      method: 'PATCH',
      endpoint: '/api/work-orders/$id/progress',
      body: <String, dynamic>{
        'machineId': ?machineId,
        'completedDelta': ?completedDelta,
        'scrapDelta': ?scrapDelta,
        'completedQty': ?completedQty,
        'scrapQty': ?scrapQty,
        if (status != null) 'status': status.apiValue,
        if (note.trim().isNotEmpty) 'note': note.trim(),
      },
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: id,
        row: updated.toJson(),
        label:
            '${updated.woNo}: ${updated.completedQty}/${updated.targetQty} pcs',
      ),
    );
    return updated;
  }

  @override
  Future<WorkOrderDispatchResult> dispatchWorkOrder(
    int id, {
    int? quantity,
    String notes = '',
  }) async {
    final res = await _remote.dispatchWorkOrder(id, quantity: quantity, notes: notes);
    _reader.wrote(_table);
    _reader.wrote('local_delivery_challans');
    return res;
  }

  @override
  Future<void> deleteWorkOrder(int id) async {
    await _remote.deleteWorkOrder(id);
    _reader.wrote(_table);
  }
}

/// Every piece not made yet on one machine, or on none when [machineId] is
/// null: what the older whole-job assignment means, as the server does it.
WorkOrderRecord _onOneMachine(
  WorkOrderRecord job,
  int? machineId,
  String machineName,
  String stamp,
) {
  if (machineId != null && job.machines.length > 1) {
    throw StateError(
      '${job.itemName} is shared between '
      '${job.machines.map((m) => m.machineName).join(' and ')}. Change the '
      'pieces on each machine.',
    );
  }
  var next = job;
  for (final one in job.machines) {
    if (one.machineId == machineId) continue;
    next = next.withMachinePieces(
      one.machineId,
      machineName: one.machineName,
      quantity: one.completedQty,
      updatedAt: stamp,
    );
  }
  if (machineId == null) return next.copyWith(updatedAt: stamp);
  final holds = next.heldBy(machineId)?.quantity ?? 0;
  return next.withMachinePieces(
    machineId,
    machineName: machineName,
    quantity: holds + next.leftToHandOut,
    updatedAt: stamp,
  );
}

int? _int(Object? raw) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  if (raw is String && raw.trim().isNotEmpty) return int.tryParse(raw.trim());
  return null;
}
