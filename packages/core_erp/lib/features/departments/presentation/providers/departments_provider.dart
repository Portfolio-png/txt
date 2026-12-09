import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/services/socket_service.dart';

import '../../domain/department_definition.dart';
import '../../domain/employee_definition.dart';
import '../../data/repositories/departments_repository.dart';

class DepartmentsProvider extends ChangeNotifier {
  /// Follows changes made anywhere (owner, 2026-12-08: "keep it realtime
  /// sync"): a department or employee added, edited, moved or removed in
  /// another window or on another computer re-reads both lists, quietly.
  /// [replicaChanges] is the replica's "these local tables just changed"
  /// (ReplicaSession.changedTables): it fires once the local copy of the
  /// departments holds the change, which the socket event can beat.
  DepartmentsProvider({
    required DepartmentsRepository repository,
    Stream<Set<String>>? replicaChanges,
    bool followServer = true,
  }) : _repository = repository,
       _followServer = followServer {
    if (followServer) {
      SocketService.instance.on(kDepartmentsEvent, _onRemoteChange);
      SocketService.instance.on(kEmployeesEvent, _onRemoteChange);
    }
    _replicaSub = replicaChanges?.listen((tables) {
      if (tables.contains(kDepartmentsReplicaTable) ||
          tables.contains(kEmployeesReplicaTable)) {
        _onRemoteChange(null);
      }
    });
  }

  static const String kDepartmentsEvent = 'departments_changed';
  static const String kEmployeesEvent = 'employees_changed';
  static const String kDepartmentsReplicaTable = 'local_departments';
  static const String kEmployeesReplicaTable = 'local_employees';

  final bool _followServer;
  StreamSubscription<Set<String>>? _replicaSub;
  bool _disposed = false;
  bool _loadedOnce = false;
  Future<void>? _remoteRefresh;
  bool _remoteDirty = false;

  /// One quiet re-read at a time; changes arriving during it cost one more,
  /// not one each. Nothing to follow until the screen has loaded once.
  void _onRemoteChange(dynamic _) {
    if (_disposed || !_loadedOnce) return;
    if (_remoteRefresh != null) {
      _remoteDirty = true;
      return;
    }
    _remoteRefresh = _reload(quiet: true).whenComplete(() {
      _remoteRefresh = null;
      if (_remoteDirty && !_disposed) {
        _remoteDirty = false;
        _onRemoteChange(null);
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    if (_followServer) {
      SocketService.instance.off(kDepartmentsEvent, _onRemoteChange);
      SocketService.instance.off(kEmployeesEvent, _onRemoteChange);
    }
    _replicaSub?.cancel();
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  final DepartmentsRepository _repository;

  bool _isLoading = false;
  bool get isLoading => _isLoading;

  bool _isSaving = false;
  bool get isSaving => _isSaving;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  List<DepartmentDefinition> _departments = [];
  List<DepartmentDefinition> get departments => _departments;

  List<EmployeeDefinition> _employees = [];
  List<EmployeeDefinition> get employees => _employees;

  String _searchQuery = '';
  String get searchQuery => _searchQuery;

  String _employmentFilter = 'all';
  String get employmentFilter => _employmentFilter;

  DepartmentDefinition? _selectedDepartment;
  DepartmentDefinition? get selectedDepartment => _selectedDepartment;

  bool _unassignedSelected = false;
  bool get unassignedSelected => _unassignedSelected;

  bool _separatedSelected = false;

  /// The Separated card is selected: people who have a leaving date.
  bool get separatedSelected => _separatedSelected;

  /// Someone with a leaving date has left (or is leaving): they move out of
  /// their department and into Separated. A view of the date, nothing stored.
  static bool isSeparated(EmployeeDefinition e) =>
      e.extras.leavingDate.trim().isNotEmpty;

  /// The employee produced by the most recent create/update. Lets the editor's
  /// avatar → account flow grab the freshly-saved record (and its new id)
  /// without re-querying after a create.
  EmployeeDefinition? _lastUpsertedEmployee;
  EmployeeDefinition? get lastUpsertedEmployee => _lastUpsertedEmployee;

  EmployeeDefinition? employeeById(int id) {
    for (final e in _employees) {
      if (e.id == id) return e;
    }
    return null;
  }

  Future<void> load() => _reload(quiet: false);

  /// [quiet]: a change made elsewhere — no spinner, and a failed re-read
  /// keeps what is on screen rather than putting up an error.
  Future<void> _reload({required bool quiet}) async {
    if (!quiet) {
      _setLoading(true);
      _clearError();
    }
    try {
      final futures = await Future.wait([
        _repository.getDepartments(),
        _repository.getEmployees(),
      ]);
      if (_disposed) return;
      // Copies: a list straight off the replica was fixed-length, and a
      // create adds to these (a new department showed an error, then
      // appeared on the next visit).
      _departments = List<DepartmentDefinition>.of(
        futures[0] as List<DepartmentDefinition>,
      );
      _employees = List<EmployeeDefinition>.of(
        futures[1] as List<EmployeeDefinition>,
      );
      _loadedOnce = true;
      _sortLists();
      final selected = _selectedDepartment;
      if (selected != null) {
        // The fresh copy, or none if it was deleted elsewhere.
        _selectedDepartment = _departments
            .where((d) => d.id == selected.id)
            .firstOrNull;
      }
    } catch (e) {
      if (!quiet) _setError(e.toString());
    } finally {
      if (!quiet) _setLoading(false);
    }
  }

  void selectDepartment(DepartmentDefinition? dept) {
    _selectedDepartment = dept;
    _unassignedSelected = false;
    _separatedSelected = false;
    notifyListeners();
  }

  void selectUnassigned() {
    _selectedDepartment = null;
    _unassignedSelected = true;
    _separatedSelected = false;
    notifyListeners();
  }

  void selectSeparated() {
    _selectedDepartment = null;
    _unassignedSelected = false;
    _separatedSelected = true;
    notifyListeners();
  }

  void setSearchQuery(String query) {
    _searchQuery = query.toLowerCase();
    notifyListeners();
  }

  void setEmploymentFilter(String value) {
    _employmentFilter = value;
    notifyListeners();
  }

  List<DepartmentDefinition> get filteredDepartments {
    final ordered = orderedDepartments;
    if (_searchQuery.isEmpty) return ordered;
    return ordered
        .where((d) => d.name.toLowerCase().contains(_searchQuery))
        .toList();
  }

  // --- Your order for the departments column ---------------------------------
  // A view, not data: kept per user on this computer, as the sidebar's
  // Rearrange keeps its buttons. The server's list (by name) is untouched.

  /// Department ids in the order someone dragged them into; null = by name.
  List<int>? _departmentOrder;
  String? _departmentOrderKey;

  bool get hasCustomDepartmentOrder => _departmentOrder != null;

  /// Every department in the kept order. One the order does not name (made
  /// since) goes at the bottom, by name.
  List<DepartmentDefinition> get orderedDepartments {
    final order = _departmentOrder;
    if (order == null) return _departments;
    final byId = {for (final d in _departments) d.id: d};
    return [
      for (final id in order)
        if (byId[id] case final d?) d,
      for (final d in _departments)
        if (!order.contains(d.id)) d,
    ];
  }

  /// Reads [who]'s kept order (e.g. `u12`). Call once the screen knows who
  /// is signed in.
  Future<void> loadDepartmentOrder(String who) async {
    final key = 'departments_order.$who';
    if (key == _departmentOrderKey) return;
    _departmentOrderKey = key;
    try {
      final prefs = await SharedPreferences.getInstance();
      final kept = prefs.getStringList(key);
      _departmentOrder = kept == null
          ? null
          : [
              for (final raw in kept)
                if (int.tryParse(raw) case final id?) id,
            ];
      notifyListeners();
    } catch (_) {
      // Nothing kept: by name.
    }
  }

  /// [movedId] dropped on [ontoId]: it takes that place. Moving down lands
  /// after the one dropped on; up, before it (as the sidebar does).
  void moveDepartment(int movedId, int ontoId) {
    if (movedId == ontoId) return;
    final ids = [for (final d in orderedDepartments) d.id];
    final from = ids.indexOf(movedId);
    final to = ids.indexOf(ontoId);
    if (from < 0 || to < 0) return;
    ids.remove(movedId);
    final at = ids.indexOf(ontoId);
    ids.insert(from < to ? at + 1 : at, movedId);
    _departmentOrder = ids;
    notifyListeners();
    _saveDepartmentOrder();
  }

  /// Back to by name.
  void resetDepartmentOrder() {
    _departmentOrder = null;
    notifyListeners();
    _saveDepartmentOrder();
  }

  Future<void> _saveDepartmentOrder() async {
    final key = _departmentOrderKey;
    if (key == null) return; // Nobody known: kept for this session only.
    try {
      final prefs = await SharedPreferences.getInstance();
      final order = _departmentOrder;
      if (order == null) {
        await prefs.remove(key);
      } else {
        await prefs.setStringList(key, [for (final id in order) '$id']);
      }
    } catch (_) {
      // Kept for this session only.
    }
  }

  List<EmployeeDefinition> get unassignedEmployees =>
      employeesForDepartment(null);

  /// People still working here: everyone without a leaving date.
  List<EmployeeDefinition> get activeEmployees => [
    for (final e in _employees)
      if (!isSeparated(e)) e,
  ];

  /// People with a leaving date, whatever department they were in,
  /// through the same type and search filters as a department.
  List<EmployeeDefinition> get separatedEmployees =>
      _filtered(_employees.where(isSeparated).toList());

  /// The people working in [departmentId] (null = no department). Anyone with
  /// a leaving date is under Separated instead.
  List<EmployeeDefinition> employeesForDepartment(int? departmentId) =>
      _filtered(
        _employees
            .where((e) => e.departmentId == departmentId && !isSeparated(e))
            .toList(),
      );

  List<EmployeeDefinition> _filtered(List<EmployeeDefinition> emps) {
    if (_employmentFilter != 'all') {
      emps = emps.where((e) => e.employmentType == _employmentFilter).toList();
    }
    if (_searchQuery.isNotEmpty) {
      emps = emps
          .where(
            (e) =>
                e.name.toLowerCase().contains(_searchQuery) ||
                e.role.toLowerCase().contains(_searchQuery) ||
                e.barcodeId.toLowerCase().contains(_searchQuery),
          )
          .toList();
    }
    return emps;
  }

  DepartmentDefinition? _lastCreatedDepartment;

  /// The department the last successful [createDepartment] made.
  DepartmentDefinition? get lastCreatedDepartment => _lastCreatedDepartment;

  Future<bool> createDepartment(
    String name,
    String description,
    String photoUrl,
  ) async {
    _setSaving(true);
    _clearError();
    try {
      final dept = await _repository.createDepartment(
        name,
        description,
        photoUrl,
      );
      _departments.add(dept);
      _lastCreatedDepartment = dept;
      _sortLists();
      return true;
    } catch (e) {
      _setError(e.toString());
      return false;
    } finally {
      _setSaving(false);
    }
  }

  Future<bool> updateDepartment(
    int id,
    String name,
    String description,
    String photoUrl,
  ) async {
    _setSaving(true);
    _clearError();
    try {
      final dept = await _repository.updateDepartment(
        id,
        name,
        description,
        photoUrl,
      );
      final index = _departments.indexWhere((d) => d.id == id);
      if (index >= 0) {
        _departments[index] = dept;
        if (_selectedDepartment?.id == id) {
          _selectedDepartment = dept;
        }
        notifyListeners();
      }
      return true;
    } catch (e) {
      _setError(e.toString());
      return false;
    } finally {
      _setSaving(false);
    }
  }

  Future<bool> deleteDepartment(int id) async {
    _setSaving(true);
    _clearError();
    try {
      await _repository.deleteDepartment(id);
      _departments.removeWhere((d) => d.id == id);
      if (_selectedDepartment?.id == id) {
        _selectedDepartment = null;
      }
      notifyListeners();
      return true;
    } catch (e) {
      _setError(e.toString());
      return false;
    } finally {
      _setSaving(false);
    }
  }

  Future<bool> createEmployee(
    int? departmentId,
    String name,
    String role,
    String phone,
    String aadharNumber,
    String aadharPhotoUrl,
    String panNumber,
    String panPhotoUrl,
    String address,
    String employeePhotoUrl,
    String employmentType,
    String barcodeId, {
    String email = '',
    String dateOfBirth = '',
    EmployeeAddress? addressParts,
    EmployeeExtras? extras,
  }) async {
    _setSaving(true);
    _clearError();
    try {
      final emp = await _repository.createEmployee(
        departmentId,
        name,
        role,
        phone,
        aadharNumber,
        aadharPhotoUrl,
        panNumber,
        panPhotoUrl,
        address,
        employeePhotoUrl,
        employmentType,
        barcodeId,
        email: email,
        dateOfBirth: dateOfBirth,
        addressParts: addressParts,
        extras: extras,
      );
      _employees.add(emp);
      _lastUpsertedEmployee = emp;
      _sortLists();
      return true;
    } catch (e) {
      _setError(e.toString());
      return false;
    } finally {
      _setSaving(false);
    }
  }

  Future<bool> updateEmployee(
    int id,
    int? departmentId,
    String name,
    String role,
    String phone,
    String aadharNumber,
    String aadharPhotoUrl,
    String panNumber,
    String panPhotoUrl,
    String address,
    String employeePhotoUrl,
    String employmentType,
    String barcodeId, {
    String? email,
    String? dateOfBirth,
    EmployeeAddress? addressParts,
    EmployeeExtras? extras,
  }) async {
    _setSaving(true);
    _clearError();
    try {
      final emp = await _repository.updateEmployee(
        id,
        departmentId,
        name,
        role,
        phone,
        aadharNumber,
        aadharPhotoUrl,
        panNumber,
        panPhotoUrl,
        address,
        employeePhotoUrl,
        employmentType,
        barcodeId,
        email: email,
        dateOfBirth: dateOfBirth,
        addressParts: addressParts,
        extras: extras,
      );
      _lastUpsertedEmployee = emp;
      final index = _employees.indexWhere((e) => e.id == id);
      if (index >= 0) {
        _employees[index] = emp;
        notifyListeners();
      }
      return true;
    } catch (e) {
      _setError(e.toString());
      return false;
    } finally {
      _setSaving(false);
    }
  }

  Future<bool> deleteEmployee(int id) async {
    _setSaving(true);
    _clearError();
    try {
      await _repository.deleteEmployee(id);
      _employees.removeWhere((e) => e.id == id);
      notifyListeners();
      return true;
    } catch (e) {
      _setError(e.toString());
      return false;
    } finally {
      _setSaving(false);
    }
  }

  void _replaceEmployee(EmployeeDefinition emp) {
    final index = _employees.indexWhere((e) => e.id == emp.id);
    if (index >= 0) {
      _employees[index] = emp;
      notifyListeners();
    }
  }

  /// Assigns an existing employee to [departmentId] (or unassigns when null)
  /// without creating a duplicate record.
  Future<bool> assignEmployeeDepartment(
    int employeeId,
    int? departmentId,
  ) async {
    _setSaving(true);
    _clearError();
    try {
      final emp = await _repository.assignEmployeeDepartment(
        employeeId,
        departmentId,
      );
      _lastUpsertedEmployee = emp;
      _replaceEmployee(emp);
      return true;
    } catch (e) {
      _setError(e.toString());
      return false;
    } finally {
      _setSaving(false);
    }
  }

  /// Create + link a new login/profile account for an in-house employee.
  Future<bool> createEmployeeLogin(
    int employeeId, {
    required String email,
    required String password,
    String role = 'user',
  }) async {
    _setSaving(true);
    _clearError();
    try {
      _replaceEmployee(
        await _repository.createEmployeeLogin(
          employeeId,
          email: email,
          password: password,
          role: role,
        ),
      );
      return true;
    } catch (e) {
      _setError(e.toString());
      return false;
    } finally {
      _setSaving(false);
    }
  }

  /// Link an in-house employee to an existing login account.
  Future<bool> linkEmployeeLogin(int employeeId, int userId) async {
    _setSaving(true);
    _clearError();
    try {
      _replaceEmployee(await _repository.linkEmployeeLogin(employeeId, userId));
      return true;
    } catch (e) {
      _setError(e.toString());
      return false;
    } finally {
      _setSaving(false);
    }
  }

  /// Unlink an employee from its login (the account is kept).
  Future<bool> unlinkEmployeeLogin(int employeeId) async {
    _setSaving(true);
    _clearError();
    try {
      _replaceEmployee(await _repository.unlinkEmployeeLogin(employeeId));
      return true;
    } catch (e) {
      _setError(e.toString());
      return false;
    } finally {
      _setSaving(false);
    }
  }

  void _sortLists() {
    _departments.sort((a, b) => a.name.compareTo(b.name));
    _employees.sort((a, b) => a.name.compareTo(b.name));
    notifyListeners();
  }

  void _setLoading(bool value) {
    _isLoading = value;
    notifyListeners();
  }

  void _setSaving(bool value) {
    _isSaving = value;
    notifyListeners();
  }

  void _setError(String? value) {
    _errorMessage = value;
    notifyListeners();
  }

  void _clearError() => _setError(null);
}
