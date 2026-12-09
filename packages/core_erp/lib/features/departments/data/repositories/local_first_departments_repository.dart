import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../../core/sync/generic_upload_step.dart';
import '../../../../core/sync/outbox.dart';
import '../../../../core/sync/outbox_session.dart';
import '../../../../core/sync/queued_save.dart';
import '../../../../core/sync/replica_reader.dart';
import '../../domain/department_definition.dart';
import '../../domain/employee_definition.dart';
import 'departments_repository.dart';

/// WorkForce from this computer (Docs/architecture/18-local-first-writes.md,
/// Phase 2): departments and people are read from the local replica, and
/// every save — a department made, renamed or removed; a person added,
/// edited, moved or removed — finishes here and goes out by the queue. The
/// server's own checks that the copy can answer are made here at once; the
/// rest come back red in the Action Center's Not saved tab.
///
/// A subclass rather than a decorator: [DepartmentsRepository] is a concrete
/// class with no interface. Without a queue (demo mode, signed out) every
/// call goes to the network as it always did. A login (create, link,
/// unlink) is an account on the server, so it still goes straight there.
///
/// The server lists live records only (`WHERE is_archived = 0 ORDER BY name
/// ASC`), so the replica holds exactly those, in the same order.
class LocalFirstDepartmentsRepository extends DepartmentsRepository {
  LocalFirstDepartmentsRepository({
    super.client,
    super.baseUrl,
    super.useMockResponses,
    required Future<Database?> Function() replica,
    required bool Function() isHydrated,
    OutboxSyncEngine? Function()? outbox,
    ReplicaReader? reader,
    DateTime Function()? clock,
  }) : _reader =
           reader ?? ReplicaReader(replica: replica, isHydrated: isHydrated),
       _outbox = outbox ?? (() => OutboxSession.instance.engine),
       _clock = clock ?? DateTime.now;

  final ReplicaReader _reader;
  final OutboxSyncEngine? Function() _outbox;
  final DateTime Function() _clock;

  static const String _departments = 'local_departments';
  static const String _employees = 'local_employees';

  /// The queue, unless this is the demo store.
  OutboxSyncEngine? get _queue => useMockResponses ? null : _outbox();

  String get _now => _clock().toUtc().toIso8601String();

  // --- departments -----------------------------------------------------------

  @override
  Future<List<DepartmentDefinition>> getDepartments() async {
    final local = await _reader.readAll<DepartmentDefinition>(
      _departments,
      orderBy: 'name ASC',
      fromJson: DepartmentDefinition.fromJson,
    );
    return local ?? super.getDepartments();
  }

  @override
  Future<DepartmentDefinition> createDepartment(
    String name,
    String description,
    String photoUrl,
  ) async {
    final engine = _queue;
    if (engine == null) {
      return _wrote(_departments, super.createDepartment(name, description, photoUrl));
    }
    final trimmed = _named(name);
    final body = <String, dynamic>{
      'name': trimmed,
      'description': description,
      'photoUrl': photoUrl,
    };
    final saved = await QueuedSave(engine).save(
      table: _departments,
      operationType: 'departments.create',
      method: 'POST',
      endpoint: '/api/departments',
      body: body,
      row: (_) => <String, dynamic>{
        ...body,
        'isArchived': false,
        'createdAt': _now,
        'updatedAt': _now,
      },
      label: 'Department $trimmed',
    );
    return DepartmentDefinition.fromJson(saved.row);
  }

  @override
  Future<DepartmentDefinition> updateDepartment(
    int id,
    String name,
    String description,
    String photoUrl,
  ) async {
    final engine = _queue;
    final stored = engine == null ? null : await _stored(_departments, id);
    if (engine == null || stored == null) {
      GenericUploadStep.refuseWaitingFiles([photoUrl]);
      _refuseMadeHere([id]);
      return _wrote(
        _departments,
        super.updateDepartment(id, name, description, photoUrl),
      );
    }
    final trimmed = _named(name);
    final body = <String, dynamic>{
      'name': trimmed,
      'description': description,
      'photoUrl': photoUrl,
    };
    final q = QueuedSave(engine);
    final saved = await q.save(
      table: _departments,
      operationType: 'departments.update',
      method: 'PATCH',
      endpoint: '/api/departments/${await q.ref(id)}',
      body: body,
      id: id,
      row: (_) => <String, dynamic>{...stored, ...body, 'updatedAt': _now},
      label: 'Department $trimmed',
    );
    return DepartmentDefinition.fromJson(saved.row);
  }

  /// The server takes the department's people with it (to the trash).
  @override
  Future<void> deleteDepartment(int id) async {
    final engine = _queue;
    if (engine == null) return _wrote(_departments, super.deleteDepartment(id));
    final stored = await _stored(_departments, id);
    await _remove(
      engine,
      table: _departments,
      id: id,
      operationType: 'departments.delete',
      path: (ref) => '/api/departments/$ref',
      label: 'Removed department ${stored?['name'] ?? ''}'.trim(),
    );
  }

  // --- people ----------------------------------------------------------------

  @override
  Future<List<EmployeeDefinition>> getEmployees() async {
    final local = await _reader.readAll<EmployeeDefinition>(
      _employees,
      orderBy: 'name ASC',
      fromJson: EmployeeDefinition.fromJson,
    );
    return local ?? super.getEmployees();
  }

  @override
  Future<EmployeeDefinition> createEmployee(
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
    final engine = _queue;
    if (engine == null) {
      return _wrote(
        _employees,
        super.createEmployee(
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
        ),
      );
    }
    final trimmed = _named(name);
    _checkDates(extras);
    final q = QueuedSave(engine);
    final body = DepartmentsRepository.employeeBody(
      departmentId: departmentId,
      name: trimmed,
      role: role,
      phone: phone,
      aadharNumber: aadharNumber,
      aadharPhotoUrl: aadharPhotoUrl,
      panNumber: panNumber,
      panPhotoUrl: panPhotoUrl,
      address: address,
      employeePhotoUrl: employeePhotoUrl,
      employmentType: employmentType,
      barcodeId: barcodeId,
      email: email,
      dateOfBirth: dateOfBirth,
      addressParts: addressParts,
      extras: extras,
    );
    final shownDepartment = await q.keyOf(departmentId);
    final saved = await q.save(
      table: _employees,
      operationType: 'employees.create',
      method: 'POST',
      endpoint: '/api/employees',
      body: {...body, 'departmentId': await q.ref(departmentId)},
      row: (_) => <String, dynamic>{
        ..._shown(body, addressParts, extras),
        'departmentId': shownDepartment,
        'status': 'active',
        'isArchived': false,
        'userId': null,
        'login': null,
        'createdAt': _now,
        'updatedAt': _now,
      },
      label: 'Person $trimmed',
    );
    return EmployeeDefinition.fromJson(saved.row);
  }

  @override
  Future<EmployeeDefinition> updateEmployee(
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
    final engine = _queue;
    final stored = engine == null ? null : await _stored(_employees, id);
    if (engine == null || stored == null) {
      GenericUploadStep.refuseWaitingFiles([
        aadharPhotoUrl,
        panPhotoUrl,
        employeePhotoUrl,
      ]);
      _refuseMadeHere([id, departmentId]);
      return _wrote(
        _employees,
        super.updateEmployee(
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
        ),
      );
    }
    final trimmed = _named(name);
    _checkDates(extras);
    final q = QueuedSave(engine);
    final body = DepartmentsRepository.employeeBody(
      departmentId: departmentId,
      name: trimmed,
      role: role,
      phone: phone,
      aadharNumber: aadharNumber,
      aadharPhotoUrl: aadharPhotoUrl,
      panNumber: panNumber,
      panPhotoUrl: panPhotoUrl,
      address: address,
      employeePhotoUrl: employeePhotoUrl,
      employmentType: employmentType,
      barcodeId: barcodeId,
      email: email,
      dateOfBirth: dateOfBirth,
      addressParts: addressParts,
      extras: extras,
    );
    final shownDepartment = await q.keyOf(departmentId);
    final saved = await q.save(
      table: _employees,
      operationType: 'employees.update',
      method: 'PATCH',
      endpoint: '/api/employees/${await q.ref(id)}',
      body: {...body, 'departmentId': await q.ref(departmentId)},
      id: id,
      row: (_) => <String, dynamic>{
        ...stored,
        ..._shown(body, addressParts, extras),
        'departmentId': shownDepartment,
        'updatedAt': _now,
      },
      label: 'Person $trimmed',
    );
    return EmployeeDefinition.fromJson(saved.row);
  }

  @override
  Future<EmployeeDefinition> assignEmployeeDepartment(
    int employeeId,
    int? departmentId,
  ) async {
    final engine = _queue;
    final stored = engine == null ? null : await _stored(_employees, employeeId);
    if (engine == null || stored == null) {
      _refuseMadeHere([employeeId, departmentId]);
      return _wrote(
        _employees,
        super.assignEmployeeDepartment(employeeId, departmentId),
      );
    }
    final q = QueuedSave(engine);
    final shownDepartment = await q.keyOf(departmentId);
    final saved = await q.save(
      table: _employees,
      operationType: 'employees.assign',
      method: 'PATCH',
      endpoint: '/api/employees/${await q.ref(employeeId)}',
      body: {'departmentId': await q.ref(departmentId)},
      id: employeeId,
      row: (_) => <String, dynamic>{
        ...stored,
        'departmentId': shownDepartment,
        'updatedAt': _now,
      },
      label: 'Moved ${stored['name'] ?? 'person'}',
    );
    return EmployeeDefinition.fromJson(saved.row);
  }

  @override
  Future<void> deleteEmployee(int id) async {
    final engine = _queue;
    if (engine == null) return _wrote(_employees, super.deleteEmployee(id));
    final stored = await _stored(_employees, id);
    await _remove(
      engine,
      table: _employees,
      id: id,
      operationType: 'employees.delete',
      path: (ref) => '/api/employees/$ref',
      label: 'Removed ${stored?['name'] ?? 'person'}',
    );
  }

  // A login is an account on the server: made there, and only for a person
  // the server already has.

  @override
  Future<EmployeeDefinition> createEmployeeLogin(
    int employeeId, {
    required String email,
    required String password,
    String role = 'user',
  }) async => _wrote(
    _employees,
    super.createEmployeeLogin(
      await _numbered(employeeId),
      email: email,
      password: password,
      role: role,
    ),
  );

  @override
  Future<EmployeeDefinition> linkEmployeeLogin(int employeeId, int userId) async =>
      _wrote(_employees, super.linkEmployeeLogin(await _numbered(employeeId), userId));

  @override
  Future<EmployeeDefinition> unlinkEmployeeLogin(int employeeId) async =>
      _wrote(_employees, super.unlinkEmployeeLogin(await _numbered(employeeId)));

  // --- helpers ---------------------------------------------------------------

  /// [id] as the server knows it; refused while the person is still on the
  /// way there.
  Future<int> _numbered(int id) async {
    if (id >= 0) return id;
    final engine = _queue;
    final known = engine == null ? null : await QueuedSave(engine).keyOf(id);
    if (known != null && known >= 0) return known;
    throw const DepartmentsApiException(
      'This person was saved on this computer and is still on the way to the '
      'server — give them a login once they have arrived.',
    );
  }

  /// The row a save shows: what was sent, with the one-line addresses the
  /// server writes from their parts.
  static Map<String, dynamic> _shown(
    Map<String, dynamic> body,
    EmployeeAddress? addressParts,
    EmployeeExtras? extras,
  ) => <String, dynamic>{
    ...body,
    if (addressParts != null) 'address': addressParts.oneLine,
    if (extras != null) 'temporaryAddress': extras.temporaryAddressParts.oneLine,
    if (body['bankIfsc'] is String)
      'bankIfsc': (body['bankIfsc'] as String).toUpperCase(),
  };

  /// The server's refusals the form can make here (people/service): a name
  /// is needed.
  static String _named(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw const DepartmentsApiException('Name is required');
    return trimmed;
  }

  static final RegExp _date = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  /// Dates are YYYY-MM-DD, and nobody leaves before they join.
  static void _checkDates(EmployeeExtras? extras) {
    if (extras == null) return;
    final joining = extras.joiningDate.trim();
    final leaving = extras.leavingDate.trim();
    for (final (value, label) in [
      (joining, 'The joining date'),
      (leaving, 'The leaving date'),
    ]) {
      if (value.isNotEmpty &&
          (!_date.hasMatch(value) || DateTime.tryParse(value) == null)) {
        throw DepartmentsApiException('$label is a date, YYYY-MM-DD.');
      }
    }
    if (joining.isNotEmpty && leaving.isNotEmpty && leaving.compareTo(joining) < 0) {
      throw const DepartmentsApiException(
        'The leaving date is before the joining date.',
      );
    }
  }

  Future<void> _remove(
    OutboxSyncEngine engine, {
    required String table,
    required int id,
    required String operationType,
    required String Function(String ref) path,
    required String label,
  }) async {
    final key = await QueuedSave(engine).keyOf(id) ?? id;
    await engine.record(
      operationType: operationType,
      method: 'DELETE',
      endpoint: path(await engine.pathId(id)),
      body: null,
      preview: (_) => OutboxPreview.delete(table: table, key: key, label: label),
    );
  }

  /// The record as this computer holds it, queued saves included.
  /// A save going straight to the server may not name a department or person
  /// only this computer has numbered: the server would store the negative id
  /// (employees.department_id has no foreign key) and the person would belong
  /// to nothing (L26).
  static void _refuseMadeHere(List<int?> ids) {
    if (ids.any((id) => id != null && id < 0)) {
      throw StateError(
        'Something in this save is still waiting to reach the server. '
        'Save again once it has (the sync pill shows it).',
      );
    }
  }

  Future<Map<String, dynamic>?> _stored(String table, int id) =>
      _reader.readOne(
        table,
        keyColumn: 'id',
        key: id,
        fromJson: (json) => json,
        evenIfBehind: true,
      );

  /// A write just went to the server: until the replica has applied it,
  /// reads of [table] go to the network.
  Future<T> _wrote<T>(String table, Future<T> write) =>
      write.whenComplete(() => _reader.wrote(table));
}
