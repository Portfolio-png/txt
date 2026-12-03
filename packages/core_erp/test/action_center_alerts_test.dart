import 'dart:io';

import 'package:core_erp/core/services/party_import_service.dart';
import 'package:core_erp/features/action_center/data/action_center_repository.dart';
import 'package:core_erp/features/action_center/domain/action_center_models.dart';
import 'package:core_erp/features/action_center/presentation/providers/action_center_provider.dart';
import 'package:core_erp/features/action_center/presentation/screens/action_center_screen.dart';
import 'package:core_erp/features/auth/presentation/providers/auth_provider.dart';
import 'package:core_erp/features/departments/data/repositories/departments_repository.dart';
import 'package:core_erp/features/departments/domain/employee_definition.dart';
import 'package:core_erp/features/departments/presentation/providers/departments_provider.dart';
import 'package:core_erp/features/departments/presentation/screens/employee_editor_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _FakeActionCenterRepository extends ActionCenterRepository {
  _FakeActionCenterRepository() : super(baseUrl: 'http://localhost:0');

  @override
  Future<List<ActionCenterIssue>> getIssues() async => const [];

  @override
  Future<List<TrashedRecord>> listTrash() async => const [];
}

class _FakeAuthProvider extends AuthProvider {
  _FakeAuthProvider() : super(baseUrl: 'http://localhost:0', demoMode: true);

  @override
  bool can(String permission) => false;

  @override
  Future<void> refreshDeleteRequests() async {}
}

void main() {
  test('parses real EMPLOYEE DETAIL.xls format when present', () {
    const path =
        '/Users/rutuparnpuranik/Library/Containers/net.whatsapp.WhatsApp/Data/tmp/documents/C638638A-E3A6-409D-9D49-4CF6009055B2/EMPLOYEE DETAIL.xls';
    final file = File(path);
    if (!file.existsSync()) return;

    final bytes = file.readAsBytesSync();
    final result = PartyImportService.parseFile(
      fileName: 'EMPLOYEE DETAIL.xls',
      bytes: bytes,
      kind: PartyKind.employee,
      existingNames: const [],
    );

    expect(result.headerProblems, isEmpty);
    expect(result.importable, isNotEmpty);

    final first = result.importable.first.values;
    expect(first['name'], 'DATTARAM GOVIND MORDEKAR');
    expect(first['joiningDate'], '2018-02-01');
    expect(first['dateOfBirth'], '1968-06-01');
    expect(first['aadharNumber'], '785134300002');
    expect(first['panNumber'], 'APNPM5875K');
    expect(first['bankName'], 'STATE BANK OF INDIA');
    expect(first['bankBranch'], 'GOREGAON WEST BR.');
    expect(first['bankIfsc'], 'SBIN0001266');
    expect(first['bankAccountNumber'], '10130527535');
    expect(first['uanNumber'], '101254823195');
    expect(first['esicNumber'], '3507201486');
    expect(first['email'], 'mordekardatta922@gmail.com');
    expect(first['phone'], '9222419815');
    expect(first['addressCity'], 'THANE');
    expect(first['addressState'], 'MAHARASHTRA');

    // Row with '@gmail,com' is sanitized so it remains importable.
    final sachin = result.importable
        .where((r) => r.name.contains('SACHIN SEETARAM SAWANT'))
        .firstOrNull;
    expect(sachin, isNotNull);
    expect(sachin!.values['email'], 'sachinsawant16@gmail.com');
  });

  test('employeeMasterAlerts flags missing login and missing master fields', () {
    const complete = EmployeeDefinition(
      id: 1,
      departmentId: 10,
      name: 'Complete User',
      role: 'Operator',
      phone: '9999999999',
      email: 'c@example.com',
      dateOfBirth: '1990-01-01',
      aadharNumber: '123456789012',
      panNumber: 'ABCDE1234F',
      extras: EmployeeExtras(bankAccountNumber: '123456'),
      login: EmployeeLogin(userId: 5),
      createdAt: '',
      updatedAt: '',
    );
    const missingLoginAndDept = EmployeeDefinition(
      id: 2,
      departmentId: null,
      name: 'Raju',
      phone: '8888888888',
      createdAt: '',
      updatedAt: '',
    );

    final alerts = employeeMasterAlerts([complete, missingLoginAndDept]);
    expect(alerts, hasLength(1));
    expect(alerts.single.employee.id, 2);
    expect(alerts.single.missingLogin, isTrue);
    expect(alerts.single.missingFields, containsAll(['Login', 'Department', 'Role']));
  });

  testWidgets('Action Center alerts tab lists missing employee data and opens form on tap', (tester) async {
    final repo = DepartmentsRepository(useMockResponses: true);
    final deptProvider = DepartmentsProvider(repository: repo);
    await tester.runAsync(
      () => deptProvider.createEmployee(
        null,
        'Dattaram Mordekar',
        '',
        '9222419815',
        '785134300002',
        '',
        'APNPM5875K',
        '',
        'Thane',
        '',
        'in-house',
        '',
        email: 'd@example.com',
        dateOfBirth: '1968-06-01',
      ),
    );
    final emp = deptProvider.employees.single;

    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ActionCenterProvider>(
            create: (_) => ActionCenterProvider(
              repository: _FakeActionCenterRepository(),
            ),
          ),
          ChangeNotifierProvider<AuthProvider>(
            create: (_) => _FakeAuthProvider(),
          ),
          ChangeNotifierProvider<DepartmentsProvider>.value(
            value: deptProvider,
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: ActionCenterScreen())),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Dattaram Mordekar'), findsOneWidget);
    expect(find.text('Missing Login'), findsOneWidget);
    expect(find.text('Missing Department'), findsOneWidget);

    await tester.tap(
      find.byKey(ValueKey<String>('action-center-employee-alert-${emp.id}')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(EmployeeEditorDialog), findsOneWidget);
    expect(find.text('Edit Employee'), findsOneWidget);
  });
}
