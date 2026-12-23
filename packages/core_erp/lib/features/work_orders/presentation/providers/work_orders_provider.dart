import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/sync/replica_session.dart';
import '../../../process_routes/domain/stage_pipeline.dart';
import '../../data/work_order_repository.dart';
import '../../domain/work_order_models.dart';

class WorkOrdersProvider extends ChangeNotifier {
  WorkOrdersProvider({required WorkOrderRepository repository})
    : _repository = repository {
    _deltaSubscription = ReplicaSession.instance.changedTables.listen((tables) {
      if (tables.contains('work_orders') || tables.contains('orders')) {
        unawaited(loadWorkOrders());
      }
    });
    _replacedSubscription = ReplicaSession.instance.workspaceReplaced.listen((_) {
      unawaited(loadWorkOrders());
    });
  }

  final WorkOrderRepository _repository;
  StreamSubscription<Set<String>>? _deltaSubscription;
  StreamSubscription<void>? _replacedSubscription;

  List<WorkOrderRecord> _workOrders = <WorkOrderRecord>[];
  bool _isLoading = false;
  bool _isSaving = false;
  bool _hasLoaded = false;
  String? _errorMessage;

  List<WorkOrderRecord> get workOrders => List<WorkOrderRecord>.unmodifiable(_workOrders);
  bool get isLoading => _isLoading;
  bool get isSaving => _isSaving;
  bool get hasLoaded => _hasLoaded;
  String? get errorMessage => _errorMessage;

  String _searchQuery = '';

  /// What Production is searched for: typed in the app's top bar.
  String get searchQuery => _searchQuery;

  void setSearchQuery(String value) {
    if (value == _searchQuery) return;
    _searchQuery = value;
    notifyListeners();
  }

  String? _orderToOpen;

  /// Production is about to be opened from the order [orderNo]: it starts on
  /// that order alone.
  void openOnOrder(String orderNo) {
    _orderToOpen = orderNo.trim().isEmpty ? null : orderNo;
    // Left over, it could hide the very order asked for.
    _searchQuery = '';
  }

  /// The order Production was opened from, once; null when it was not.
  String? takeOrderToOpen() {
    final orderNo = _orderToOpen;
    _orderToOpen = null;
    return orderNo;
  }

  Future<void> loadWorkOrders({
    String status = '',
    int? machineId,
    String search = '',
  }) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      _workOrders = await _repository.listWorkOrders(
        status: status,
        machineId: machineId,
        search: search,
      );
      _hasLoaded = true;
    } catch (error) {
      _errorMessage = '$error';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Takes an order in from a customer's file. Null when it was refused or
  /// the server could not be reached; [errorMessage] says which.
  Future<WorkOrderRecord?> intakeOrder(WorkOrderIntake intake) async {
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final created = await _repository.intakeOrder(intake);
      _workOrders = <WorkOrderRecord>[
        created,
        ..._workOrders.where((w) => w.id != created.id),
      ];
      // An order of several parts made a job for each; the answer names the
      // first, so the list is read again for the rest.
      if (intake.parts.length > 1) unawaited(loadWorkOrders());
      return created;
    } catch (error) {
      _errorMessage = _said(error);
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  // The files of an order and the sections they are in. Read and changed by
  // the window that shows them, which says itself what went wrong.
  Future<List<OrderFileSection>> fileSections() => _repository.fileSections();

  Future<OrderFileSection> createFileSection(String name) =>
      _repository.createFileSection(name);

  Future<OrderFileSection> renameFileSection(int id, String name) =>
      _repository.renameFileSection(id, name);

  Future<void> deleteFileSection(int id) => _repository.deleteFileSection(id);

  Future<String> renameOrderFile(int id, String name) =>
      _repository.renameOrderFile(id, name);

  Future<List<OrderBench>> benches() => _repository.benches();

  Future<OrderBench> createBench(String name) => _repository.createBench(name);

  Future<void> deleteBench(int id) => _repository.deleteBench(id);

  Future<List<OrderFileRecord>> orderFiles(String orderNo) =>
      _repository.orderFiles(orderNo);

  Future<List<OrderFileRecord>> addOrderFiles(
    String orderNo,
    List<OrderFileRecord> files,
  ) => _repository.addOrderFiles(orderNo, files);

  Future<WorkOrderRecord?> updateDetails(
    int id, {
    String? programFileKey,
    String? programFileName,
    String? cadFileKey,
    String? cadFileName,
    String? poNumber,
    String? poDate,
  }) => _change(
    () => _repository.updateDetails(
      id,
      programFileKey: programFileKey,
      programFileName: programFileName,
      cadFileKey: cadFileKey,
      cadFileName: cadFileName,
      poNumber: poNumber,
      poDate: poDate,
    ),
  );

  /// An error as a sentence: a refusal's own words, or that the server could
  /// not be reached.
  static String _said(Object error) {
    if (error is StateError) return error.message;
    return 'The server could not be reached. Check the connection and try '
        'again.';
  }

  Future<WorkOrderRecord?> assignMachine(
    int id, {
    int? machineId,
    String machineName = '',
  }) => _change(
    () => _repository.assignMachine(
      id,
      machineId: machineId,
      machineName: machineName,
    ),
  );

  /// Gives a machine [quantity] pieces of a job: how many it holds after
  /// this. Null when refused; [errorMessage] says why.
  Future<WorkOrderRecord?> setMachinePieces(
    int id, {
    required int machineId,
    required String machineName,
    required int quantity,
    String? nodeKey,
  }) => _change(
    () => _repository.setMachinePieces(
      id,
      machineId: machineId,
      machineName: machineName,
      quantity: quantity,
      nodeKey: nodeKey,
    ),
  );

  /// One job as the server has it now, with what happened to it (its log).
  /// Null when it is not there or cannot be read.
  Future<WorkOrderRecord?> fetchWithLog(int id) async {
    try {
      final repository = _repository;
      // The local copy keeps no log: the server is asked.
      return await (repository is LocalFirstWorkOrderRepository
              ? repository.remote
              : repository)
          .getWorkOrder(id);
    } catch (_) {
      return null;
    }
  }

  /// Moves a job's pieces on the floor (doc 21 P4). Null when refused;
  /// [errorMessage] says why.
  Future<WorkOrderRecord?> moveLots(int id, LotAction action) =>
      _change(() => _repository.moveLots(id, action));

  /// Puts a job at stage [seq] of its pipeline; one past the last finishes
  /// it. Null when refused; [errorMessage] says why.
  Future<WorkOrderRecord?> moveToStage(int id, int seq) =>
      _change(() => _repository.moveToStage(id, seq));

  /// Gives a job [pipeline]. Null when refused; [errorMessage] says why.
  Future<WorkOrderRecord?> setPipeline(int id, StagePipeline pipeline) =>
      _change(() => _repository.setPipeline(id, pipeline));

  /// Says which stages of its pipeline a job does without. Null when refused;
  /// [errorMessage] says why.
  Future<WorkOrderRecord?> skipStages(int id, Set<int> stageIds) =>
      _change(() => _repository.skipStages(id, stageIds));

  /// Saves the part a job makes as an item in the Items master. Null when
  /// refused; [errorMessage] says why.
  Future<SavedItem?> saveAsItem(int id, {required String name}) async {
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      return await _repository.saveAsItem(id, name: name);
    } catch (error) {
      _errorMessage = _said(error);
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  /// One write to one job: the answer takes its place in the list.
  Future<WorkOrderRecord?> _change(
    Future<WorkOrderRecord> Function() write,
  ) async {
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final updated = await write();
      _workOrders = _workOrders
          .map((w) => w.id == updated.id ? updated : w)
          .toList(growable: false);
      return updated;
    } catch (error) {
      _errorMessage = _said(error);
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  Future<WorkOrderRecord?> recordProgress(
    int id, {
    int? machineId,
    int? completedDelta,
    int? scrapDelta,
    int? completedQty,
    int? scrapQty,
    WorkOrderStatus? status,
    String note = '',
    String? nodeKey,
  }) => _change(
    () => _repository.recordProgress(
      id,
      machineId: machineId,
      completedDelta: completedDelta,
      scrapDelta: scrapDelta,
      completedQty: completedQty,
      scrapQty: scrapQty,
      status: status,
      note: note,
      nodeKey: nodeKey,
    ),
  );

  /// Records scrap weighed for a job, now. Null when refused; [errorMessage]
  /// says why.
  Future<WorkOrderRecord?> addScrap(
    int id, {
    required int weightMg,
    JobStage? stage,
    int? machineId,
    String machineName = '',
  }) => _change(
    () => _repository.addScrap(
      id,
      ScrapEntry(
        id: 0,
        weightMg: weightMg,
        stageId: stage?.stageId,
        stageName: stage?.name ?? '',
        machineId: machineId,
        machineName: machineName,
        occurredAt: DateTime.now().toUtc().toIso8601String(),
      ),
    ),
  );

  Future<WorkOrderRecord?> takeBackScrap(int id, int scrapId) =>
      _change(() => _repository.takeBackScrap(id, scrapId));

  Future<WorkOrderDispatchResult?> dispatchWorkOrder(
    int id, {
    int? quantity,
    String notes = '',
  }) async {
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final res = await _repository.dispatchWorkOrder(
        id,
        quantity: quantity,
        notes: notes,
      );
      _workOrders = _workOrders
          .map((w) => w.id == res.workOrder.id ? res.workOrder : w)
          .toList(growable: false);
      return res;
    } catch (error) {
      _errorMessage = _said(error);
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _deltaSubscription?.cancel();
    _replacedSubscription?.cancel();
    super.dispose();
  }
}
