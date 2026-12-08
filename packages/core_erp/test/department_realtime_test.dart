import 'dart:async';

import 'package:core_erp/core/services/socket_service.dart';
import 'package:core_erp/features/departments/data/repositories/departments_repository.dart';
import 'package:core_erp/features/departments/domain/department_definition.dart';
import 'package:core_erp/features/departments/presentation/providers/departments_provider.dart';
import 'package:flutter_test/flutter_test.dart';

/// Lists the way the replica handed them out: fixed-length.
class _FixedLengthRepository extends DepartmentsRepository {
  _FixedLengthRepository() : super(useMockResponses: true);

  @override
  Future<List<DepartmentDefinition>> getDepartments() async =>
      List<DepartmentDefinition>.unmodifiable(await super.getDepartments());
}

/// Waits for the provider's quiet re-read (the mock repository answers after
/// a real delay).
Future<void> _settle() => Future<void>.delayed(const Duration(seconds: 1));

void _serverSays(String table) => SocketService.instance.processEventForTest(
  'event: table-change\n'
  'data: {"table_name":"$table","record_id":1,"event_type":"INSERT"}',
);

void main() {
  test('a new department, no employees, on a list from the replica', () async {
    final repo = _FixedLengthRepository();
    final p = DepartmentsProvider(repository: repo, followServer: false);
    await p.createDepartment('Press', '', '');
    await p.load();

    // This threw "Cannot add to a fixed-length list" after the server saved.
    expect(await p.createDepartment('Tooling', '', ''), isTrue);
    expect(p.errorMessage, isNull);
    expect([for (final d in p.departments) d.name], ['Press', 'Tooling']);
  });

  group('follows changes made elsewhere', () {
    test('a department added in another window appears', () async {
      final repo = DepartmentsRepository(useMockResponses: true);
      final here = DepartmentsProvider(repository: repo);
      addTearDown(here.dispose);
      await here.load();
      expect(here.departments, isEmpty);

      // The other window writes to the same server…
      final there = DepartmentsProvider(repository: repo, followServer: false);
      await there.createDepartment('Packing', '', '');
      // …and the server says so.
      _serverSays('departments');
      await _settle();
      expect([for (final d in here.departments) d.name], ['Packing']);
      expect(here.isLoading, isFalse, reason: 'quiet: no spinner');
    });

    test('an employee added elsewhere appears', () async {
      final repo = DepartmentsRepository(useMockResponses: true);
      final here = DepartmentsProvider(repository: repo);
      addTearDown(here.dispose);
      await here.load();

      final there = DepartmentsProvider(repository: repo, followServer: false);
      await there.createEmployee(
        null,
        'Asha',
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
      );
      _serverSays('employees');
      await _settle();
      expect([for (final e in here.employees) e.name], ['Asha']);
    });

    test('the replica holding a department change re-reads too', () async {
      final repo = DepartmentsRepository(useMockResponses: true);
      final changes = StreamController<Set<String>>.broadcast();
      addTearDown(changes.close);
      final here = DepartmentsProvider(
        repository: repo,
        replicaChanges: changes.stream,
        followServer: false,
      );
      await here.load();

      final there = DepartmentsProvider(repository: repo, followServer: false);
      await there.createDepartment('Dispatch', '', '');
      changes.add({'local_items'});
      await _settle();
      expect(here.departments, isEmpty, reason: 'not a department change');
      changes.add({DepartmentsProvider.kDepartmentsReplicaTable});
      await _settle();
      expect([for (final d in here.departments) d.name], ['Dispatch']);
    });

    test('a disposed provider stops following', () async {
      final repo = DepartmentsRepository(useMockResponses: true);
      final here = DepartmentsProvider(repository: repo);
      await here.load();
      here.dispose();
      _serverSays('departments'); // must not throw on a disposed notifier
      await _settle();
    });
  });
}
