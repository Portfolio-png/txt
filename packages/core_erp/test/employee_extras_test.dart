import 'package:core_erp/features/departments/data/repositories/departments_repository.dart';
import 'package:core_erp/features/departments/domain/employee_definition.dart';
import 'package:core_erp/features/departments/presentation/providers/departments_provider.dart';
import 'package:core_erp/features/departments/presentation/screens/employee_editor_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

// Owner, 2026-12-02: bank account details for transfers, PF (UAN) and ESIC
// numbers, the joining date; a freelancer gets a temporary address beside
// the permanent one.

Finder _key(String key) => find.byKey(ValueKey<String>(key));

Future<DepartmentsProvider> _open(
  WidgetTester tester, {
  Future<EmployeeDefinition?> Function(DepartmentsProvider)? seed,
}) async {
  tester.view.physicalSize = const Size(1400, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final departments = DepartmentsProvider(
    repository: DepartmentsRepository(useMockResponses: true),
  );
  // The mock repository waits on a real clock; under the test's fake clock
  // that wait never ends unless run for real.
  final employee = seed == null
      ? null
      : await tester.runAsync(() => seed(departments));
  await tester.pumpWidget(
    ChangeNotifierProvider<DepartmentsProvider>.value(
      value: departments,
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => EmployeeEditorDialog.open(
                context,
                departmentId: 1,
                employee: employee,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await _settle(tester);
  return departments;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 30; i += 1) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _scrollTo(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await _settle(tester);
}

void main() {
  testWidgets('UAN, ESIC and the bank account are asked and saved; an in-house employee has one address', (tester) async {
    final departments = await _open(tester);
    expect(_key('employee-temp-address-card'), findsNothing);
    await tester.enterText(_key('employee-name-field'), 'Asha');
    await _scrollTo(tester, _key('employee-uan-field'));
    await tester.enterText(_key('employee-uan-field'), '100123456789');
    await tester.enterText(_key('employee-esic-field'), '3100012345');
    await _scrollTo(tester, _key('employee-bank-ifsc-field'));
    await tester.enterText(_key('employee-bank-holder-field'), 'Asha Rao');
    await tester.enterText(_key('employee-bank-name-field'), 'SBI');
    await tester.enterText(_key('employee-bank-account-field'), '12345678901');
    await tester.enterText(_key('employee-bank-ifsc-field'), 'sbin0001234');
    await tester.enterText(_key('employee-bank-branch-field'), 'Camp');
    await _scrollTo(tester, find.text('Save'));
    await tester.tap(find.text('Save'));
    await _settle(tester);
    final saved = departments.lastUpsertedEmployee!;
    expect(saved.extras.uanNumber, '100123456789');
    expect(saved.extras.esicNumber, '3100012345');
    expect(saved.extras.bankAccountHolder, 'Asha Rao');
    expect(saved.extras.bankIfsc, 'SBIN0001234', reason: 'upper case');
    expect(saved.extras.bankBranch, 'Camp');
    expect(saved.extras.temporaryAddressParts.isEmpty, isTrue);
  });

  testWidgets('a freelancer has a permanent and a temporary address, both saved in parts', (tester) async {
    // The mock store answers an update only for a row it holds, so the
    // freelancer is made through the dialog's own provider.
    final departments = await _open(tester, seed: (p) async {
      await p.createEmployee(1, 'Ravi', '', '', '', '', '', '', '', '', 'freelancer', 'FL-1');
      return p.lastUpsertedEmployee;
    });
    expect(find.text('Permanent Address'), findsOneWidget);
    expect(_key('employee-temp-address-card'), findsOneWidget);
    await _scrollTo(tester, _key('employee-temp-address-city'));
    await tester.enterText(_key('employee-address-city'), 'Pune');
    await tester.enterText(_key('employee-temp-address-line1'), 'Room 4, Site Hostel');
    await tester.enterText(_key('employee-temp-address-city'), 'Nashik');
    await _scrollTo(tester, find.text('Save'));
    await tester.tap(find.text('Save'));
    await _settle(tester);
    final saved = departments.lastUpsertedEmployee!;
    expect(saved.addressParts.city, 'Pune');
    expect(saved.extras.temporaryAddressParts.city, 'Nashik');
    expect(saved.extras.temporaryAddress, 'Room 4, Site Hostel, Nashik');
  });

  testWidgets('the leaving date sits beside the joining date, and can be cleared', (tester) async {
    // Owner, 2026-12-07: "add leaving date as well in the same row as
    // joining date".
    final departments = await _open(tester, seed: (p) async {
      await p.createEmployee(
        1, 'Mohan', '', '', '', '', '', '', '', '', 'in-house', '',
        extras: const EmployeeExtras(joiningDate: '2025-01-10', leavingDate: '2026-11-30'),
      );
      return p.lastUpsertedEmployee;
    });
    await _scrollTo(tester, _key('employee-leaving-date'));
    final joining = tester.getRect(_key('employee-joining-date'));
    final leaving = tester.getRect(_key('employee-leaving-date'));
    expect(leaving.top, joining.top, reason: 'one row');
    expect(leaving.left, greaterThan(joining.right));
    expect(find.text('2026-11-30'), findsOneWidget);

    await tester.tap(_key('employee-leaving-date-clear'));
    await _settle(tester);
    expect(find.text('2026-11-30'), findsNothing);
    expect(_key('employee-leaving-date-clear'), findsNothing);

    await _scrollTo(tester, find.text('Save'));
    await tester.tap(find.text('Save'));
    await _settle(tester);
    final saved = departments.lastUpsertedEmployee!;
    expect(saved.extras.joiningDate, '2025-01-10');
    expect(saved.extras.leavingDate, '');
  });

  test('the leaving date goes to and comes from the server', () {
    const extras = EmployeeExtras(joiningDate: '2025-01-10', leavingDate: '2026-11-30');
    expect(extras.toJson()['leavingDate'], '2026-11-30');
    expect(EmployeeExtras.fromJson(extras.toJson()).leavingDate, '2026-11-30');
    expect(extras.withTemporaryLine().leavingDate, '2026-11-30');
  });
}
