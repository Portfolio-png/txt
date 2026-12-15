import 'package:core_erp/core/shortcuts/submit_anywhere.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';
import 'package:core_erp/core/widgets/app_button.dart';
import 'package:core_erp/core/widgets/confirm_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// Ctrl+Enter saves in any window (owner, 2026-12-15), and never presses
// anything that takes something away.

KeyEventResult _late(KeyEvent event) => isSubmitKey(event) && submitAnywhere()
    ? KeyEventResult.handled
    : KeyEventResult.ignored;

void main() {
  late List<String> pressed;

  setUp(() {
    pressed = <String>[];
    FocusManager.instance.addLateKeyEventHandler(_late);
  });
  tearDown(() => FocusManager.instance.removeLateKeyEventHandler(_late));

  VoidCallback press(String name) =>
      () => pressed.add(name);

  Future<void> ctrlEnter(
    WidgetTester tester, {
    LogicalKeyboardKey with_ = LogicalKeyboardKey.controlLeft,
  }) async {
    await tester.sendKeyDownEvent(with_);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(with_);
    await tester.pumpAndSettle();
  }

  Future<void> page(WidgetTester tester, List<Widget> children) async {
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Column(children: children))),
    );
    await tester.pumpAndSettle();
  }

  Future<void> dialog(WidgetTester tester, List<Widget> children) async {
    await page(tester, [
      AppButton(label: 'Save page', onPressed: press('page')),
    ]);
    showDialog<void>(
      context: tester.element(find.text('Save page')),
      builder: (_) => Dialog(
        child: Column(mainAxisSize: MainAxisSize.min, children: children),
      ),
    ).ignore();
    await tester.pumpAndSettle();
  }

  testWidgets('a window saves from inside a field, with Ctrl or Cmd', (
    tester,
  ) async {
    await dialog(tester, [
      const TextField(autofocus: true),
      Row(
        children: [
          AppButton(
            label: 'Cancel',
            variant: AppButtonVariant.secondary,
            onPressed: press('cancel'),
          ),
          AppButton(label: 'Save changes', onPressed: press('save')),
        ],
      ),
    ]);
    await ctrlEnter(tester);
    expect(pressed, ['save']);
    await tester.tap(find.byType(TextField));
    await ctrlEnter(tester, with_: LogicalKeyboardKey.metaLeft);
    expect(pressed, ['save', 'save']);
  });

  testWidgets('a field that keeps its value on leaving has kept it first', (
    tester,
  ) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    node.addListener(() {
      if (!node.hasFocus) pressed.add('kept');
    });
    await dialog(tester, [
      TextField(focusNode: node, autofocus: true),
      FilledButton(onPressed: press('save'), child: const Text('Save')),
    ]);
    await ctrlEnter(tester);
    expect(pressed, ['kept', 'save']);
  });

  testWidgets('a window with one main button presses it, whatever it says', (
    tester,
  ) async {
    await dialog(tester, [
      const TextField(autofocus: true),
      TextButton(onPressed: press('cancel'), child: const Text('Cancel')),
      FilledButton(
        onPressed: press('give'),
        child: const Text('Give 120 to VMC 2'),
      ),
    ]);
    await ctrlEnter(tester);
    expect(pressed, ['give']);
  });

  testWidgets('a form inside a window saves itself when the cursor is in it', (
    tester,
  ) async {
    await dialog(tester, [
      Column(
        children: [
          const TextField(key: Key('inner')),
          AppButton(label: 'Create client', onPressed: press('client')),
        ],
      ),
      const TextField(key: Key('outer')),
      AppButton(label: 'Save order', onPressed: press('order')),
    ]);
    await tester.tap(find.byKey(const Key('inner')));
    await ctrlEnter(tester);
    expect(pressed, ['client']);
    await tester.tap(find.byKey(const Key('outer')));
    await ctrlEnter(tester);
    expect(pressed, ['client', 'order']);
  });

  testWidgets('a Save that cannot be pressed presses nothing else', (
    tester,
  ) async {
    await dialog(tester, [
      const TextField(autofocus: true),
      FilledButton(onPressed: press('other'), child: const Text('Add line')),
      const FilledButton(onPressed: null, child: Text('Save')),
    ]);
    await ctrlEnter(tester);
    expect(pressed, isEmpty);
  });

  testWidgets('nothing that takes something away is pressed', (tester) async {
    await page(tester, [const Text('home')]);
    final context = tester.element(find.text('home'));
    var answer = false;
    for (final label in ['Delete', 'Take back', 'Wipe it']) {
      showConfirmDialog(
        context,
        title: 'Sure?',
        message: '',
        confirmLabel: label,
      ).then((yes) => answer = answer || yes).ignore();
      await tester.pumpAndSettle();
      await ctrlEnter(tester);
      expect(find.text('Sure?'), findsOneWidget, reason: label);
      Navigator.of(context).pop(false);
      await tester.pumpAndSettle();
    }
    expect(answer, isFalse);
    expect(SoftErpTheme.dangerText, isNotNull);
  });

  testWidgets('a page saves, and is not made to do anything else', (
    tester,
  ) async {
    await page(tester, [
      const TextField(),
      AppButton(label: 'Create order', onPressed: press('create')),
    ]);
    await tester.tap(find.byType(TextField));
    await ctrlEnter(tester);
    expect(pressed, isEmpty);

    await page(tester, [
      const TextField(),
      AppButton(label: 'Create order', onPressed: press('create')),
      AppButton(label: 'Save quote', onPressed: press('quote')),
      Offstage(
        child: AppButton(label: 'Save hidden', onPressed: press('hidden')),
      ),
    ]);
    await tester.tap(find.byType(TextField));
    await ctrlEnter(tester);
    expect(pressed, ['quote']);
  });
}
