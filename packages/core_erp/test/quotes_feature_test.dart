import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/core/database/local_database_helper.dart';
import 'package:core_erp/core/sync/generic_upload_step.dart';
import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/features/clients/data/repositories/api_client_repository.dart';
import 'package:core_erp/features/clients/presentation/providers/clients_provider.dart';
import 'package:core_erp/features/quotes/data/quote_repository.dart';
import 'package:core_erp/features/quotes/domain/quote_models.dart';
import 'package:core_erp/features/quotes/presentation/providers/quotes_provider.dart';
import 'package:core_erp/features/quotes/presentation/screens/quotes_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('ApiQuoteRepository demo CRUD and idempotent conversion round-trip', () async {
    final repo = ApiQuoteRepository(useMockResponses: true);
    final key = await repo.uploadCadFile(
      bytes: Uint8List.fromList([1, 2, 3, 4]),
      fileName: 'housing.stl',
      contentType: 'model/stl',
    );
    expect(key, contains('housing.stl'));

    final created = await repo.createQuote(
      QuoteSaveInput(
        clientId: 10,
        clientName: 'Acme Robotics',
        lines: <QuoteLine>[
          QuoteLine(
            title: 'Housing Block',
            cadFileKey: key,
            cadFileName: 'housing.stl',
            cadFormat: 'STL',
            cadBounds: const {'xMm': 80, 'yMm': 60, 'zMm': 30},
            materialName: 'Al 6061-T6',
            machineId: 2,
            machineName: 'VMC-1',
            routeSteps: const <QuoteRouteStep>[
              QuoteRouteStep(seq: 1, stageName: 'CNC Machining', machineId: 2, machineName: 'VMC-1'),
              QuoteRouteStep(seq: 2, stageName: 'Deburr & QC'),
            ],
            quantity: 5,
            unitPrice: 400,
            setupFee: 500,
          ),
        ],
      ),
    );
    expect(created.totalAmount, 2500);
    expect(created.lines.single.boundsLabel, '80.0 × 60.0 × 30.0 mm');

    final sent = await repo.updateStatus(created.id, QuoteStatus.sent);
    expect(sent.status, QuoteStatus.sent);

    final conv = await repo.convertToOrder(created.id, poNumber: 'PO-9');
    expect(conv.alreadyConverted, isFalse);
    expect(conv.quote.isConverted, isTrue);

    final conv2 = await repo.convertToOrder(created.id);
    expect(conv2.alreadyConverted, isTrue);
  });

  test('LocalFirstQuoteRepository queues CAD upload and quote offline', () async {
    sqfliteFfiInit();
    final replicaDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final s in LocalDatabaseHelper.schemaStatements) {
      await replicaDb.execute(s);
    }
    for (final t in LocalDatabaseHelper.additiveTables) {
      for (final s in t.statements) {
        await replicaDb.execute(s);
      }
    }
    final dir = await Directory.systemTemp.createTemp('quotes_outbox_test_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final store = await OutboxStore.openAt(
      '${dir.path}/outbox.db',
      factory: databaseFactoryFfi,
    );

    final fakeClient = MockClient((req) async {
      if (req.url.path == '/api/upload/generic') {
        return http.Response(
          jsonEncode({
            'success': true,
            'intent': {
              'upload': {
                'objectKey': 'generic/1/flange.stl',
                'uploadUrl': 'http://localhost:8080/api/assets/local/generic/1/flange.stl',
                'headers': {'Content-Type': 'model/stl'},
                'viewUrl': 'http://localhost:8080/api/assets/local/generic/1/flange.stl',
              },
            },
          }),
          200,
        );
      }
      if (req.url.path == '/api/assets/local/generic/1/flange.stl' && req.method == 'PUT') {
        return http.Response(jsonEncode({'success': true}), 200);
      }
      if (req.url.path == '/api/quotes' && req.method == 'POST') {
        final decoded = jsonDecode(req.body) as Map<String, dynamic>;
        expect(decoded['lines'][0]['cadFileKey'], 'generic/1/flange.stl');
        return http.Response(
          jsonEncode({
            'success': true,
            'quote': {
              ...decoded,
              'id': 42,
              'quoteNo': 'QT-2026-0042',
              'clientName': 'Acme Robotics',
              'status': 'draft',
              'totalAmount': 1200,
              'lineCount': 1,
            },
          }),
          201,
        );
      }
      return http.Response('{"success":false}', 404);
    });

    final engine = OutboxSyncEngine(
      store: store,
      client: fakeClient,
      uploadClient: fakeClient,
      baseUrl: 'http://localhost:8080',
      mediaYieldDelay: Duration.zero,
      runners: <String, OutboxRunner>{
        GenericUploadStep.operationType: GenericUploadStep.run,
      },
    );
    addTearDown(engine.dispose);
    final repo = LocalFirstQuoteRepository(
      remote: ApiQuoteRepository(client: fakeClient, useMockResponses: false),
      replica: () async => replicaDb,
      isHydrated: () => true,
      outbox: () => engine,
    );

    final placeholder = await repo.uploadCadFile(
      bytes: Uint8List.fromList([5, 6, 7]),
      fileName: 'flange.stl',
      contentType: 'model/stl',
    );
    expect(OutboxSyncEngine.isLocalFile(placeholder), isTrue);

    final offlineQuote = await repo.createQuote(
      QuoteSaveInput(
        clientId: 7,
        clientName: 'Acme Robotics',
        lines: <QuoteLine>[
          QuoteLine(
            title: 'Flange',
            cadFileKey: placeholder,
            cadFileName: 'flange.stl',
            cadFormat: 'STL',
            quantity: 2,
            unitPrice: 600,
          ),
        ],
      ),
    );
    expect(offlineQuote.id < 0, isTrue);

    // Reading back while queued preserves the cached CAD bytes!
    final cachedBytes = await repo.fetchCadBytes(objectKey: placeholder);
    expect(cachedBytes, Uint8List.fromList([5, 6, 7]));

    await engine.drain();
    final unsettled = await engine.store.unsettled();
    expect(unsettled, isEmpty);

    await replicaDb.close();
    await store.db.close();
  });

  testWidgets('QuotesScreen opens empty workspace and creates a new quote form', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final quotesProvider = QuotesProvider(repository: ApiQuoteRepository(useMockResponses: true));
    final clientsProvider = ClientsProvider(repository: ApiClientRepository(useMockResponses: true));
    await clientsProvider.initialize();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: quotesProvider),
          ChangeNotifierProvider.value(value: clientsProvider),
        ],
        child: const MaterialApp(
          home: QuotesScreen(
            machines: <QuoteMachineOption>[
              QuoteMachineOption(id: 1, name: 'VMC-3Axis'),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Quote Straight from a 3D File'), findsOneWidget);
    await tester.tap(find.text('Blank Quote'));
    await tester.pumpAndSettle();

    expect(find.text('New CNC Quote'), findsOneWidget);
    expect(find.text('Save Quote'), findsOneWidget);
    expect(find.text('Quoted Parts (1)'), findsOneWidget);
  });
}
