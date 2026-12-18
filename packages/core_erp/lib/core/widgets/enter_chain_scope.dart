import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../utils/dropdown_intents.dart';

/// Enter through a form, field by field (owner, 2026-11-30; the sheet's
/// "Enter twice is Tab" of 2026-11-24): in a field, Enter keeps what was
/// typed and a second Enter goes on to the next field. A dropdown opens on
/// Enter, picks on Enter, and goes on with the Enter after the pick. Past the
/// last field, [onEnd] — the step's next page, or holding the cursor so the
/// next Enter saves.
///
/// The fields are found by the [ValueKey]s they already carry, so a form
/// takes this without changing a field: [fieldKeys] lists them, and
/// [inReadingOrder] goes through them in the order they are drawn (top to
/// bottom, then left to right) — the order a person rearranged them into.
/// A key not drawn, or a field read only or off, is passed over.
class EnterChainScope extends StatefulWidget {
  const EnterChainScope({
    super.key,
    required this.fieldKeys,
    required this.onEnd,
    required this.child,
    this.enabled = true,
    this.inReadingOrder = false,
    this.onHoldChanged,
  });

  final List<String> Function() fieldKeys;

  /// Enter past the last field, or Enter while [EnterChainScopeState.hold]
  /// has the cursor.
  final VoidCallback onEnd;
  final bool enabled;
  final bool inReadingOrder;

  /// Told when the scope itself takes or leaves the cursor — to say "Enter
  /// saves" while it does.
  final ValueChanged<bool>? onHoldChanged;
  final Widget child;

  @override
  State<EnterChainScope> createState() => EnterChainScopeState();
}

class EnterChainScopeState extends State<EnterChainScope> {
  final GlobalKey _areaKey = GlobalKey(debugLabel: 'enter-chain-area');
  late final FocusNode _holdFocus = FocusNode(
    debugLabel: 'enter-chain-hold',
    skipTraversal: true,
  )..addListener(_holdChanged);

  /// The field whose first Enter has been pressed.
  String? _armed;
  bool _holding = false;

  bool get holding => _holding;

  void _holdChanged() {
    final now = _holdFocus.hasPrimaryFocus;
    if (now == _holding) return;
    _holding = now;
    widget.onHoldChanged?.call(now);
  }

  @override
  void dispose() {
    _holdFocus
      ..removeListener(_holdChanged)
      ..dispose();
    super.dispose();
  }

  /// The cursor in the first field that can take it. False when none can.
  bool focusFirst() => _focusFrom(null);

  /// The cursor in the first field still empty, else the first field: where
  /// a pick made with the mouse (a row of buttons) sends it, so Enter and
  /// typing go on from there rather than from the button clicked. False when
  /// no field can take it.
  bool focusFirstEmpty() {
    for (final key in _chain) {
      final element = _elementFor(key);
      if (element == null || !_isEmpty(element)) continue;
      final node = _focusUnder(element);
      if (node == null) continue;
      _take(node);
      return true;
    }
    return focusFirst();
  }

  /// A text box with nothing typed in it. A dropdown is never empty here:
  /// it always shows a choice.
  bool _isEmpty(Element element) {
    bool? empty;
    void walk(Element e) {
      if (empty != null) return;
      final w = e.widget;
      if (w is EditableText) {
        empty = w.controller.text.trim().isEmpty;
        return;
      }
      e.visitChildren(walk);
    }

    walk(element);
    return empty ?? false;
  }

  /// The scope itself takes the cursor: the next Enter is [onEnd].
  void hold() => _holdFocus.requestFocus();

  List<String> get _chain {
    final keys = widget.fieldKeys();
    if (!widget.inReadingOrder) return keys;
    final placed = <(String, Offset)>[];
    for (final key in keys) {
      final box = _elementFor(key)?.renderObject;
      if (box is! RenderBox || !box.hasSize || !box.attached) continue;
      placed.add((key, box.localToGlobal(Offset.zero)));
    }
    // A row is what starts within a few pixels of the same height.
    placed.sort((a, b) {
      final dy = a.$2.dy - b.$2.dy;
      if (dy.abs() > 8) return dy < 0 ? -1 : 1;
      return a.$2.dx.compareTo(b.$2.dx);
    });
    return [for (final p in placed) p.$1];
  }

  Element? _elementFor(String key) {
    final root = _areaKey.currentContext;
    if (root == null) return null;
    Element? found;
    void walk(Element element) {
      if (found != null) return;
      final k = element.widget.key;
      if (k is ValueKey<String> && k.value == key) {
        found = element;
        return;
      }
      element.visitChildren(walk);
    }

    (root as Element).visitChildren(walk);
    return found;
  }

  /// What takes typing under [element]: its text box, or a dropdown's own
  /// focus. Null when it cannot (read only, off).
  FocusNode? _focusUnder(Element element) {
    FocusNode? node;
    void walk(Element e) {
      if (node != null) return;
      final w = e.widget;
      if (w is EditableText) {
        if (!w.readOnly && w.focusNode.canRequestFocus) node = w.focusNode;
        return;
      }
      if (w is Focus &&
          w.focusNode != null &&
          w.focusNode!.canRequestFocus &&
          !w.focusNode!.skipTraversal) {
        node = w.focusNode;
        return;
      }
      e.visitChildren(walk);
    }

    walk(element);
    return node;
  }

  /// The chain's field that holds the cursor now, if any.
  String? _keyHolding(BuildContext? focused, Set<String> chain) {
    if (focused == null) return null;
    final own = focused.widget.key;
    if (own is ValueKey<String> && chain.contains(own.value)) return own.value;
    String? hit;
    focused.visitAncestorElements((e) {
      final k = e.widget.key;
      if (k is ValueKey<String> && chain.contains(k.value)) {
        hit = k.value;
        return false;
      }
      return !identical(e.widget.key, _areaKey);
    });
    return hit;
  }

  bool _focusFrom(String? after) {
    final chain = _chain;
    final start = after == null ? 0 : chain.indexOf(after) + 1;
    for (var i = start; i < chain.length; i += 1) {
      final element = _elementFor(chain[i]);
      final node = element == null ? null : _focusUnder(element);
      if (node == null) continue;
      _take(node);
      return true;
    }
    return false;
  }

  void _take(FocusNode node) {
    _armed = null;
    node.requestFocus();
    // The Enter that moved here is spent: a dropdown landed on opens on
    // the next one rather than taking it as the second of a pair. Once
    // this key is through too — the keyboard's record of it may come last.
    EnterTwice.reset();
    unawaited(Future<void>.microtask(EnterTwice.reset));
  }

  void _past(String key) {
    if (!_focusFrom(key)) {
      _armed = null;
      widget.onEnd();
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || !widget.enabled) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    final enter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!enter ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      // Any other key between two Enters starts the pair again.
      if (!_isModifier(event.logicalKey)) _armed = null;
      return KeyEventResult.ignored;
    }
    if (identical(FocusManager.instance.primaryFocus, _holdFocus)) {
      widget.onEnd();
      return KeyEventResult.handled;
    }
    final key = _keyHolding(
      FocusManager.instance.primaryFocus?.context,
      widget.fieldKeys().toSet(),
    );
    if (key == null) return KeyEventResult.ignored;
    if (_armed != key) {
      // The first Enter: what was typed is kept.
      _armed = key;
      return KeyEventResult.handled;
    }
    _past(key);
    return KeyEventResult.handled;
  }

  static bool _isModifier(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.shiftLeft ||
      key == LogicalKeyboardKey.shiftRight ||
      key == LogicalKeyboardKey.controlLeft ||
      key == LogicalKeyboardKey.controlRight ||
      key == LogicalKeyboardKey.metaLeft ||
      key == LogicalKeyboardKey.metaRight ||
      key == LogicalKeyboardKey.altLeft ||
      key == LogicalKeyboardKey.altRight;

  /// A dropdown in the chain closed and asked to go on (Enter straight after
  /// its pick): the next field. Any other goes on as it would have.
  Object? _onTabOut(TabOutIntent intent) {
    final key = _keyHolding(intent.from.context, widget.fieldKeys().toSet());
    if (key != null && !intent.back && widget.enabled) {
      _past(key);
      return true;
    }
    if (Actions.maybeInvoke(context, intent) != null) return true;
    intent.back ? intent.from.previousFocus() : intent.from.nextFocus();
    return true;
  }

  @override
  void initState() {
    super.initState();
    // "Enter straight after a pick goes on" for the chain's dropdowns.
    EnterTwice.ensureInstalled();
  }

  @override
  Widget build(BuildContext context) {
    return Actions(
      actions: <Type, Action<Intent>>{
        TabOutIntent: CallbackAction<TabOutIntent>(onInvoke: _onTabOut),
      },
      child: Focus(
        focusNode: _holdFocus,
        onKeyEvent: _onKey,
        child: KeyedSubtree(key: _areaKey, child: widget.child),
      ),
    );
  }
}
