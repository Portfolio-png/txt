import 'package:core_erp/features/departments/data/repositories/departments_repository.dart';
import 'package:core_erp/features/departments/domain/employee_definition.dart';
import 'package:core_erp/features/departments/presentation/providers/departments_provider.dart';
import 'package:core_erp/features/departments/presentation/screens/departments_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A Press department with Asha (still here) and Ravi (given [raviLeft]).
Future<DepartmentsProvider> _press({String raviLeft = ''}) async {
  final p = DepartmentsProvider(
    repository: DepartmentsRepository(useMockResponses: true),
  );
  await p.createDepartment('Press', '', '');
  final press = p.departments.single.id;
  for (final (name, left) in [('Asha', ''), ('Ravi', raviLeft)]) {
    await p.createEmployee(
      press,
      name,
      'Operator',
      '',
      '',
      '',
      '',
      '',
      '',
      '',
      'in-house',
      '',
      extras: EmployeeExtras(joiningDate: '2024-01-01', leavingDate: left),
    );
  }
  return p;
}

EmployeeDefinition _emp(DepartmentsProvider p, String name) =>
    p.employees.firstWhere((e) => e.name == name);

Future<bool> _setLeft(DepartmentsProvider p, String name, String left) {
  final e = _emp(p, name);
  return p.updateEmployee(
    e.id,
    e.departmentId,
    e.name,
    e.role,
    e.phone,
    e.aadharNumber,
    e.aadharPhotoUrl,
    e.panNumber,
    e.panPhotoUrl,
    e.address,
    e.employeePhotoUrl,
    e.employmentType,
    e.barcodeId,
    extras: EmployeeExtras(
      joiningDate: e.extras.joiningDate,
      leavingDate: left,
    ),
  );
}

List<String> _names(List<EmployeeDefinition> l) => [for (final e in l) e.name];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('a leaving date moves someone to Separated', () {
    test(
      'saved with a leaving date: out of the department, in Separated',
      () async {
        final p = await _press();
        final press = p.departments.single.id;
        expect(_names(p.employeesForDepartment(press)), ['Asha', 'Ravi']);
        expect(p.separatedEmployees, isEmpty);

        expect(await _setLeft(p, 'Ravi', '2026-12-01'), isTrue);
        expect(_names(p.employeesForDepartment(press)), ['Asha']);
        expect(_names(p.separatedEmployees), ['Ravi']);
        expect(_names(p.activeEmployees), ['Asha']);
        // Still filed under Press: clearing the date brings them back there.
        expect(_emp(p, 'Ravi').departmentId, press);
      },
    );

    test('clearing the date brings them back', () async {
      final p = await _press(raviLeft: '2026-12-01');
      final press = p.departments.single.id;
      expect(_names(p.separatedEmployees), ['Ravi']);
      await _setLeft(p, 'Ravi', '');
      expect(p.separatedEmployees, isEmpty);
      expect(_names(p.employeesForDepartment(press)), ['Asha', 'Ravi']);
    });

    test('someone with no department who leaves is not Unassigned', () async {
      final p = DepartmentsProvider(
        repository: DepartmentsRepository(useMockResponses: true),
      );
      await p.createEmployee(
        null,
        'Gopal',
        '',
        '',
        '',
        '',
        '',
        '',
        '',
        '',
        'in-house',
        '',
        extras: const EmployeeExtras(leavingDate: '2026-11-30'),
      );
      expect(p.unassignedEmployees, isEmpty);
      expect(_names(p.separatedEmployees), ['Gopal']);
    });

    test('search and type filters apply to Separated', () async {
      final p = await _press(raviLeft: '2026-12-01');
      p.setSearchQuery('asha');
      expect(p.separatedEmployees, isEmpty);
      p.setSearchQuery('ravi');
      expect(_names(p.separatedEmployees), ['Ravi']);
      p.setEmploymentFilter('freelancer');
      expect(p.separatedEmployees, isEmpty);
    });

    test('picking Separated clears a department pick, and back', () async {
      final p = await _press(raviLeft: '2026-12-01');
      p.selectDepartment(p.departments.single);
      p.selectSeparated();
      expect(p.separatedSelected, isTrue);
      expect(p.selectedDepartment, isNull);
      p.selectUnassigned();
      expect(p.separatedSelected, isFalse);
      p.selectSeparated();
      p.selectDepartment(p.departments.single);
      expect(p.separatedSelected, isFalse);
    });
  });

  testWidgets('WorkForce shows a Separated card with the leavers', (
    tester,
  ) async {
    // The mock repository waits on real timers: make them outside fake time.
    final p = (await tester.runAsync(() => _press()))!;
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ChangeNotifierProvider<DepartmentsProvider>.value(
        value: p,
        child: const MaterialApp(home: Scaffold(body: DepartmentsScreen())),
      ),
    );
    await tester.pumpAndSettle();

    const card = ValueKey<String>('separated-department-card');
    expect(find.byKey(card), findsNothing, reason: 'no one has left yet');

    await tester.runAsync(() => _setLeft(p, 'Ravi', '2026-12-01'));
    await tester.pumpAndSettle();
    expect(find.byKey(card), findsOneWidget);

    await tester.tap(find.byKey(card));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('separated-panel')), findsOne);
    expect(find.text('Ravi'), findsOneWidget);
    expect(find.text('Asha'), findsNothing);
    expect(find.text('Left 1 Dec 2026'), findsOneWidget);

    // Press now counts only Asha.
    await tester.tap(find.text('Press'));
    await tester.pumpAndSettle();
    expect(find.text('Asha'), findsOneWidget);
    expect(find.text('Ravi'), findsNothing);
  });
}
