import 'package:core_erp/core/widgets/app_button.dart';
import 'package:core_erp/features/vendors/data/repositories/api_vendor_repository.dart';
import 'package:core_erp/features/vendors/domain/vendor_definition.dart';
import 'package:core_erp/features/vendors/presentation/providers/vendors_provider.dart';
import 'package:core_erp/features/vendors/presentation/screens/vendors_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

// Vendor (and Client) creation as the Machine dialog is (owner, 2026-12-01:
// "the way we have the horizontal creation modal for machine master, do that
// for clients, vendor — keep it horizontal with minimal space"): cards of
// fields three to a row, photos on the right as tall as the cards, one screen
// on a laptop, Enter through every field and Enter again saves.

const _fields = [
  'vendor-name-field',
  'vendor-alias-field',
  'vendor-gst-field',
  'vendor-address-line1',
  'vendor-address-line2',
  'vendor-address-city',
  'vendor-address-district',
  'vendor-address-state',
  'vendor-address-pincode',
  'vendor-contact-field',
  'vendor-phone-field',
  'vendor-email-field',
];

Future<({VendorsProvider provider, List<VendorDefinition?> result})> _open(
  WidgetTester tester,
) async {
  // A laptop screen.
  tester.view.physicalSize = const Size(1366, 768);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final provider = VendorsProvider(
    repository: ApiVendorRepository(
      client: http.Client(),
      baseUrl: '',
      useMockResponses: true,
    ),
  );
  final result = <VendorDefinition?>[];
  await tester.pumpWidget(
    ChangeNotifierProvider<VendorsProvider>.value(
      value: provider,
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async =>
                  result.add(await VendorsScreen.openEditor(context)),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return (provider: provider, result: result);
}

Finder _key(String key) => find.byKey(ValueKey<String>(key));

void main() {
  testWidgets('horizontal, on one laptop screen; photos as tall as the cards', (
    tester,
  ) async {
    await _open(tester);
    expect(find.text('Vendor'), findsOneWidget, reason: 'the title');
    final save = tester.getRect(find.widgetWithText(AppButton, 'Create Vendor'));
    expect(save.bottom, lessThanOrEqualTo(768));
    for (final field in _fields) {
      expect(tester.getRect(_key(field)).bottom, lessThan(save.top), reason: field);
    }
    // Three to a row.
    expect(
      tester.getTopLeft(_key('vendor-name-field')).dy,
      tester.getTopLeft(_key('vendor-gst-field')).dy,
    );
    final profile = tester.getRect(_key('vendor-section-Vendor Profile'));
    final contact = tester.getRect(_key('vendor-section-Contact'));
    final photos = tester.getRect(_key('vendor-section-Photos'));
    expect(photos.left, greaterThan(profile.right), reason: 'beside, on the right');
    expect(photos.top, moreOrLessEquals(profile.top, epsilon: 0.5));
    expect(photos.bottom, moreOrLessEquals(contact.bottom, epsilon: 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Enter through every field; past the last, Enter again saves', (
    tester,
  ) async {
    final opened = await _open(tester);
    bool focused(String key) => tester
        .widget<EditableText>(
          find.descendant(of: _key(key), matching: find.byType(EditableText)),
        )
        .focusNode
        .hasFocus;
    expect(focused('vendor-name-field'), isTrue, reason: 'starts in Name');
    await tester.enterText(_key('vendor-name-field'), 'Enter Metals');
    for (final (i, field) in _fields.indexed) {
      if (field == 'vendor-address-state') {
        // A list: Enter opens it, Enter picks, Enter goes on.
        for (var k = 0; k < 3; k += 1) {
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
        }
      } else {
        expect(focused(field), isTrue, reason: field);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter); // keeps
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter); // goes on
        await tester.pumpAndSettle();
      }
      final next = i + 1 < _fields.length ? _fields[i + 1] : null;
      if (next != null && next != 'vendor-address-state') {
        expect(focused(next), isTrue, reason: 'after $field');
      }
    }
    expect(_key('vendor-enter-saves'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(opened.result.single?.name, 'Enter Metals');
    expect(
      opened.result.single?.addressParts.state,
      isNotEmpty,
      reason: 'a state picked by the keyboard',
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
