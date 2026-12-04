import 'package:core_erp/sheet/sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Owner, 2026-12-04: "I used the mouse to save the company, now when I use
// Enter or Tab it doesn't open up the next entry." A saved step locks its
// fields, which dropped the cursor out of the sheet. A Save clicked with the
// mouse now goes on to the next step as the "Save X?" prompt does.

void main() {
  late bool locked;
  late FocusNode companyFocus;
  late FocusNode personFocus;
  late FocusNode elsewhere;
  late SheetFlow flow;

  setUp(() {
    locked = false;
    companyFocus = FocusNode(debugLabel: 'company');
    personFocus = FocusNode(debugLabel: 'person');
    elsewhere = FocusNode(debugLabel: 'elsewhere');
    flow = SheetFlow(
      order: () => const [
        (id: 'company', section: 'deal'),
        (id: 'person', section: 'deal'),
      ],
    );
  });

  SheetStepActions actions() => SheetStepActions(
    title: () => 'Save?',
    isDirty: () => false,
    save: () async => true,
    discard: () async {},
  );

  Future<void> pump(WidgetTester tester) =>
      tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Column(
                children: [
                  SheetStep(
                    flow: flow,
                    id: 'company',
                    actions: actions(),
                    // A saved company line is closed: its box leaves Tab.
                    child: locked
                        ? const Text('Gold Medal')
                        : TextField(focusNode: companyFocus),
                  ),
                  SheetStep(
                    flow: flow,
                    id: 'person',
                    actions: actions(),
                    child: TextField(focusNode: personFocus),
                  ),
                  TextField(focusNode: elsewhere),
                ],
              ),
            ),
          ),
        ),
      );

  testWidgets('a clicked Save goes on to the next entry', (tester) async {
    await pump(tester);
    companyFocus.requestFocus();
    await tester.pump();

    final state = tester.state<State>(find.byType(StatefulBuilder));
    final saving = flow.clickedSave('company', () async {
      // The save locks the line, as the company's does.
      // ignore: invalid_use_of_protected_member
      state.setState(() => locked = true);
      return true;
    });
    await tester.pump();
    final landed = await saving;
    await tester.pump();
    await tester.pump();

    expect(landed, isTrue);
    expect(personFocus.hasPrimaryFocus, isTrue,
        reason: 'Tab and Enter carry on from the next entry');
  });

  testWidgets('a Save that did not land leaves the cursor', (tester) async {
    await pump(tester);
    companyFocus.requestFocus();
    await tester.pump();

    final landed = await flow.clickedSave('company', () async => false);
    await tester.pump();
    await tester.pump();

    expect(landed, isFalse);
    expect(companyFocus.hasPrimaryFocus, isTrue);
  });

  testWidgets('a cursor moved elsewhere during the save stays there',
      (tester) async {
    await pump(tester);
    companyFocus.requestFocus();
    await tester.pump();

    final saving = flow.clickedSave('company', () async {
      elsewhere.requestFocus();
      return true;
    });
    await tester.pump();
    await saving;
    await tester.pump();
    await tester.pump();

    expect(elsewhere.hasPrimaryFocus, isTrue);
  });
}
