import 'package:core_erp/features/vendors/data/repositories/api_vendor_repository.dart';
import 'package:core_erp/features/vendors/domain/vendor_definition.dart';
import 'package:core_erp/features/vendors/domain/vendor_inputs.dart';
import 'package:core_erp/features/vendors/presentation/providers/vendors_provider.dart';
import 'package:core_erp/features/vendors/presentation/screens/vendors_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

// Suppliers (owner, 2026-12-23): a master of its own, "similar to vendors".
// The same companies as Vendors: Suppliers lists the vendors ticked "Raw
// material vendor", and a supplier added there is a vendor with that tick.

Finder _key(String key) => find.byKey(ValueKey<String>(key));

VendorsProvider _provider() => VendorsProvider(
  repository: ApiVendorRepository(
    client: http.Client(),
    baseUrl: '',
    useMockResponses: true,
  ),
);

Future<VendorsProvider> _mount(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1600, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final provider = _provider();
  await provider.createVendor(
    const CreateVendorInput(name: 'Alpha Steel', suppliesRawMaterial: true),
  );
  await provider.createVendor(const CreateVendorInput(name: 'Beta Boxes'));
  await provider.initialize();
  await tester.pumpWidget(
    ChangeNotifierProvider<VendorsProvider>.value(
      value: provider,
      child: const MaterialApp(
        home: Scaffold(body: VendorsScreen(suppliers: true)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return provider;
}

Checkbox _tick(WidgetTester tester, String key) => tester.widget<Checkbox>(
  find.descendant(of: _key(key), matching: find.byType(Checkbox)),
);

void main() {
  setUp(ApiVendorRepository.debugResetMockStore);

  testWidgets('Suppliers lists only the raw material vendors', (tester) async {
    await _mount(tester);
    expect(find.text('Suppliers'), findsWidgets);
    expect(find.text('Alpha Steel'), findsOneWidget);
    expect(find.text('Beta Boxes'), findsNothing);
    expect(_key('suppliers-add'), findsOneWidget);
    expect(_key('vendors-add'), findsNothing);
    expect(
      _key('vendors-delete-all'),
      findsNothing,
      reason: 'Delete all would delete every vendor',
    );
  });

  testWidgets('a new supplier starts ticked as a raw material vendor', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    VendorDefinition? saved;
    await tester.pumpWidget(
      ChangeNotifierProvider<VendorsProvider>.value(
        value: _provider(),
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: VendorsScreen.editorPanel(
                onSaved: (v) => saved = v,
                onCancel: () {},
                asSupplier: true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Supplier'), findsOneWidget);
    expect(
      find.textContaining('Supplier name', findRichText: true),
      findsWidgets,
    );
    expect(_tick(tester, 'vendor_supplies_raw_material').value, isTrue);

    await tester.enterText(find.byType(TextField).first, 'Gamma Rods');
    await tester.pump();
    final create = find.text('Create Supplier').last;
    await tester.ensureVisible(create);
    await tester.tap(create);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(saved, isNotNull, reason: 'the supplier should save');
    expect(saved!.suppliesRawMaterial, isTrue);
    await tester.pump(const Duration(seconds: 5));
  });
}
