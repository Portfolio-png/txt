import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/core/media/file_cache.dart';
import 'package:core_erp/core/sync/generic_upload_step.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/core/sync/replica_freshness.dart';
import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:core_erp/features/departments/data/repositories/departments_repository.dart';
import 'package:core_erp/features/departments/data/repositories/local_first_departments_repository.dart';
import 'package:core_erp/features/departments/domain/employee_definition.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Docs/architecture/18-local-first-writes.md, Phase 2: WorkForce saves on
// this computer. Departments and people are read from the copy; making,
// editing, moving and removing them goes out by the queue; the checks the
// copy can answer (a name, dates in order) are made here at once.

class _Server {
  bool reachable = false;
  bool refuseRemoval = false;
  int changelog = 40;
  int nextId = 701;
  final List<http.Request> received = <http.Request>[];

  http.Response _answer(Map<String, dynamic> json, [int status = 200]) {
    changelog += 1;
    return http.Response(jsonEncode(json), status, headers: {'x-paper-change-id': '$changelog'});
  }

  late final MockClient api = MockClient((request) async {
    if (!reachable) throw const SocketException('Network is unreachable');
    received.add(request);
    final path = request.url.path;
    final body = request.body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(request.body) as Map<String, dynamic>;
    if (path == '/api/upload/generic') {
      return _answer({
        'success': true,
        'intent': {
          'upload': {
            'uploadUrl': 'https://storage.test/k/face',
            'headers': <String, String>{},
            'objectKey': 'k/face',
            'viewUrl': 'https://files.test/k/face',
          },
        },
      });
    }
    if (request.method == 'DELETE') {
      return refuseRemoval
          ? _answer({'success': false, 'error': 'Has open job cards.'}, 409)
          : _answer({'success': true});
    }
    final m = RegExp(r'^/api/(departments|employees)(?:/(\d+))?').firstMatch(path)!;
    final kind = m.group(1) == 'departments' ? 'department' : 'employee';
    final id = m.group(2) == null ? nextId++ : int.parse(m.group(2)!);
    return _answer({'success': true, kind: {...body, 'id': id}});
  });

  late final MockClient storage = MockClient((request) async {
    if (!reachable) throw const SocketException('Network is unreachable');
    received.add(request);
    return http.Response('', 200);
  });

  List<String> get calls => [for (final r in received) '${r.method} ${r.url.path}'];

  Map<String, dynamic> sent(String call) => jsonDecode(
    received.firstWhere((r) => '${r.method} ${r.url.path}' == call).body,
  ) as Map<String, dynamic>;
}

void main() {
  late Database outboxDb;
  late Database replica;
  late _Server server;
  late OutboxSyncEngine engine;
  late ReplicaReader reader;
  late LocalFirstDepartmentsRepository people;

  setUp(() async {
    FileCache.instance.useDirectory(null);
    sqfliteFfiInit();
    outboxDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final statement in OutboxStore.schemaStatements) {
      await outboxDb.execute(statement);
    }
    replica = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final table in const ['local_departments', 'local_employees']) {
      await replica.execute(
        'CREATE TABLE $table (id INTEGER PRIMARY KEY, name TEXT, raw_payload_json TEXT)',
      );
    }
    Future<void> put(String table, Map<String, dynamic> row) => replica.insert(table, {
      'id': row['id'],
      'name': row['name'],
      'raw_payload_json': jsonEncode(row),
    });
    await put('local_departments', {'id': 3, 'name': 'Press Shop'});
    await put('local_employees', {
      'id': 41,
      'name': 'Suresh',
      'departmentId': 3,
      'role': 'Operator',
      'employmentType': 'in-house',
      'joiningDate': '2024-04-01',
    });
    server = _Server();
    final store = OutboxStore(outboxDb);
    engine = OutboxSyncEngine(
      store: store,
      client: server.api,
      uploadClient: server.storage,
      baseUrl: 'http://srv',
      runners: const {GenericUploadStep.operationType: GenericUploadStep.run},
    );
    reader = ReplicaReader(
      replica: () async => replica,
      isHydrated: () => true,
      freshness: ReplicaFreshness(),
      overlay: PendingOverlay(store: () async => store, replicaCursor: () async => 40),
    );
    people = LocalFirstDepartmentsRepository(
      client: MockClient((_) async => throw const SocketException('asked the network directly')),
      baseUrl: 'http://srv',
      replica: () async => replica,
      isHydrated: () => true,
      outbox: () => engine,
      reader: reader,
      clock: () => DateTime.utc(2026, 12, 9, 12),
    );
  });

  tearDown(() async {
    await engine.drain();
    engine.dispose();
    await outboxDb.close();
    await replica.close();
  });

  Future<EmployeeDefinition> addPerson(int? departmentId, String name, {EmployeeExtras? extras, String photo = ''}) =>
      people.createEmployee(
        departmentId, name, 'Helper', '98', '', '', '', '', '', photo, 'in-house', '',
        extras: extras,
      );

  test('a department and a person in it, made with the line down, show at '
      'once and go out joined', () async {
    final dept = await people.createDepartment('Tool Room', '', '');
    expect(dept.id, isNegative);
    final ramesh = await addPerson(dept.id, ' Ramesh ');
    expect(ramesh.id, isNegative);
    expect(ramesh.departmentId, dept.id);
    expect((await people.getDepartments()).map((d) => d.name), ['Press Shop', 'Tool Room']);
    expect((await people.getEmployees()).map((e) => e.name), containsAll(['Ramesh', 'Suresh']));
    expect(server.calls, isEmpty);

    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, ['POST /api/departments', 'POST /api/employees']);
    expect(server.sent('POST /api/employees')['departmentId'], 701,
        reason: 'the department named by the number the server gave it');
    expect(server.sent('POST /api/employees')['name'], 'Ramesh');
  });

  test('a name, and dates in order, are checked here at once', () async {
    expect(() => addPerson(3, '  '), throwsA(isA<DepartmentsApiException>()));
    expect(
      () => addPerson(3, 'Late', extras: const EmployeeExtras(joiningDate: '2026-05-01', leavingDate: '2026-04-01')),
      throwsA(isA<DepartmentsApiException>().having((e) => e.message, 'message', contains('before the joining'))),
    );
    expect(
      () => addPerson(3, 'Typo', extras: const EmployeeExtras(joiningDate: '01/05/2026')),
      throwsA(isA<DepartmentsApiException>().having((e) => e.message, 'message', contains('YYYY-MM-DD'))),
    );
    expect(() => people.createDepartment('', '', ''), throwsA(isA<DepartmentsApiException>()));
  });

  test('an edit, a move and a leaving date queue; the person is shown as '
      'saved here', () async {
    final edited = await people.updateEmployee(
      41, 3, 'Suresh Patil', 'Setter', '98', '', '', '', '', '', '', 'in-house', '',
      extras: const EmployeeExtras(joiningDate: '2024-04-01', leavingDate: '2026-12-31', bankIfsc: 'sbin0001'),
    );
    expect(edited.name, 'Suresh Patil');
    expect(edited.extras.leavingDate, '2026-12-31');
    expect(edited.extras.bankIfsc, 'SBIN0001', reason: 'as the server writes it');
    final moved = await people.assignEmployeeDepartment(41, null);
    expect(moved.departmentId, isNull);
    expect((await people.getEmployees()).single.role, 'Setter');

    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, ['PATCH /api/employees/41', 'PATCH /api/employees/41']);
    expect(jsonDecode(server.received.last.body), {'departmentId': null});
  });

  test('a removal the server refuses keeps the person listed, red', () async {
    await people.deleteEmployee(41);
    expect(await people.getEmployees(), isEmpty);
    server
      ..reachable = true
      ..refuseRemoval = true;
    await engine.flushNow();
    expect((await people.getEmployees()).single.name, 'Suresh');
    final why = await reader.pending('local_employees', 41);
    expect(why!.state, PendingState.refused);
    expect(why.error, contains('job cards'));
  });

  test('a login waits for the person to reach the server', () async {
    final newcomer = await addPerson(3, 'Anil');
    expect(
      () => people.createEmployeeLogin(newcomer.id, email: 'a@x.in', password: 'secret12'),
      throwsA(isA<DepartmentsApiException>().having((e) => e.message, 'message', contains('still on the way'))),
    );
  });

  test('a photo picked offline goes out first; the person names its link', () async {
    final face = Uint8List.fromList(List<int>.filled(32, 7));
    final local = await GenericUploadStep.queue(
      engine,
      bytes: face,
      fileName: 'anil.jpg',
      contentType: 'image/jpeg',
    );
    final anil = await addPerson(3, 'Anil', photo: local);
    expect(anil.employeePhotoUrl, local);
    expect(FileCache.instance.peek(local), face);

    server.reachable = true;
    await engine.flushNow();
    expect(server.calls, ['POST /api/upload/generic', 'PUT /k/face', 'POST /api/employees']);
    expect(server.sent('POST /api/employees')['employeePhotoUrl'], 'https://files.test/k/face');
  });

  test('a save that cannot use the copy goes straight — but never with a '
      'picture still waiting here', () async {
    final local = await GenericUploadStep.queue(
      engine,
      bytes: Uint8List(4),
      fileName: 'x.png',
      contentType: 'image/png',
    );
    expect(
      () => people.updateEmployee(999, 3, 'Ghost', '', '', '', '', '', '', '', local, 'in-house', ''),
      throwsA(isA<StateError>()),
    );
  });

  test('…nor with a department only this computer has numbered (L26)',
      () async {
    expect(
      () => people.assignEmployeeDepartment(999, -3),
      throwsA(isA<StateError>()),
    );
    expect(
      () => people.updateEmployee(999, -3, 'Ghost', '', '', '', '', '', '', '', '', 'in-house', ''),
      throwsA(isA<StateError>()),
    );
    expect(server.calls, isEmpty);
  });
}
