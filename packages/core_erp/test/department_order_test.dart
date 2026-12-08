import 'package:core_erp/features/departments/data/repositories/departments_repository.dart';
import 'package:core_erp/features/departments/presentation/providers/departments_provider.dart';
import 'package:core_erp/features/departments/presentation/screens/departments_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Departments named in [names], made through the provider (mock repository).
Future<DepartmentsProvider> _withDepartments(List<String> names) async {
  final provider = DepartmentsProvider(
    repository: DepartmentsRepository(useMockResponses: true),
  );
  for (final name in names) {
    await provider.createDepartment(name, '', '');
  }
  return provider;
}

List<String> _names(DepartmentsProvider p) =>
    [for (final d in p.filteredDepartments) d.name];

int _id(DepartmentsProvider p, String name) =>
    p.departments.firstWhere((d) => d.name == name).id;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('department order (a view, kept per user)', () {
    test('by name until someone moves one', () async {
      final p = await _withDepartments(['Press', 'Assembly', 'Packing']);
      await p.loadDepartmentOrder('u1');
      expect(_names(p), ['Assembly', 'Packing', 'Press']);
      expect(p.hasCustomDepartmentOrder, isFalse);
    });

    test('dropped on another, it takes that place, down and up', () async {
      final p = await _withDepartments(['Assembly', 'Packing', 'Press']);
      await p.loadDepartmentOrder('u1');
      // Down: lands after the one dropped on.
      p.moveDepartment(_id(p, 'Assembly'), _id(p, 'Packing'));
      expect(_names(p), ['Packing', 'Assembly', 'Press']);
      // Up: lands before it.
      p.moveDepartment(_id(p, 'Press'), _id(p, 'Packing'));
      expect(_names(p), ['Press', 'Packing', 'Assembly']);
      expect(p.hasCustomDepartmentOrder, isTrue);
    });

    test('kept for that person, not for another', () async {
      final p = await _withDepartments(['Assembly', 'Packing', 'Press']);
      await p.loadDepartmentOrder('u1');
      p.moveDepartment(_id(p, 'Press'), _id(p, 'Assembly'));
      await Future<void>.delayed(Duration.zero); // let the save land

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('departments_order.u1'), isNotNull);
      expect(prefs.getStringList('departments_order.u2'), isNull);

      // The same person on a fresh provider gets their order back.
      final again = await _withDepartments(['Assembly', 'Packing', 'Press']);
      // Same mock repository ids: departments are numbered in creation order.
      await again.loadDepartmentOrder('u1');
      expect(_names(again), ['Press', 'Assembly', 'Packing']);
    });

    test('a department made since goes at the bottom', () async {
      final p = await _withDepartments(['Assembly', 'Press']);
      await p.loadDepartmentOrder('u1');
      p.moveDepartment(_id(p, 'Press'), _id(p, 'Assembly'));
      await p.createDepartment('Dispatch', '', '');
      expect(_names(p), ['Press', 'Assembly', 'Dispatch']);
    });

    test('search filters the kept order', () async {
      final p = await _withDepartments(['Assembly', 'Packing', 'Press']);
      await p.loadDepartmentOrder('u1');
      p.moveDepartment(_id(p, 'Press'), _id(p, 'Assembly'));
      p.setSearchQuery('p');
      expect(_names(p), ['Press', 'Packing']);
    });

    test('reset goes back to by name and forgets the kept order', () async {
      final p = await _withDepartments(['Assembly', 'Packing', 'Press']);
      await p.loadDepartmentOrder('u1');
      p.moveDepartment(_id(p, 'Press'), _id(p, 'Assembly'));
      p.resetDepartmentOrder();
      await Future<void>.delayed(Duration.zero);
      expect(_names(p), ['Assembly', 'Packing', 'Press']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('departments_order.u1'), isNull);
    });
  });

  testWidgets('Rearrange shows handles; dragging one onto another moves it', (
    tester,
  ) async {
    // The mock repository waits on real timers: make them outside fake time.
    final p = (await tester.runAsync(
      () => _withDepartments(['Assembly', 'Packing', 'Press']),
    ))!;
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ChangeNotifierProvider<DepartmentsProvider>.value(
        value: p,
        child: const MaterialApp(home: Scaffold(body: DepartmentsScreen())),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('WorkForce'), findsOneWidget);
    final pressHandle = find.byKey(
      ValueKey<String>('department-handle-${_id(p, 'Press')}'),
    );
    expect(pressHandle, findsNothing, reason: 'no handles until Rearrange');

    await tester.tap(
      find.byKey(const ValueKey<String>('departments-arrange-toggle')),
    );
    await tester.pumpAndSettle();
    expect(pressHandle, findsOneWidget);

    final assembly = find.byKey(
      ValueKey<String>('department-arrange-${_id(p, 'Assembly')}'),
    );
    final gesture = await tester.startGesture(tester.getCenter(pressHandle));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(assembly));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(_names(p), ['Press', 'Assembly', 'Packing']);
    expect(
      find.byKey(const ValueKey<String>('departments-arrange-reset')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('departments-arrange-toggle')),
    );
    await tester.pumpAndSettle();
    expect(pressHandle, findsNothing, reason: 'Done hides the handles');
  });
}
