import 'package:core_erp/core/services/photo_requests.dart';
import 'package:core_erp/features/departments/data/repositories/departments_repository.dart';
import 'package:core_erp/features/departments/presentation/providers/departments_provider.dart';
import 'package:core_erp/features/departments/presentation/screens/employee_editor_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

// The employee dialog (owner, 2026-12-01): Enter through every field as the
// machine dialog does; the address in the parts a form asks for; and the
// photo, Aadhar card and PAN card each from the phone or this PC.

Future<(DepartmentsProvider, PhotoRequestsProvider)> _open(
  WidgetTester tester,
) async {
  tester.view.physicalSize = const Size(1400, 1100);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final departments = DepartmentsProvider(
    repository: DepartmentsRepository(useMockResponses: true),
  );
  final requests = PhotoRequestsProvider(
    repository: PhotoRequestRepository(
      baseUrl: 'http://x',
      useMockResponses: true,
    ),
    listen: false,
  );
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<DepartmentsProvider>.value(value: departments),
        ChangeNotifierProvider<PhotoRequestsProvider>.value(value: requests),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  EmployeeEditorDialog.open(context, departmentId: 1),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return (departments, requests);
}

Finder _key(String key) => find.byKey(ValueKey<String>(key));

bool _focused(WidgetTester tester, String key) => tester
    .widget<EditableText>(
      find.descendant(of: _key(key), matching: find.byType(EditableText)),
    )
    .focusNode
    .hasFocus;

void main() {
  testWidgets('the address is asked in its parts, and saved in them', (
    tester,
  ) async {
    final (departments, _) = await _open(tester);
    expect(find.text('House / Flat No., Building'), findsOneWidget);
    expect(find.text('Street, Area / Locality'), findsOneWidget);
    expect(find.text('City / Town / Village'), findsOneWidget);
    expect(find.text('District'), findsOneWidget);
    expect(find.text('PIN Code'), findsOneWidget);

    await tester.enterText(_key('employee-name-field'), 'Ravi');
    await tester.enterText(_key('employee-address-line1'), '12 Shanti Niwas');
    await tester.enterText(_key('employee-address-line2'), 'MG Road');
    await tester.enterText(_key('employee-address-city'), 'Pune');
    await tester.enterText(_key('employee-address-district'), 'Pune');
    // State: a list of the states, typed to narrow it.
    await tester.tap(_key('employee-address-state'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Mahara');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Maharashtra').last);
    await tester.pumpAndSettle();
    // Digits only, six at most.
    await tester.enterText(_key('employee-address-pincode'), '41a10015');
    await tester.pump();
    expect(
      tester
          .widget<EditableText>(
            find.descendant(
              of: _key('employee-address-pincode'),
              matching: find.byType(EditableText),
            ),
          )
          .controller
          .text,
      '411001',
    );

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final saved = departments.lastUpsertedEmployee!;
    expect(saved.addressParts.city, 'Pune');
    expect(saved.addressParts.pincode, '411001');
    expect(
      saved.address,
      '12 Shanti Niwas, MG Road, Pune, Pune, Maharashtra - 411001',
    );
  });

  testWidgets('Enter through the fields, starting in the name', (
    tester,
  ) async {
    await _open(tester);
    expect(_focused(tester, 'employee-name-field'), isTrue);
    const order = [
      'employee-name-field',
      'employee-role-field',
      'employee-phone-field',
      'employee-email-field',
      'employee-address-line1',
      'employee-address-line2',
      'employee-address-city',
      'employee-address-district',
    ];
    for (final (i, key) in order.indexed) {
      expect(_focused(tester, key), isTrue, reason: key);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter); // keeps
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter); // goes on
      await tester.pumpAndSettle();
      if (i + 1 < order.length) {
        expect(_focused(tester, order[i + 1]), isTrue, reason: 'after $key');
      }
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('each photo slot: take on phone, or upload from the PC; the '
      'phone saves a new employee first', (tester) async {
    final (departments, requests) = await _open(tester);
    for (final slot in ['photo', 'Aadhar Card', 'PAN Card']) {
      expect(_key('employee-photo-slot-$slot-phone'), findsOneWidget);
      expect(_key('employee-photo-slot-$slot-pc'), findsOneWidget);
    }
    expect(find.text('Take on phone'), findsNWidgets(3));
    expect(find.text('Upload from PC'), findsNWidgets(3));

    await tester.enterText(_key('employee-name-field'), 'Sunil');
    await tester.tap(_key('employee-photo-slot-Aadhar Card-phone'));
    await tester.pumpAndSettle();
    final id = departments.lastUpsertedEmployee?.id;
    expect(id, isNotNull, reason: 'saved, so the phone has a record');
    expect(
      requests.pendingFor('employee', '$id', documentTitle: 'Aadhar Card'),
      isNotNull,
    );
    expect(_key('employee-photo-slot-Aadhar Card-waiting'), findsOneWidget);

    // Taken back: the slot is open again.
    await tester.tap(find.text('Take it back'));
    await tester.pumpAndSettle();
    expect(_key('employee-photo-slot-Aadhar Card-waiting'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
