import 'package:core_erp/features/departments/data/repositories/departments_repository.dart';
import 'package:core_erp/features/departments/presentation/providers/departments_provider.dart';
import 'package:core_erp/features/departments/presentation/screens/departments_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  testWidgets(
    'adding employee without department and assigning existing employees on new department creation keeps no duplicates',
    (tester) async {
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

      // 1. Add an employee regardless of department using top-level Add Employee.
      await tester.tap(find.byKey(const ValueKey<String>('add-employee-global')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey<String>('employee-name-field')),
        'Ramesh',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(provider.employees, hasLength(1));
      expect(provider.employees.single.name, 'Ramesh');
      expect(provider.employees.single.departmentId, isNull);
      expect(
        find.byKey(const ValueKey<String>('unassigned-department-card')),
        findsOneWidget,
      );

      // 2. Create a new department and add the existing employee on the go.
      await tester.tap(
        find.byKey(const ValueKey<String>('add-department-global')),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Department Name'),
        'Press Shop',
      );
      await tester.tap(
        find.byKey(
          ValueKey<String>('dept-emp-option-${provider.employees.single.id}'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      // No duplicate employee was created; Ramesh moved into Press Shop.
      expect(provider.departments, hasLength(1));
      expect(provider.departments.single.name, 'Press Shop');
      expect(provider.employees, hasLength(1));
      expect(
        provider.employees.single.departmentId,
        provider.departments.single.id,
      );
      expect(
        find.byKey(const ValueKey<String>('unassigned-department-card')),
        findsNothing,
      );
    },
  );
}
