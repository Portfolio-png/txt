import 'dart:async';

import 'package:core_erp/sheet/sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// Owner, 2026-12-18:
// 1. "when user enters die data and is being shifted focus and cursor to raw
//    material tab, show a dialog box that moving to raw material."
// 2. "when item is registered and focus is shifting to next module, then
//    collapse earlier module and expand the one being edited module. give a
//    good collapse and expansion animation that it feels smooth."

void main() {
  group('SheetFold', () {
    late bool open;
    late TextEditingController typed;
    late FocusNode field;

    setUp(() {
      open = true;
      typed = TextEditingController();
      field = FocusNode(debugLabel: 'body field');
    });

    tearDown(() {
      typed.dispose();
      field.dispose();
    });

    Future<void> pump(WidgetTester tester) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextButton(
                  key: const ValueKey('toggle'),
                  onPressed: () => setState(() => open = !open),
                  child: const Text('Toggle'),
                ),
                SheetFold(
                  key: const ValueKey('fold'),
                  open: open,
                  folded: const Text('Die D1 · 2 sets'),
                  child: SizedBox(
                    height: 200,
                    width: 300,
                    child: TextField(controller: typed, focusNode: field),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    double height(WidgetTester tester) =>
        tester.getSize(find.byKey(const ValueKey('fold'))).height;

    testWidgets('folds with a slide, keeps what was typed, and takes no '
        'focus while folded', (tester) async {
      await pump(tester);
      await tester.enterText(find.byType(TextField), 'half typed');
      expect(height(tester), 200);
      expect(find.text('Die D1 · 2 sets'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('toggle')));
      await tester.pump();
      await tester.pump(SheetFold.duration ~/ 2);
      final halfway = height(tester);
      expect(halfway, greaterThan(0), reason: 'still closing');
      expect(halfway, lessThan(200 + 40), reason: 'already smaller');

      await tester.pumpAndSettle();
      // Folded: the summary in its place, the body hidden but kept.
      expect(find.text('Die D1 · 2 sets'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(TextField, skipOffstage: false), findsOneWidget);
      expect(typed.text, 'half typed');
      expect(height(tester), lessThan(60), reason: 'one summary line');

      field.requestFocus();
      await tester.pump();
      expect(field.hasFocus, isFalse, reason: 'a folded body takes no focus');
    });

    testWidgets('opens with a slide, and the keyboard can land in it at '
        'once', (tester) async {
      open = false;
      await pump(tester);
      expect(find.byType(TextField), findsNothing);

      await tester.tap(find.byKey(const ValueKey('toggle')));
      await tester.pump();
      // The first frame of opening: on screen, and focusable.
      field.requestFocus();
      await tester.pump();
      expect(field.hasFocus, isTrue);

      await tester.pump(SheetFold.duration ~/ 3);
      final growing = height(tester);
      expect(growing, greaterThan(0));
      expect(growing, lessThan(200), reason: 'still opening');

      await tester.pumpAndSettle();
      expect(height(tester), 200);
      expect(find.text('Die D1 · 2 sets'), findsNothing);
      expect(field.hasFocus, isTrue);
    });
  });

  group('SheetFlow crossing', () {
    late FocusNode partField;
    late FocusNode partField2;
    late FocusNode dieField;
    late List<(String, String)> crossed;
    late Completer<void>? notice;
    late SheetFlow flow;

    setUp(() {
      partField = FocusNode(debugLabel: 'part');
      partField2 = FocusNode(debugLabel: 'part 2');
      dieField = FocusNode(debugLabel: 'die');
      crossed = [];
      notice = null;
      flow = SheetFlow(
        order: () => const [
          (id: 'part', section: 'group_item'),
          (id: 'part2', section: 'group_item'),
          (id: 'die', section: 'die_master'),
        ],
        crossing: (from, to) {
          crossed.add((from.section, to.section));
          return notice?.future;
        },
      );
    });

    tearDown(() {
      partField.dispose();
      partField2.dispose();
      dieField.dispose();
    });

    SheetStepActions actions() => SheetStepActions(
      title: () => 'Save?',
      isDirty: () => false,
      save: () async => true,
      discard: () async {},
    );

    Future<void> pump(WidgetTester tester) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              SheetStep(
                flow: flow,
                id: 'part',
                actions: actions(),
                child: TextField(focusNode: partField),
              ),
              SheetStep(
                flow: flow,
                id: 'part2',
                actions: actions(),
                child: TextField(focusNode: partField2),
              ),
              SheetStep(
                flow: flow,
                id: 'die',
                actions: actions(),
                child: TextField(focusNode: dieField),
              ),
            ],
          ),
        ),
      ),
    );

    testWidgets('is told only when the keyboard changes section', (
      tester,
    ) async {
      await pump(tester);
      flow.moveOn('part');
      await tester.pump();
      expect(partField2.hasFocus, isTrue);
      expect(crossed, isEmpty, reason: 'same section: nothing folds');

      flow.moveOn('part2');
      await tester.pump();
      expect(dieField.hasFocus, isTrue);
      expect(crossed, [('group_item', 'die_master')]);

      flow.moveBack('die');
      await tester.pump();
      expect(partField2.hasFocus, isTrue);
      expect(crossed.last, ('die_master', 'group_item'));
    });

    testWidgets('waits for a notice before the cursor lands', (tester) async {
      await pump(tester);
      partField2.requestFocus();
      await tester.pump();
      notice = Completer<void>();

      flow.moveOn('part2');
      await tester.pump();
      await tester.pump();
      expect(dieField.hasFocus, isFalse, reason: 'the notice is still up');

      notice!.complete();
      await tester.pump();
      await tester.pump();
      expect(dieField.hasFocus, isTrue);
    });
  });

  group('showSheetMoveNotice', () {
    /// The sheet as it is opened: a route over another page, so a stray pop
    /// would close it.
    Future<BuildContext> pumpPage(WidgetTester tester) async {
      late BuildContext page;
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: const Scaffold(body: Text('the list')),
        ),
      );
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: Builder(
                builder: (context) {
                  page = context;
                  return const Text('the sheet');
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return page;
    }

    testWidgets('says where the cursor is going, then closes by itself', (
      tester,
    ) async {
      final page = await pumpPage(tester);
      var closed = false;
      unawaited(
        showSheetMoveNotice(
          page,
          title: 'Moving to raw material',
          detail: 'Die D1',
        ).then((_) => closed = true),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Moving to raw material'), findsOneWidget);
      expect(find.text('Die D1'), findsOneWidget);
      expect(closed, isFalse);

      await tester.pump(defaultSheetMoveNoticeStay);
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      expect(find.text('Moving to raw material'), findsNothing);
      expect(find.text('the sheet'), findsOneWidget);
    });

    testWidgets('Enter closes it at once; Esc closes only the notice', (
      tester,
    ) async {
      final page = await pumpPage(tester);
      var closed = 0;
      unawaited(
        showSheetMoveNotice(page, title: 'Moving to raw material').then(
          (_) => closed += 1,
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 50));
      // pumpAndSettle runs the bar out too; open a fresh one for the keys.
      expect(closed, 1);

      unawaited(
        showSheetMoveNotice(page, title: 'Moving to raw material').then(
          (_) => closed += 1,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(closed, 2, reason: 'Enter: Go on');
      expect(find.byKey(const ValueKey('sheet_move_notice')), findsNothing);

      unawaited(
        showSheetMoveNotice(page, title: 'Moving to raw material').then(
          (_) => closed += 1,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(closed, 3);
      expect(
        find.text('the sheet'),
        findsOneWidget,
        reason: 'the page under the notice is still there',
      );
      expect(tester.takeException(), isNull);
    });
  });
}
