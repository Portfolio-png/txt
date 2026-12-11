import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/sync/replica_session.dart';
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

  Future<WorkOrderRecord?> updateDetails(
    int id, {
    String? programFileKey,
    String? programFileName,
    String? poNumber,
    String? poDate,
  }) async {
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final updated = await _repository.updateDetails(
        id,
        programFileKey: programFileKey,
        programFileName: programFileName,
        poNumber: poNumber,
        poDate: poDate,
      );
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
  }) async {
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final updated = await _repository.assignMachine(
        id,
        machineId: machineId,
        machineName: machineName,
      );
      _workOrders = _workOrders
          .map((w) => w.id == updated.id ? updated : w)
          .toList(growable: false);
      return updated;
    } catch (error) {
      _errorMessage = '$error';
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  Future<WorkOrderRecord?> recordProgress(
    int id, {
    int? completedDelta,
    int? scrapDelta,
    int? completedQty,
    int? scrapQty,
    WorkOrderStatus? status,
    String note = '',
  }) async {
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final updated = await _repository.recordProgress(
        id,
        completedDelta: completedDelta,
        scrapDelta: scrapDelta,
        completedQty: completedQty,
        scrapQty: scrapQty,
        status: status,
        note: note,
      );
      _workOrders = _workOrders
          .map((w) => w.id == updated.id ? updated : w)
          .toList(growable: false);
      return updated;
    } catch (error) {
      _errorMessage = '$error';
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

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
      _errorMessage = '$error';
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
