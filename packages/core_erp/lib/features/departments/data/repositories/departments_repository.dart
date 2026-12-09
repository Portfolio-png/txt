import 'dart:convert';
import 'package:http/http.dart' as http;

import '../../domain/department_definition.dart';
import '../../domain/employee_definition.dart';

class DepartmentsRepository {
  DepartmentsRepository({
    http.Client? client,
    this.baseUrl = 'http://localhost:8080',
    this.useMockResponses = false,
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final String baseUrl;
  final bool useMockResponses;

  // Mock data state
  final List<DepartmentDefinition> _mockDepartments = [];
  final List<EmployeeDefinition> _mockEmployees = [];
  int _nextMockDeptId = 1;
  int _nextMockEmpId = 1;

  Future<void> init() async {}

  Future<List<DepartmentDefinition>> getDepartments() async {
    if (useMockResponses) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return _mockDepartments.toList();
    }
    final uri = Uri.parse('$baseUrl/api/departments');
    final response = await _client.get(uri);
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw DepartmentsApiException(
        payload['error'] as String? ?? 'Failed to fetch departments.',
      );
    }
    final list = payload['departments'] as List<dynamic>? ?? [];
    return list
        .map((e) => DepartmentDefinition.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<DepartmentDefinition> createDepartment(
    String name,
    String description,
    String photoUrl,
  ) async {
    if (useMockResponses) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final newDept = DepartmentDefinition(
        id: _nextMockDeptId++,
        name: name,
        description: description,
        photoUrl: photoUrl,
        createdAt: DateTime.now().toIso8601String(),
        updatedAt: DateTime.now().toIso8601String(),
      );
      _mockDepartments.add(newDept);
      return newDept;
    }
    final uri = Uri.parse('$baseUrl/api/departments');
    final response = await _client.post(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'name': name,
        'description': description,
        'photoUrl': photoUrl,
      }),
    );
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw DepartmentsApiException(
        payload['error'] as String? ?? 'Failed to create department.',
      );
    }
    return DepartmentDefinition.fromJson(
      payload['department'] as Map<String, dynamic>,
    );
  }

  Future<DepartmentDefinition> updateDepartment(
    int id,
    String name,
    String description,
    String photoUrl,
  ) async {
    if (useMockResponses) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final idx = _mockDepartments.indexWhere((d) => d.id == id);
      if (idx < 0) throw const DepartmentsApiException('Department not found');
      final updated = _mockDepartments[idx].copyWith(
        name: name,
        description: description,
        photoUrl: photoUrl,
        updatedAt: DateTime.now().toIso8601String(),
      );
      _mockDepartments[idx] = updated;
      return updated;
    }
    final uri = Uri.parse('$baseUrl/api/departments/$id');
    final response = await _client.patch(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'name': name,
        'description': description,
        'photoUrl': photoUrl,
      }),
    );
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw DepartmentsApiException(
        payload['error'] as String? ?? 'Failed to update department.',
      );
    }
    return DepartmentDefinition.fromJson(
      payload['department'] as Map<String, dynamic>,
    );
  }

  Future<void> deleteDepartment(int id) async {
    if (useMockResponses) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      _mockDepartments.removeWhere((d) => d.id == id);
      return;
    }
    final uri = Uri.parse('$baseUrl/api/departments/$id');
    final response = await _client.delete(uri);
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw DepartmentsApiException(
        payload['error'] as String? ?? 'Failed to delete department.',
      );
    }
  }

  /// What POST and PATCH /api/employees take — the queue records the same.
  /// A null [email] or [dateOfBirth] is left out (an update keeps it).
  static Map<String, dynamic> employeeBody({
    required int? departmentId,
    required String name,
    required String role,
    required String phone,
    required String aadharNumber,
    required String aadharPhotoUrl,
    required String panNumber,
    required String panPhotoUrl,
    required String address,
    required String employeePhotoUrl,
    required String employmentType,
    required String barcodeId,
    String? email,
    String? dateOfBirth,
    EmployeeAddress? addressParts,
    EmployeeExtras? extras,
  }) => {
    'departmentId': departmentId,
    'name': name,
    'role': role,
    'phone': phone,
    'aadharNumber': aadharNumber,
    'aadharPhotoUrl': aadharPhotoUrl,
    'panNumber': panNumber,
    'panPhotoUrl': panPhotoUrl,
    'address': address,
    // The parts; the server writes `address` from them.
    if (addressParts != null) 'addressParts': addressParts.toJson(),
    'employeePhotoUrl': employeePhotoUrl,
    'employmentType': employmentType,
    'barcodeId': barcodeId,
    if (email != null) 'email': email,
    if (dateOfBirth != null) 'dateOfBirth': dateOfBirth,
    if (extras != null) ...extras.toJson(),
  };

  Future<List<EmployeeDefinition>> getEmployees() async {
    if (useMockResponses) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return _mockEmployees.toList();
    }
    final uri = Uri.parse('$baseUrl/api/employees');
    final response = await _client.get(uri);
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw DepartmentsApiException(
        payload['error'] as String? ?? 'Failed to fetch employees.',
      );
    }
    final list = payload['employees'] as List<dynamic>? ?? [];
    return list
        .map((e) => EmployeeDefinition.fromJson(e as Map<String, dynamic>))
        .toList();
  }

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
    if (useMockResponses) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final newEmp = EmployeeDefinition(
        extras: (extras ?? EmployeeExtras.none).withTemporaryLine(),
        id: _nextMockEmpId++,
        departmentId: departmentId,
        name: name,
        role: role,
        phone: phone,
        aadharNumber: aadharNumber,
        aadharPhotoUrl: aadharPhotoUrl,
        panNumber: panNumber,
        panPhotoUrl: panPhotoUrl,
        address: addressParts?.oneLine ?? address,
        addressParts: addressParts ?? EmployeeAddress.empty,
        employeePhotoUrl: employeePhotoUrl,
        employmentType: employmentType,
        barcodeId: barcodeId,
        email: email,
        dateOfBirth: dateOfBirth,
        createdAt: DateTime.now().toIso8601String(),
        updatedAt: DateTime.now().toIso8601String(),
      );
      _mockEmployees.add(newEmp);
      return newEmp;
    }
    final uri = Uri.parse('$baseUrl/api/employees');
    final response = await _client.post(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(employeeBody(
        departmentId: departmentId,
        name: name,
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
      )),
    );
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw DepartmentsApiException(
        payload['error'] as String? ?? 'Failed to create employee.',
      );
    }
    return EmployeeDefinition.fromJson(
      payload['employee'] as Map<String, dynamic>,
    );
  }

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
    if (useMockResponses) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final idx = _mockEmployees.indexWhere((e) => e.id == id);
      if (idx < 0) throw const DepartmentsApiException('Employee not found');
      final updated = _mockEmployees[idx].copyWith(
        extras: extras?.withTemporaryLine(),
        departmentId: departmentId,
        name: name,
        role: role,
        phone: phone,
        aadharNumber: aadharNumber,
        aadharPhotoUrl: aadharPhotoUrl,
        panNumber: panNumber,
        panPhotoUrl: panPhotoUrl,
        address: addressParts?.oneLine ?? address,
        addressParts: addressParts,
        employeePhotoUrl: employeePhotoUrl,
        employmentType: employmentType,
        barcodeId: barcodeId,
        email: email,
        dateOfBirth: dateOfBirth,
        updatedAt: DateTime.now().toIso8601String(),
      );
      _mockEmployees[idx] = updated;
      return updated;
    }
    final uri = Uri.parse('$baseUrl/api/employees/$id');
    final response = await _client.patch(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(employeeBody(
        departmentId: departmentId,
        name: name,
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
      )),
    );
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw DepartmentsApiException(
        payload['error'] as String? ?? 'Failed to update employee.',
      );
    }
    return EmployeeDefinition.fromJson(
      payload['employee'] as Map<String, dynamic>,
    );
  }

  /// Moves/assigns an existing employee to [departmentId] (or unassigns when
  /// null) without creating a duplicate record.
  Future<EmployeeDefinition> assignEmployeeDepartment(
    int employeeId,
    int? departmentId,
  ) async {
    if (useMockResponses) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final idx = _mockEmployees.indexWhere((e) => e.id == employeeId);
      if (idx < 0) throw const DepartmentsApiException('Employee not found');
      final updated = _mockEmployees[idx].copyWith(
        departmentId: departmentId,
        updatedAt: DateTime.now().toIso8601String(),
      );
      _mockEmployees[idx] = updated;
      return updated;
    }
    final uri = Uri.parse('$baseUrl/api/employees/$employeeId');
    final response = await _client.patch(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'departmentId': departmentId}),
    );
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw DepartmentsApiException(
        payload['error'] as String? ?? 'Failed to assign employee.',
      );
    }
    return EmployeeDefinition.fromJson(
      payload['employee'] as Map<String, dynamic>,
    );
  }

  /// Create a brand-new login account for an in-house employee and link it.
  Future<EmployeeDefinition> createEmployeeLogin(
    int employeeId, {
    required String email,
    required String password,
    String role = 'user',
  }) async {
    final uri = Uri.parse('$baseUrl/api/employees/$employeeId/create-login');
    final response = await _client.post(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'email': email, 'password': password, 'role': role}),
    );
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw DepartmentsApiException(
        payload['error'] as String? ?? 'Failed to create login.',
      );
    }
    return EmployeeDefinition.fromJson(
      payload['employee'] as Map<String, dynamic>,
    );
  }

  /// Link an in-house employee to an existing login account.
  Future<EmployeeDefinition> linkEmployeeLogin(
    int employeeId,
    int userId,
  ) async {
    final uri = Uri.parse('$baseUrl/api/employees/$employeeId/link-login');
    final response = await _client.post(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'userId': userId}),
    );
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw DepartmentsApiException(
        payload['error'] as String? ?? 'Failed to link login.',
      );
    }
    return EmployeeDefinition.fromJson(
      payload['employee'] as Map<String, dynamic>,
    );
  }

  /// Unlink an employee from its login (the account itself is kept).
  Future<EmployeeDefinition> unlinkEmployeeLogin(int employeeId) async {
    final uri = Uri.parse('$baseUrl/api/employees/$employeeId/unlink-login');
    final response = await _client.post(
      uri,
      headers: const {'Content-Type': 'application/json'},
    );
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw DepartmentsApiException(
        payload['error'] as String? ?? 'Failed to unlink login.',
      );
    }
    return EmployeeDefinition.fromJson(
      payload['employee'] as Map<String, dynamic>,
    );
  }

  Future<void> deleteEmployee(int id) async {
    if (useMockResponses) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      _mockEmployees.removeWhere((e) => e.id == id);
      return;
    }
    final uri = Uri.parse('$baseUrl/api/employees/$id');
    final response = await _client.delete(uri);
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw DepartmentsApiException(
        payload['error'] as String? ?? 'Failed to delete employee.',
      );
    }
  }

  Map<String, dynamic> _decodeJsonObject(String body) {
    if (body.isEmpty)
      return const {'success': false, 'error': 'Empty response'};
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
      return {'success': false, 'error': 'Unexpected format'};
    } catch (_) {
      return {'success': false, 'error': 'Unexpected response'};
    }
  }
}

class DepartmentsApiException implements Exception {
  const DepartmentsApiException(this.message);
  final String message;
  @override
  String toString() => message;
}
