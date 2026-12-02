import 'package:core_erp/core/widgets/soft_master_data.dart';
import 'package:core_erp/features/vendors/data/repositories/api_vendor_repository.dart';
import 'package:core_erp/features/vendors/domain/vendor_inputs.dart';
import 'package:core_erp/features/vendors/presentation/providers/vendors_provider.dart';
import 'package:core_erp/features/vendors/presentation/screens/vendors_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

// Vendor groups (owner, 2026-12-02): the Vendors page is bands like the
// Units page — Raw material vendors, the shop's own groups, Ungrouped — and
// a group is made or changed in a dialog with a members list (×) and an
// available list (+).

Finder _key(String key) => find.byKey(ValueKey<String>(key));

Future<VendorsProvider> _mount(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1600, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final repo = ApiVendorRepository(
    client: http.Client(),
    baseUrl: '',
    useMockResponses: true,
  );
  final provider = VendorsProvider(repository: repo);
  await provider.createVendor(
    const CreateVendorInput(name: 'Alpha Steel', suppliesRawMaterial: true),
  );
  await provider.createVendor(const CreateVendorInput(name: 'Beta Boxes'));
  await provider.createVendor(const CreateVendorInput(name: 'Gamma Paints'));
  await provider.initialize();
  await tester.pumpWidget(
    ChangeNotifierProvider<VendorsProvider>.value(
      value: provider,
      child: const MaterialApp(home: Scaffold(body: VendorsScreen())),
    ),
  );
  await tester.pumpAndSettle();
  return provider;
}

void main() {
  setUp(ApiVendorRepository.debugResetMockStore);

  testWidgets('vendors are banded: raw material, then ungrouped', (tester) async {
    await _mount(tester);
    expect(_key('vendor-section-raw-material'), findsOneWidget);
    expect(_key('vendor-section-ungrouped'), findsOneWidget);
    expect(find.text('Raw material vendors'), findsOneWidget);
    expect(find.text('Alpha Steel'), findsOneWidget);
    expect(find.text('Beta Boxes'), findsOneWidget);
  });

  testWidgets('New Group: name it, add two with +, take one back with ×, save; the band appears',
      (tester) async {
    final provider = await _mount(tester);
    await tester.tap(_key('vendors-new-group'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('vendor-group-name-field'), 'Packaging');
    final beta = provider.vendors.firstWhere((v) => v.name == 'Beta Boxes').id;
    final gamma = provider.vendors.firstWhere((v) => v.name == 'Gamma Paints').id;
    await tester.tap(_key('vendor-group-add-$beta'));
    await tester.pump();
    await tester.tap(_key('vendor-group-add-$gamma'));
    await tester.pump();
    expect(_key('vendor-group-member-$beta'), findsOneWidget);
    expect(_key('vendor-group-member-$gamma'), findsOneWidget);
    await tester.tap(_key('vendor-group-member-$gamma'));
    await tester.pump();
    expect(_key('vendor-group-member-$gamma'), findsNothing);
    expect(_key('vendor-group-add-$gamma'), findsOneWidget, reason: 'back in Available');

    await tester.tap(_key('vendor-group-save'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    final group = provider.groups.single;
    expect(group.name, 'Packaging');
    expect(provider.vendors.firstWhere((v) => v.id == beta).vendorGroupId, group.id);
    expect(provider.vendors.firstWhere((v) => v.id == gamma).vendorGroupId, isNull);
    expect(_key('vendor-section-group-${group.id}'), findsOneWidget);
    expect(find.text('Packaging'), findsOneWidget);
  });

  testWidgets('a group is edited and deleted from its band; its vendors stay', (tester) async {
    final provider = await _mount(tester);
    final beta = provider.vendors.firstWhere((v) => v.name == 'Beta Boxes').id;
    expect(await provider.saveGroup(name: 'Packaging', vendorIds: [beta]), isNull);
    await tester.pumpAndSettle();
    final group = provider.groups.single;

    await tester.tap(_key('vendor-group-edit-${group.id}'));
    await tester.pumpAndSettle();
    expect(find.text('Edit Vendor Group'), findsOneWidget);
    expect(_key('vendor-group-member-$beta'), findsOneWidget);
    await tester.enterText(_key('vendor-group-name-field'), 'Cartons');
    await tester.tap(_key('vendor-group-save'));
    await tester.pumpAndSettle();
    expect(provider.groups.single.name, 'Cartons');

    await tester.tap(_key('vendor-group-delete-${group.id}'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(provider.groups, isEmpty);
    expect(provider.vendors.firstWhere((v) => v.id == beta).vendorGroupId, isNull);
    expect(find.text('Beta Boxes'), findsOneWidget, reason: 'still listed, ungrouped');
  });

  testWidgets('a vendor is filed under a group from its editor', (tester) async {
    final provider = await _mount(tester);
    expect(await provider.saveGroup(name: 'Packaging', vendorIds: const []), isNull);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add Vendor'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('vendor-name-field'), 'Delta Tapes');
    await tester.tap(_key('vendor-group-field'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Packaging').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create Vendor'));
    await tester.pumpAndSettle();
    final delta = provider.vendors.firstWhere((v) => v.name == 'Delta Tapes');
    expect(delta.vendorGroupId, provider.groups.single.id);
    expect(
      find.descendant(
        of: find.ancestor(of: find.text('Delta Tapes'), matching: find.byType(SoftMasterRow)),
        matching: find.text('Edit'),
      ),
      findsOneWidget,
      reason: 'listed under its band',
    );
  });
}
