import 'package:challan_mobile/screens/purchase_wizard_screens.dart';
import 'package:core_erp/features/delivery_challans/domain/delivery_challan.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// P3: a challan saved on the phone and not sent has no number and no line on
// the server. Its sheet tags used to be minted on "Pending upload" and saved
// against the temp id; now printing is shown, disabled, with the reason.
void main() {
  testWidgets('a pending challan shows Print all disabled, with why', (tester) async {
    final challan = DeliveryChallan.fromJson(<String, dynamic>{
      'id': -3,
      'type': 'reception',
      'challanNo': 'Pending upload',
      'status': 'draft',
      'date': '2026-12-09',
      'orderIds': <dynamic>[],
      'items': <dynamic>[
        <String, dynamic>{'id': -1, 'particulars': 'CRCA sheet 1.2', 'quantityPcs': '4'},
      ],
    }).copyWith(outboxState: 'pending');

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PurchaseDoneStep(challan: challan, onFinish: () {})),
    ));
    await tester.tap(find.text('CRCA sheet 1.2'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Print them from the Challan Book once it is sent'), findsOneWidget);
    final printAll = tester.widget<TextButton>(
      find.ancestor(of: find.text('Print all'), matching: find.byWidgetPredicate((w) => w is TextButton)),
    );
    expect(printAll.onPressed, isNull, reason: 'drawn, but disabled');
  });
}
