import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:core_erp/core/services/party_import_service.dart';
import 'package:core_erp/core/widgets/party_import_dialog.dart';
import 'package:core_erp/features/action_center/data/action_center_repository.dart';
import 'package:core_erp/features/action_center/presentation/providers/action_center_provider.dart';
import 'package:core_erp/features/action_center/presentation/screens/action_center_screen.dart';
import 'package:core_erp/features/auth/presentation/providers/auth_provider.dart';
import 'package:core_erp/features/clients/data/repositories/api_client_repository.dart';
import 'package:core_erp/features/clients/domain/client_inputs.dart';
import 'package:core_erp/features/clients/presentation/providers/clients_provider.dart';
import 'package:core_erp/features/departments/data/repositories/departments_repository.dart';
import 'package:core_erp/features/departments/presentation/providers/departments_provider.dart';
import 'package:core_erp/features/vendors/data/repositories/api_vendor_repository.dart';
import 'package:core_erp/features/vendors/domain/vendor_inputs.dart';
import 'package:core_erp/features/vendors/presentation/providers/vendors_provider.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

// Owner, 2026-12-08: "show a progress bar x/y imported for client and vendor.
// also gst number can turn out same if address are different. we are a
// manufactoring inventory software. just show the error in action center.
// don't haul the import for those rows".

const _gst = '27AAACA1234A1Z5';

class _Auth extends AuthProvider {
  _Auth() : super(baseUrl: 'http://localhost:0', demoMode: true);

  @override
  bool can(String permission) => true;

  @override
  Future<void> refreshDeleteRequests() async {}
}

void main() {
  group('one GST, many addresses', () {
    test(
      'clients: a branch elsewhere is fine; the same address is not',
      () async {
        final repo = ApiClientRepository(useMockResponses: true);
        final p = ClientsProvider(repository: repo);
        await p.refresh();
        final created = await p.createClient(
          const CreateClientInput(
            name: 'Acme Pune',
            gstNumber: _gst,
            address: 'Plot 4, MIDC Bhosari, Pune',
          ),
        );
        expect(created, isNotNull);

        final branch = p.checkDuplicate(
          name: 'Acme Nashik',
          gstNumber: _gst,
          address: 'Gala 9, Satpur, Nashik',
        );
        expect(branch.blockingDuplicate, isFalse);

        final same = p.checkDuplicate(
          name: 'Acme Pune 2',
          gstNumber: _gst.toLowerCase(),
          address: 'plot 4 midc bhosari pune',
        );
        expect(same.blockingDuplicate, isTrue);
        expect(same.warning, ClientDuplicateWarning.gstOnly);

        // The in-app mock store agrees with the server.
        expect(
          await p.createClient(
            const CreateClientInput(
              name: 'Acme Nashik',
              gstNumber: _gst,
              address: 'Gala 9, Satpur, Nashik',
            ),
          ),
          isNotNull,
        );
      },
    );

    test('vendors: the same rule', () async {
      final p = VendorsProvider(
        repository: ApiVendorRepository(
          client: http.Client(),
          baseUrl: 'http://localhost:0',
          useMockResponses: true,
        ),
      );
      await p.refresh();
      await p.createVendor(
        const CreateVendorInput(
          name: 'Steel Co Pune',
          gstNumber: _gst,
          address: 'Chakan, Pune',
        ),
      );
      expect(
        p
            .checkDuplicate(
              name: 'Steel Co Rajkot',
              gstNumber: _gst,
              address: 'Aji GIDC, Rajkot',
            )
            .blockingDuplicate,
        isFalse,
      );
      expect(
        p
            .checkDuplicate(
              name: 'Steel Co 2',
              gstNumber: _gst,
              address: 'CHAKAN,  PUNE',
            )
            .blockingDuplicate,
        isTrue,
      );
      expect(
        p.checkDuplicate(name: 'steel co pune', gstNumber: '').warning,
        VendorDuplicateWarning.nameOnly,
        reason: 'the name stays unique',
      );
    });
  });

  testWidgets('progress counts up, a failed row is passed over and filed', (
    tester,
  ) async {
    const csv =
        'Name *,Alias,GST Number,Address\n'
        'Acme,,,Pune\n'
        'Borewell,,,Nashik\n'
        'Crane,,,Rajkot\n'
        'Bad GST Co,,123,\n';
    final file = XFile.fromData(
      Uint8List.fromList(utf8.encode(csv)),
      name: 'Client-sales.csv',
      path: '/tmp/Client-sales.csv',
    );
    final saves = <String, Completer<String?>>{};
    List<PartyImportProblem>? filed;
    String? filedFrom;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => PartyImportDialog(
                  kind: PartyKind.client,
                  existingNames: const [],
                  onImportRow: (values) {
                    final c = Completer<String?>();
                    saves[values['name']!] = c;
                    return c.future;
                  },
                  onProblems: (fileName, problems) async {
                    filedFrom = fileName;
                    filed = problems;
                    return true;
                  },
                  pickFileForTest: () async => file,
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose filled file'));
    await tester.pump();
    await tester.pump();
    expect(find.text('3 ready to import.'), findsOneWidget);

    await tester.tap(find.text('Import 3'));
    await tester.pump();
    const progressText = ValueKey<String>('party-import-progress-text');
    expect(find.byKey(const ValueKey('party-import-progress')), findsOne);
    expect(find.byKey(progressText), findsOneWidget);
    expect(find.text('0 / 3 imported'), findsOneWidget);

    saves['Acme']!.complete(null);
    await tester.pump();
    await tester.pump();
    expect(find.text('1 / 3 imported'), findsOneWidget);
    var bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, closeTo(1 / 3, 1e-9));

    // The server refuses Borewell: the import goes on to Crane.
    saves['Borewell']!.complete('A client with the same name already exists.');
    await tester.pump();
    await tester.pump();
    expect(find.text('1 / 3 imported · 1 not saved'), findsOneWidget);
    bar = tester.widget(find.byType(LinearProgressIndicator));
    expect(bar.value, closeTo(2 / 3, 1e-9));

    saves['Crane']!.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('2 / 3 imported · 1 not saved'), findsOneWidget);
    expect(find.text('2 of 3 imported.'), findsOneWidget);

    // The refused row and the row the file check left out both reach the
    // Action Center, in sheet order.
    expect(filedFrom, 'Client-sales.csv');
    expect(
      [for (final p in filed!) p.line],
      [
        'Row 3 (Borewell): A client with the same name already exists.',
        'Row 5 (Bad GST Co): GST number should be 15 characters (got 3).',
      ],
    );
    expect(find.textContaining('listed in the Action Center'), findsOneWidget);
  });

  testWidgets('the Action Center lists import problems and dismisses them', (
    tester,
  ) async {
    final repo = ActionCenterRepository(baseUrl: 'http://localhost:0');
    final ac = ActionCenterProvider(repository: repo);
    final departments = DepartmentsProvider(
      repository: DepartmentsRepository(useMockResponses: true),
      followServer: false,
    );
    await tester.runAsync(
      () => ac.recordImportProblems(
        kind: 'vendors',
        fileName: 'Purchase Creditors.xlsx',
        problems: const [
          PartyImportProblem(
            rowNumber: 7,
            partyName: 'Crane Steel',
            error: 'A vendor with the same name already exists.',
          ),
          PartyImportProblem(rowNumber: 9, partyName: 'Dyna', error: 'Bad PIN'),
        ],
      ),
    );
    expect(ac.importProblems, hasLength(2));

    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ActionCenterProvider>.value(value: ac),
          ChangeNotifierProvider<AuthProvider>.value(value: _Auth()),
          ChangeNotifierProvider<DepartmentsProvider>.value(value: departments),
        ],
        child: const MaterialApp(home: Scaffold(body: ActionCenterScreen())),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(seconds: 1)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Import Problems'));
    await tester.pumpAndSettle();
    expect(find.text('Crane Steel'), findsOneWidget);
    expect(
      find.text('A vendor with the same name already exists.'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Vendor import · Purchase Creditors.xlsx · row 7'),
      findsOneWidget,
    );

    await tester.tap(find.text('Dismiss').first);
    await tester.pumpAndSettle();
    expect(ac.importProblems, hasLength(1));

    await tester.tap(
      find.byKey(const ValueKey<String>('import-problems-dismiss-all')),
    );
    await tester.pumpAndSettle();
    expect(ac.importProblems, isEmpty);
    expect(find.text('No import problems'), findsOneWidget);
  });
}
