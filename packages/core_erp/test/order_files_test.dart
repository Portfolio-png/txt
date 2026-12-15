import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/core/sync/generic_upload_step.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/features/work_orders/data/work_order_repository.dart';
import 'package:core_erp/features/work_orders/domain/work_order_models.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/cnc_order_part_panel.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/order_files_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Remote implements WorkOrderRepository {
  final List<WorkOrderIntake> taken = <WorkOrderIntake>[];
  final List<String?> programs = <String?>[];

  static final WorkOrderRecord _made = WorkOrderRecord(
    id: 1,
    woNo: 'WO-1',
    orderNo: 'ORD-1',
    orderItemId: 1,
    itemId: 1,
    itemName: 'A',
    targetQty: 5,
  );

  @override
  Future<WorkOrderRecord> intakeOrder(WorkOrderIntake intake) async {
    taken.add(intake);
    return _made;
  }

  @override
  Future<WorkOrderRecord> updateDetails(
    int id, {
    String? programFileKey,
    String? programFileName,
    String? cadFileKey,
    String? cadFileName,
    String? poNumber,
    String? poDate,
  }) async {
    programs.add(programFileKey);
    return _made;
  }

  @override
  Future<List<OrderFileRecord>> orderFiles(String orderNo) async => const [
    OrderFileRecord(
      id: 8,
      sectionId: 1,
      sectionName: 'G code',
      fileKey: 'generic/a.nc',
      fileName: 'a.nc',
      sizeBytes: 2048,
    ),
    OrderFileRecord(
      sectionId: 2,
      sectionName: 'Quotes',
      fileKey: 'generic/b.docx',
      fileName: 'b.docx',
      sizeBytes: 10,
    ),
  ];

  /// Quotes was deleted since: the order still shows its file in it.
  @override
  Future<List<OrderFileSection>> fileSections() async => const [
    OrderFileSection(id: 1, name: 'G code'),
    OrderFileSection(id: 3, name: '3D files'),
  ];

  final List<OrderFileRecord> added = <OrderFileRecord>[];

  @override
  Future<List<OrderFileRecord>> addOrderFiles(
    String orderNo,
    List<OrderFileRecord> files,
  ) async {
    if (files.single.fileName == 'refused.step') {
      throw StateError('refused.step is in that folder already.');
    }
    added.addAll(files);
    return [
      ...await orderFiles(orderNo),
      for (final f in files)
        OrderFileRecord(
          id: 20,
          sectionId: f.sectionId,
          fileKey: f.fileKey,
          fileName: f.fileName,
        ),
    ];
  }

  @override
  Future<String> renameOrderFile(int id, String name) async {
    if (id != 8) throw StateError('That file is not there any more.');
    return '$name.nc';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // A file picked for an order goes into the queue and is known here by a
  // placeholder; the order goes straight to the server. Work order 11 of the
  // test shop was saved under such a placeholder, and no other computer could
  // open its file.
  group('a file is sent before the order that names it', () {
    late Database db;
    late OutboxSyncEngine engine;
    late _Remote remote;
    late LocalFirstWorkOrderRepository repo;
    var online = true;
    var refused = false;

    setUp(() async {
      sqfliteFfiInit();
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      for (final statement in OutboxStore.schemaStatements) {
        await db.execute(statement);
      }
      online = true;
      refused = false;
      final client = MockClient((req) async {
        if (!online) throw const SocketException('no network');
        if (refused) {
          return http.Response('{"success":false,"error":"Too large"}', 413);
        }
        if (req.url.path == '/api/upload/generic') {
          final name = (jsonDecode(req.body) as Map)['fileName'];
          return http.Response(
            jsonEncode({
              'success': true,
              'intent': {
                'upload': {
                  'uploadUrl': 'http://srv/put/$name',
                  'objectKey': 'generic/$name',
                  'viewUrl': 'http://srv/view/$name',
                  'headers': <String, String>{},
                },
              },
            }),
            201,
          );
        }
        return http.Response('', 200);
      });
      engine = OutboxSyncEngine(
        store: OutboxStore(db),
        client: client,
        uploadClient: client,
        baseUrl: 'http://srv',
        runners: const {GenericUploadStep.operationType: GenericUploadStep.run},
      );
      remote = _Remote();
      repo = LocalFirstWorkOrderRepository(
        remote: remote,
        replica: () async => null,
        isHydrated: () => false,
        outbox: () => engine,
      );
    });

    tearDown(() async {
      engine.dispose();
      await db.close();
    });

    Future<String> pick(String name) => GenericUploadStep.queue(
      engine,
      bytes: Uint8List.fromList(utf8.encode('file $name')),
      fileName: name,
      contentType: 'application/octet-stream',
      asObjectKey: true,
    );

    WorkOrderIntake order(String key) => WorkOrderIntake(
      clientId: 1,
      quantity: 5,
      parts: [
        WorkOrderIntakePart(
          quantity: 5,
          cadFileKey: key,
          cadFileName: 'a.step',
        ),
      ],
      files: [
        OrderFileRecord(sectionId: 1, fileKey: key, fileName: 'a.step'),
        const OrderFileRecord(
          sectionId: 2,
          fileKey: 'generic/old.pdf',
          fileName: 'old.pdf',
        ),
      ],
    );

    test('the order names the file as the server knows it', () async {
      final key = await pick('a.step');
      expect(OutboxSyncEngine.isLocalFile(key), isTrue);
      await repo.intakeOrder(order(key));
      final sent = remote.taken.single;
      expect(sent.parts.single.cadFileKey, 'generic/a.step');
      expect(sent.parts.single.quantity, 5);
      expect(sent.files.map((f) => f.fileKey), [
        'generic/a.step',
        'generic/old.pdf',
      ]);

      await repo.updateDetails(
        1,
        programFileKey: await pick('a.nc'),
        programFileName: 'a.nc',
      );
      expect(remote.programs, ['generic/a.nc']);
    });

    test(
      'with no connection the order waits, and is taken once there is one',
      () async {
        online = false;
        final key = await pick('a.step');
        await expectLater(
          repo.intakeOrder(order(key)),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('a.step has not reached the server yet'),
            ),
          ),
        );
        expect(remote.taken, isEmpty);
        online = true;
        await repo.intakeOrder(order(key));
        expect(remote.taken.single.files.first.fileKey, 'generic/a.step');
      },
    );

    test('a file the server does not take is named', () async {
      refused = true;
      final key = await pick('a.step');
      await expectLater(
        repo.intakeOrder(order(key)),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            startsWith('The server did not take a.step'),
          ),
        ),
      );
      expect(remote.taken, isEmpty);
    });
  });

  testWidgets('an order that was taken shows its files by section, and one is '
      'looked at among them', (tester) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final remote = _Remote();
    final jobs = WorkOrdersProvider(repository: remote);
    addTearDown(jobs.dispose);
    var reachable = false;
    var picking = 'lid.step';
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: jobs,
        child: MaterialApp(
          home: Scaffold(
            body: SavedOrderFiles(
              orderNo: 'F-1',
              fetch: (key) async => reachable
                  ? Uint8List.fromList(utf8.encode('%\nO7 (A)\nG1 X1\nM30\n%'))
                  : null,
              uploadFile:
                  ({
                    required bytes,
                    required fileName,
                    required contentType,
                  }) async => 'generic/$fileName',
              pickFiles: (label, extensions, {many = false}) async => [
                PickedOrderFile(
                  name: picking,
                  bytes: Uint8List.fromList(utf8.encode('solid x\nendsolid')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('G code'), findsOneWidget);
    expect(find.text('Quotes'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('order_file_remove_a.nc')),
      findsNothing,
      reason: 'looked at, not changed',
    );
    await tester.tap(find.byKey(const ValueKey<String>('order_file_a.nc')));
    await tester.pump();
    await tester.pump();
    expect(find.text('It could not be read from the server'), findsOneWidget);
    reachable = true;
    await tester.tap(find.byKey(const ValueKey<String>('order_file_retry')));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('O7'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('order_file_b.docx')));
    await tester.pump();
    await tester.pump();
    expect(find.text('No preview · 10 B'), findsOneWidget);

    // A file is called something else from here on.
    await tester.tap(
      find.byKey(const ValueKey<String>('order_file_name_a.nc')),
    );
    await tester.pump();
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey<String>('rename_field')),
      'Side B',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.pump();
    expect(find.text('Side B.nc'), findsOneWidget);

    // A file that came later goes into its folder and is kept at once.
    Future<void> add() async {
      await tester.runAsync(() async {
        await tester.tap(
          find.byKey(const ValueKey<String>('order_section_add_3D files')),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      await tester.pump();
    }

    await add();
    expect(remote.added.map((f) => (f.sectionId, f.fileName)), [
      (3, 'lid.step'),
    ]);
    expect(find.text('lid.step'), findsOneWidget);
    picking = 'refused.step';
    await add();
    expect(find.text('refused.step'), findsNothing, reason: 'not kept');
    expect(
      find.text(
        'refused.step was not added. refused.step is in that folder already.',
      ),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
  });
}
