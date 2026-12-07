import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/core/services/party_import_service.dart';
import 'package:core_erp/features/action_center/data/action_center_repository.dart';
import 'package:core_erp/features/action_center/domain/action_center_models.dart';
import 'package:core_erp/features/action_center/presentation/providers/action_center_provider.dart';
import 'package:core_erp/features/action_center/presentation/screens/action_center_screen.dart';
import 'package:core_erp/features/auth/presentation/providers/auth_provider.dart';
import 'package:core_erp/features/departments/data/repositories/departments_repository.dart';
import 'package:core_erp/features/departments/presentation/providers/departments_provider.dart';
import 'package:core_erp/features/departments/presentation/screens/departments_screen.dart';
import 'package:core_erp/features/departments/presentation/screens/employee_editor_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  test('parses EMPLOYEE DETAIL.xls format with multi-row headers and dates', () {
    const path =
        '/Users/rutuparnpuranik/Library/Containers/net.whatsapp.WhatsApp/Data/tmp/documents/C638638A-E3A6-409D-9D49-4CF6009055B2/EMPLOYEE DETAIL.xls';
    final file = File(path);
    if (!file.existsSync()) return;

    final bytes = Uint8List.fromList(file.readAsBytesSync());
    final result = PartyImportService.parseFile(
      fileName: 'EMPLOYEE DETAIL.xls',
      bytes: bytes,
      kind: PartyKind.employee,
      existingNames: const [],
    );

    expect(result.headerProblems, isEmpty);
    expect(result.rows, isNotEmpty);

    final first = result.rows.first;
    expect(first.isValid, isTrue, reason: 'errors: ${first.errors}');
    expect(first.values['name'], 'DATTARAM GOVIND MORDEKAR');
    expect(first.values['joiningDate'], '2018-02-01');
    expect(first.values['dateOfBirth'], '1968-06-01');
    expect(first.values['aadharNumber'], '785134300002');
    expect(first.values['panNumber'], 'APNPM5875K');
    expect(first.values['bankName'], 'STATE BANK OF INDIA');
    expect(first.values['bankBranch'], 'GOREGAON WEST BR.');
    expect(first.values['bankIfsc'], 'SBIN0001266');
    expect(first.values['bankAccountNumber'], '10130527535');
    expect(first.values['uanNumber'], '101254823195');
    expect(first.values['esicNumber'], '3507201486');
    expect(first.values['email'], 'mordekardatta922@gmail.com');
    expect(first.values['phone'], '9222419815');
    expect(first.values['addressCity'], 'THANE');
    expect(first.values['addressState'], 'MAHARASHTRA');
  });

  testWidgets('Employees tab has top-level Import from Excel button', (
    tester,
  ) async {
    final repo = DepartmentsRepository(useMockResponses: true);
    final provider = DepartmentsProvider(repository: repo);
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ChangeNotifierProvider<DepartmentsProvider>.value(
        value: provider,
        child: const MaterialApp(home: Scaffold(body: DepartmentsScreen())),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('import-employees-global')),
      findsOneWidget,
    );
    // Let the screen's own load (a 400 ms mock answer) finish before the
    // tree is torn down, or its timer is still pending.
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
    'Action Center shows missing employee data alerts and opens editor on tap',
    (tester) async {
      final deptRepo = DepartmentsRepository(useMockResponses: true);
      final deptProvider = DepartmentsProvider(repository: deptRepo);
      // The mock repository answers after a 400 ms Future.delayed; awaited
      // under the test's fake clock that never fires (the test hung for 10
      // minutes on CI). Real time for the setup.
      await tester.runAsync(() => deptProvider.createEmployee(
        null,
        'Dattaram Mordekar',
        '',
        '9222419815',
        '785134300002',
        '',
        'APNPM5875K',
        '',
        'Thane, Maharashtra',
        '',
        'in-house',
        '',
        email: 'mordekardatta922@gmail.com',
        dateOfBirth: '1968-06-01',
      ));

      final acProvider = ActionCenterProvider(
        repository: ActionCenterRepository(useMockResponses: true),
      );
      final authProvider = AuthProvider(baseUrl: '', demoMode: true);

      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<DepartmentsProvider>.value(
              value: deptProvider,
            ),
            ChangeNotifierProvider<ActionCenterProvider>.value(
              value: acProvider,
            ),
            ChangeNotifierProvider<AuthProvider>.value(value: authProvider),
          ],
          child: const MaterialApp(home: Scaffold(body: ActionCenterScreen())),
        ),
      );
      await tester.pumpAndSettle();

      final empId = deptProvider.employees.single.id;
      final alerts = employeeMasterAlerts(deptProvider.employees);
      expect(alerts, hasLength(1));
      expect(alerts.single.missingLogin, isTrue);
      expect(alerts.single.missingFields, containsAll(['Login', 'Department', 'Role', 'Bank account']));

      expect(find.text('Dattaram Mordekar'), findsOneWidget);
      expect(find.text('Missing Login'), findsOneWidget);
      expect(find.text('Missing Department'), findsOneWidget);

      await tester.tap(
        find.byKey(ValueKey<String>('action-center-employee-alert-$empId')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(EmployeeEditorDialog), findsOneWidget);
      expect(find.text('Edit Employee'), findsOneWidget);
    },
  );
}
