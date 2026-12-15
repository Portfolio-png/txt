import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/soft_erp_theme.dart';
import '../widgets/app_button.dart';

/// Ctrl/Cmd+Enter on a window nobody wired it into: presses the button that
/// saves (owner, 2026-12-15: "submit, save, … on any UI screen").
///
/// Heard last, by the shell, so a form with its own Ctrl+Enter — an order, the
/// item sheet, anything in `SubmitFormShortcuts` — keeps it.
bool isSubmitKey(KeyEvent event) {
  if (event is! KeyDownEvent) return false;
  final keyboard = HardwareKeyboard.instance;
  return (event.logicalKey == LogicalKeyboardKey.enter ||
          event.logicalKey == LogicalKeyboardKey.numpadEnter) &&
      (keyboard.isControlPressed || keyboard.isMetaPressed) &&
      !keyboard.isShiftPressed &&
      !keyboard.isAltPressed;
}

/// What a saving button says on a page, where a plain button beside it may
/// open or start something else.
final RegExp _saves = RegExp(r'^(save|submit|update)\b', caseSensitive: false);

/// And in a window opened to do one thing.
final RegExp _commits = RegExp(
  r'^(save|submit|update|create|apply|done)\b',
  caseSensitive: false,
);

/// Never by a shortcut: what takes something away, only answers a warning, or
/// does not save at all.
final RegExp _never = RegExp(
  r'^(delete|remove|clear|reset|erase|discard|archive|unlink|dissolve|revert|'
  r'reject|cancel|close|back|yes|ok|confirm|continue|proceed|request delete|'
  r'sign out|log ?out|revoke|take back|replace|overwrite|'
  r'print|export|open|edit|refresh|retry|try again|import|deploy)\b',
  caseSensitive: false,
);

class _Candidate {
  _Candidate(this.element, {required this.label, required this.filled});

  final Element element;
  final String label;
  final bool filled;

  /// Read when pressed, not when found: leaving the field may change it.
  VoidCallback? get press => switch (element.widget) {
    AppButton(:final isLoading, :final onPressed) =>
      isLoading ? null : onPressed,
    ButtonStyleButton(:final onPressed) => onPressed,
    _ => null,
  };

  bool get isDanger {
    final widget = element.widget;
    return widget is ButtonStyleButton &&
        widget.style?.backgroundColor?.resolve(const <WidgetState>{}) ==
            SoftErpTheme.dangerText;
  }

  bool get mayPress => !isDanger && !_never.hasMatch(label);
}

/// Presses the saving button of the window the cursor is in. False when there
/// is none, or it cannot be pressed now: another button is never taken instead.
bool submitAnywhere() {
  final focused = FocusManager.instance.primaryFocus?.context;
  if (focused == null) return false;
  final route = ModalRoute.of(focused);
  final top = route?.subtreeContext;
  if (route == null || !route.isCurrent || top == null) return false;

  final found = _find(focused as Element, top as Element, route is PopupRoute);
  if (found == null || found.press == null) return false;

  // As a click does: the field is left first, so one that keeps its value on
  // leaving has kept it before the save reads it.
  FocusManager.instance.primaryFocus?.unfocus();
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (found.element.mounted && route.isCurrent) found.press?.call();
  });
  WidgetsBinding.instance.scheduleFrame();
  return true;
}

/// The saving button nearest the cursor: a form inside a form saves itself.
_Candidate? _find(Element focused, Element top, bool inPopup) {
  final levels = <Element>[focused];
  var reachedTop = false;
  focused.visitAncestorElements((ancestor) {
    levels.add(ancestor);
    reachedTop = identical(ancestor, top);
    return !reachedTop;
  });
  // Nothing focused puts the focus above the window's own content.
  if (!reachedTop) {
    levels
      ..clear()
      ..add(top);
  }

  final says = inPopup ? _commits : _saves;
  final seen = <_Candidate>[];
  Element? from;
  for (final level in levels) {
    final here = <_Candidate>[];
    _collect(level, here, skip: from);
    from = level;
    seen.addAll(here);
    final saving = here.where((c) => says.hasMatch(c.label) && c.mayPress);
    final filled = saving.where((c) => c.filled);
    // The footer is drawn last.
    if (filled.isNotEmpty) return filled.last;
    if (inPopup && saving.isNotEmpty && !seen.any((c) => c.filled)) {
      return saving.last;
    }
  }
  if (!inPopup) return null;
  // "Give 120 to VMC 2", "Add 3 kg": a window with one main button, whatever
  // it is called.
  final mains = seen.where((c) => c.filled).toList();
  return mains.length == 1 && mains.single.mayPress ? mains.single : null;
}

void _collect(Element root, List<_Candidate> into, {Element? skip}) {
  void visit(Element element) {
    if (identical(element, skip)) return;
    final widget = element.widget;
    if (widget is Offstage && widget.offstage ||
        widget is AbsorbPointer && widget.absorbing ||
        widget is IgnorePointer && widget.ignoring ||
        widget is Visibility && !widget.visible) {
      return;
    }
    if (widget is AppButton) {
      into.add(
        _Candidate(
          element,
          label: widget.label.trim(),
          filled: widget.variant == AppButtonVariant.primary,
        ),
      );
      return;
    }
    if (widget is FilledButton ||
        widget is ElevatedButton ||
        widget is TextButton) {
      into.add(
        _Candidate(
          element,
          label: _labelOf(element),
          filled: widget is! TextButton,
        ),
      );
      return;
    }
    element.visitChildren(visit);
  }

  visit(root);
}

String _labelOf(Element button) {
  var label = '';
  void visit(Element element) {
    if (label.isNotEmpty) return;
    final widget = element.widget;
    if (widget is Text) {
      label = (widget.data ?? widget.textSpan?.toPlainText() ?? '').trim();
      return;
    }
    element.visitChildren(visit);
  }

  button.visitChildren(visit);
  return label;
}
