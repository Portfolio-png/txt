import '../../departments/domain/employee_definition.dart';

/// A dangling foreign-key reference surfaced by the Action Center scanner.
///
/// `ownerTable`/`ownerId` identify the record that still holds the reference
/// (drives the "Resolve" action → open that module). `brokenTable`/`brokenId`
/// identify the missing target row (drives the "Revert" action → restore it
/// from the trash).
class ActionCenterIssue {
  const ActionCenterIssue({
    required this.type,
    required this.severity,
    required this.ownerTable,
    required this.ownerId,
    required this.ownerLabel,
    required this.brokenTable,
    required this.brokenField,
    required this.brokenId,
    required this.brokenLabel,
  });

  final String type;
  final String severity; // 'error' | 'warning'
  final String ownerTable;
  final int ownerId;
  final String ownerLabel;
  final String brokenTable;
  final String brokenField;
  final int brokenId;
  final String brokenLabel;

  bool get isError => severity == 'error';

  factory ActionCenterIssue.fromJson(Map<String, dynamic> json) {
    return ActionCenterIssue(
      type: (json['type'] as String?) ?? 'broken_reference',
      severity: (json['severity'] as String?) ?? 'error',
      ownerTable: (json['ownerTable'] as String?) ?? '',
      ownerId: (json['ownerId'] as num?)?.toInt() ?? 0,
      ownerLabel: (json['ownerLabel'] as String?) ?? '',
      brokenTable: (json['brokenTable'] as String?) ?? '',
      brokenField: (json['brokenField'] as String?) ?? '',
      brokenId: (json['brokenId'] as num?)?.toInt() ?? 0,
      brokenLabel: (json['brokenLabel'] as String?) ?? '',
    );
  }
}

/// A row currently held in the trash (`deleted_records`), recoverable via restore.
class TrashedRecord {
  const TrashedRecord({
    required this.id,
    required this.tableName,
    required this.recordId,
    required this.deletedAt,
    required this.deletedBy,
    required this.label,
  });

  final int id;
  final String tableName;
  final int recordId;
  final String deletedAt;
  final String deletedBy;
  final String label;

  factory TrashedRecord.fromJson(Map<String, dynamic> json) {
    return TrashedRecord(
      id: (json['id'] as num?)?.toInt() ?? 0,
      tableName: (json['tableName'] as String?) ?? '',
      recordId: (json['recordId'] as num?)?.toInt() ?? 0,
      deletedAt: (json['deletedAt'] as String?) ?? '',
      deletedBy: (json['deletedBy'] as String?) ?? '',
      label: (json['label'] as String?) ?? '',
    );
  }
}

/// Missing-data alert for a record in WorkForce (the employees screen).
class EmployeeMasterAlert {
  const EmployeeMasterAlert({
    required this.employee,
    required this.missingFields,
    required this.missingLogin,
  });

  final EmployeeDefinition employee;
  final List<String> missingFields;
  final bool missingLogin;

  bool get onlyMissingLogin => missingLogin && missingFields.length == 1;
}

/// Scans [employees] for missing required/master details (such as a missing
/// login account, department, role, phone, email, DOB, Aadhar, PAN, or bank
/// account).
List<EmployeeMasterAlert> employeeMasterAlerts(
  List<EmployeeDefinition> employees,
) {
  final alerts = <EmployeeMasterAlert>[];
  for (final emp in employees) {
    if (emp.isArchived) continue;
    final missingLogin = emp.isInHouse && !emp.hasLogin;
    final missing = <String>[
      if (missingLogin) 'Login',
      if (emp.departmentId == null) 'Department',
      if (emp.role.trim().isEmpty) 'Role',
      if (emp.phone.trim().isEmpty) 'Phone',
      if (emp.email.trim().isEmpty) 'Email',
      if (emp.dateOfBirth.trim().isEmpty) 'Date of birth',
      if (emp.aadharNumber.trim().isEmpty) 'Aadhar',
      if (emp.panNumber.trim().isEmpty) 'PAN',
      if (emp.extras.bankAccountNumber.trim().isEmpty) 'Bank account',
    ];
    if (missing.isEmpty) continue;
    alerts.add(
      EmployeeMasterAlert(
        employee: emp,
        missingFields: missing,
        missingLogin: missingLogin,
      ),
    );
  }
  alerts.sort((a, b) {
    if (a.missingLogin != b.missingLogin) return a.missingLogin ? -1 : 1;
    final byCount = b.missingFields.length.compareTo(a.missingFields.length);
    if (byCount != 0) return byCount;
    return a.employee.name.toLowerCase().compareTo(
      b.employee.name.toLowerCase(),
    );
  });
  return alerts;
}

/// A row of an imported client or vendor file that did not become a record
/// (owner, 2026-12-08: "just show the error in action center").
class ImportProblem {
  const ImportProblem({
    required this.id,
    required this.kind,
    required this.fileName,
    required this.rowNumber,
    required this.partyName,
    required this.error,
    required this.createdAt,
  });

  final int id;

  /// `clients` or `vendors`.
  final String kind;
  final String fileName;
  final int? rowNumber;
  final String partyName;
  final String error;
  final DateTime? createdAt;

  String get kindLabel => kind == 'vendors' ? 'Vendor' : 'Client';

  factory ImportProblem.fromJson(Map<String, dynamic> json) => ImportProblem(
    id: (json['id'] as num?)?.toInt() ?? 0,
    kind: json['kind'] as String? ?? 'clients',
    fileName: json['fileName'] as String? ?? '',
    rowNumber: (json['rowNumber'] as num?)?.toInt(),
    partyName: json['partyName'] as String? ?? '',
    error: json['error'] as String? ?? '',
    createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '')?.toLocal(),
  );
}
