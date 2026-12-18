import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/soft_erp_theme.dart';
import '../../core/utils/dropdown_intents.dart';

/// The item sheet from the keyboard, one component at a time.
///
/// A step is one thing that is filled in and saved on its own: a part line,
/// the company line, a person, the die form, the machine form. Tab moves
/// through its fields only (its other controls are left out of Tab, see
/// [SheetStep.noTab]); Tab past its last field asks whether to save it —
/// Save or Discard — and then goes on to the next step. Nothing to save, and
/// it goes on without asking. Shift+Tab goes back and never asks.
/// Ctrl+Enter (Cmd+Enter on a Mac) saves and starts another of the same.
///
/// A dropdown that Tab lands on opens by itself ([OpenDropdownIntent]); Tab
/// inside its list keeps the value and goes on ([TabOutIntent]).
///
/// [SheetFlow] knows the order of the steps on the screen and moves focus
/// between them; the host builds it, the steps register with it.

/// What a step does when it is left, or saved and another started.
class SheetStepActions {
  const SheetStepActions({
    required this.title,
    required this.isDirty,
    required this.save,
    required this.discard,
    this.blockedReason,
    this.saveAndAddAnother,
    this.isLocked,
    this.unlock,
    this.nextPage,
  });

  /// The prompt's question: "Save part 2?", "Save this contact?".
  final String Function() title;

  /// Something typed here that its save has not written.
  final bool Function() isDirty;

  /// Why a save would be refused now ("Pick Type first"), or null.
  final String? Function()? blockedReason;

  /// The step's own save. True when it is written.
  final Future<bool> Function() save;

  /// Puts the step back as it was.
  final FutureOr<void> Function() discard;

  /// Saves and opens a fresh one to type into. Null: Ctrl+Enter just saves.
  final Future<void> Function()? saveAndAddAnother;

  /// A saved row, closed until its Edit: Enter on one of its fields opens it.
  final bool Function()? isLocked;
  final VoidCallback? unlock;

  /// A step drawn in pages (the raw panel's Sheet planning, Material data,
  /// Review): Tab past a page's last field turns to the next page and stays —
  /// true. False on the last page, and the step is left as any other is.
  final bool Function()? nextPage;
}

/// Where a step sits on the screen, for [SheetFlow.order].
typedef SheetStepPlace = ({Object id, String section});

/// The order of the steps, and moving between them.
class SheetFlow {
  SheetFlow({required this.order, this.reveal, this.onEnd, this.crossing});

  /// Every step, top to bottom, as the screen draws them now.
  final List<SheetStepPlace> Function() order;

  /// Opens [section] (unfolds it) so a step in it can take focus.
  /// Returns true if a section was unfolded and needs a frame to build.
  final bool Function(String section)? reveal;

  /// Tab past the last step of the screen.
  final VoidCallback? onEnd;

  /// The keyboard is leaving [from]'s section for [to]'s, a different one.
  /// The screen folds what was left; a future it returns (a notice on
  /// screen) is waited for before the cursor lands.
  final Future<void>? Function(SheetStepPlace from, SheetStepPlace to)?
  crossing;

  final Map<Object, SheetStepState> _steps = {};

  void _register(Object id, SheetStepState step) {
    _steps[id] = step;
  }

  void _unregister(Object id, SheetStepState step) {
    if (identical(_steps[id], step)) _steps.remove(id);
  }

  /// Focus [id]'s first field (or its last, going backwards). [open]: Tab
  /// brought it here, so a dropdown there opens.
  void focusStep(Object id, {bool last = false, bool open = false}) {
    final place = order().where((p) => p.id == id).firstOrNull;
    if (place != null) reveal?.call(place.section);
    // After the frame: a section just unfolded has to be built before its
    // fields can take focus, and a dismissed save prompt must finish closing.
    WidgetsBinding.instance.scheduleFrame();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final step = _steps[id];
      if (step == null) return;
      if (step._fields.isEmpty) {
        _move(id, last ? -1 : 1);
        return;
      }
      step.focusEdge(last: last, open: open);
    });
  }

  /// A step's Save clicked with the mouse: runs [save], and when it lands the
  /// keyboard goes on from [id] exactly as after the step's own "Save X?"
  /// prompt — the next step's first field, its list open (owner, 2026-12-04:
  /// "I used the mouse to save the company, now Enter or Tab doesn't open the
  /// next entry"). A saved step locks its fields, which dropped the cursor
  /// out of the sheet, so Tab and Enter went nowhere.
  ///
  /// Left alone if the user put the cursor in another field while it saved.
  Future<bool> clickedSave(Object id, Future<bool> Function() save) async {
    final before = FocusManager.instance.primaryFocus;
    final ok = await save();
    if (!ok) return false;
    final now = FocusManager.instance.primaryFocus;
    // Still where it was, or dropped out of every field (a locked field hands
    // focus up to its scope): go on. On another field: the user's choice.
    if (identical(now, before) || now == null || now is FocusScopeNode) {
      moveOn(id);
    }
    return true;
  }

  /// From [from] to the next step that is on screen.
  void moveOn(Object from) => _move(from, 1);

  /// From [from] to the step before it, onto its last field.
  void moveBack(Object from) => _move(from, -1);

  void _move(Object from, int step) {
    final places = order();
    final at = places.indexWhere((p) => p.id == from);
    if (at < 0) return;
    // A step not on the screen (no people yet, a section switched off) is
    // passed over; one in a folded section is still there, and is unfolded.
    for (var i = at + step; i >= 0 && i < places.length; i += step) {
      if (_steps.containsKey(places[i].id)) {
        final to = places[i];
        void land() => focusStep(to.id, last: step < 0, open: step > 0);
        final wait = places[at].section == to.section
            ? null
            : crossing?.call(places[at], to);
        if (wait == null) {
          land();
        } else {
          unawaited(wait.whenComplete(land));
        }
        return;
      }
    }
    if (step > 0) onEnd?.call();
  }

  /// The first step, as the screen opens.
  void focusFirst() =>
      _focusFirst(_firstTries, FocusManager.instance.primaryFocus);

  /// Frames [focusFirst] waits for the first step to be on screen with its
  /// fields: a screen still loading draws it a frame or two late, and a single
  /// try left the sheet open with the keyboard nowhere — now and then.
  static const int _firstTries = 30;

  void _focusFirst(int triesLeft, FocusNode? before) {
    // Something took the keyboard meanwhile — a click: leave it there.
    if (FocusManager.instance.primaryFocus != before) return;
    final first = order().firstOrNull;
    if (first == null) return;
    final step = _steps[first.id];
    if (step != null && step._fields.isNotEmpty) {
      focusStep(first.id);
      return;
    }
    if (triesLeft <= 0) return;
    WidgetsBinding.instance.scheduleFrame();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _focusFirst(triesLeft - 1, before),
    );
  }
}

/// One component of the sheet, its fields in the order they are built.
class SheetStep extends StatefulWidget {
  const SheetStep({
    super.key,
    required this.flow,
    required this.id,
    required this.actions,
    required this.child,
  });

  final SheetFlow? flow;
  final Object id;
  final SheetStepActions actions;
  final Widget child;

  /// Leaves [child] clickable but out of Tab: a photo, a Save button, an
  /// icon. Tab on the sheet goes through what is filled in, and only that.
  static Widget noTab(Widget child) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    descendantsAreTraversable: false,
    child: child,
  );

  /// Leaves [child] in the step but passed over on the way through: Tab and
  /// Enter step over it, a click still lands in it, and from there Tab goes
  /// on (owner, 2026-12-01: "from thickness let the Enter go to grade then
  /// hardness then save" — the thickness unit and the built Part Code are
  /// passed).
  static Widget passedOnTab(Widget child) => _PassedOnTab(child: child);

  @override
  State<SheetStep> createState() => SheetStepState();
}

class _PassedOnTab extends StatelessWidget {
  const _PassedOnTab({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

class SheetStepState extends State<SheetStep> {
  final FocusNode _node = FocusNode(
    debugLabel: 'sheet_step',
    skipTraversal: true,
    canRequestFocus: false,
  );
  final WidgetOrderTraversalPolicy _policy = WidgetOrderTraversalPolicy();
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    EnterTwice.ensureInstalled();
    widget.flow?._register(widget.id, this);
  }

  @override
  void didUpdateWidget(covariant SheetStep oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id || !identical(oldWidget.flow, widget.flow)) {
      oldWidget.flow?._unregister(oldWidget.id, this);
      widget.flow?._register(widget.id, this);
    }
  }

  @override
  void dispose() {
    widget.flow?._unregister(widget.id, this);
    _node.dispose();
    super.dispose();
  }

  /// Every field here, in order — the passed-over ones too, so Tab can go
  /// on from one a click put the cursor in.
  List<FocusNode> get _allFields {
    final nodes = _node.traversalDescendants.toList();
    if (nodes.isEmpty) return nodes;
    return _policy.sortDescendants(nodes, nodes.first).toList();
  }

  static bool _passed(FocusNode node) =>
      node.context?.findAncestorWidgetOfExactType<_PassedOnTab>() != null;

  /// The fields Tab visits here, in order.
  List<FocusNode> get _fields => [
    for (final node in _allFields)
      if (!_passed(node)) node,
  ];

  /// Focus the first field (or the last), and bring it into view.
  void focusEdge({bool last = false, bool open = false}) {
    final fields = _fields;
    if (fields.isEmpty) return;
    _focus(last ? fields.last : fields.first, open: open);
  }

  /// [open]: Tab moved here going forward — a dropdown opens its list, so the
  /// next keys search it. Going back, it stays closed: Shift+Tab walks past.
  void _focus(FocusNode target, {bool open = false}) {
    target.requestFocus();
    final context = target.context;
    if (context != null) {
      Scrollable.ensureVisible(
        context,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        duration: const Duration(milliseconds: 120),
      );
    }
    if (!open) return;
    // After the frame, once focus has landed — and only if it is still there:
    // a fast typist may already have moved on.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final at = target.context;
      if (!mounted || _asking || !target.hasPrimaryFocus || at == null) return;
      Actions.maybeInvoke(at, const OpenDropdownIntent());
    });
  }

  /// Tab (or Shift+Tab) at [node]: the next field, or past the last one the
  /// save prompt and the next step. False when [node] is not one of ours.
  bool _tabFrom(FocusNode? node, {required bool back}) {
    final all = _allFields;
    final at = node == null ? -1 : all.indexOf(node);
    if (at < 0) return false;
    // The next (or previous) field not passed over.
    FocusNode? find(int from, int step) {
      for (var i = from; i >= 0 && i < all.length; i += step) {
        if (!_passed(all[i])) return all[i];
      }
      return null;
    }

    if (back) {
      final previous = find(at - 1, -1);
      if (previous == null) {
        widget.flow?.moveBack(widget.id);
      } else {
        _focus(previous);
      }
      return true;
    }
    final next = find(at + 1, 1);
    if (next == null) {
      unawaited(_leave());
    } else {
      _focus(next, open: true);
    }
    return true;
  }

  static bool _inOneLineText(FocusNode? node) {
    final context = node?.context;
    if (context == null) return false;
    final text = context.widget is EditableText
        ? context.widget as EditableText
        : context.findAncestorWidgetOfExactType<EditableText>();
    return text != null && text.maxLines == 1;
  }

  /// [node] is the last field, or only passed-over ones come after it.
  bool _isLast(FocusNode? node) {
    final all = _allFields;
    final at = node == null ? -1 : all.indexOf(node);
    if (at < 0) return false;
    return all.skip(at + 1).every(_passed);
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent || _asking) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    final key = event.logicalKey;
    final primary = FocusManager.instance.primaryFocus;
    final enter =
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter;

    if (enter && (keyboard.isControlPressed || keyboard.isMetaPressed)) {
      unawaited(_saveAndAddAnother());
      return KeyEventResult.handled;
    }
    if (enter && widget.actions.isLocked?.call() == true) {
      widget.actions.unlock?.call();
      return KeyEventResult.handled;
    }
    // Enter in a one-line text box: the first keeps the place (it no longer
    // drops the cursor or jumps), a second straight after moves on, as Tab
    // does (user, 2026-11-24). A dropdown handles its own Enter the same way.
    if (enter &&
        !keyboard.isShiftPressed &&
        !keyboard.isAltPressed &&
        _inOneLineText(primary)) {
      if (EnterTwice.isSecond(event)) {
        _tabFrom(primary, back: false);
        EnterTwice.reset();
      }
      return KeyEventResult.handled;
    }
    // Ctrl+Tab is the screen's: the next part's tab.
    if (key == LogicalKeyboardKey.tab && keyboard.isControlPressed) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.tab) {
      // The step moves focus itself, field to field in its own order. The
      // platform's "next focus" did not leave a text box in the running app
      // on macOS, and the order here is the one the fields are built in.
      return _tabFrom(primary, back: keyboard.isShiftPressed)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    // ← is Shift+Tab: back a field (and from the first, back a step). In a
    // text box only from the very start of its text, so it still moves the
    // caret through what was typed; a dropdown, a tick or a button has no
    // caret, so there it always goes back.
    if (key == LogicalKeyboardKey.arrowLeft &&
        !keyboard.isShiftPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed &&
        _atStartOrNoCaret(primary)) {
      return _tabFrom(primary, back: true)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    // Enter in the last text box is Tab: it reaches here only when the
    // field did not take it (a dropdown opens on Enter itself).
    if (enter && _isLast(primary)) {
      unawaited(_leave());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Whether [node] has no caret to move (not a text box), or its caret is
  /// at the very start with nothing selected.
  static bool _atStartOrNoCaret(FocusNode? node) {
    final editable = node?.context
        ?.findAncestorStateOfType<EditableTextState>();
    if (editable == null) return true;
    final selection = editable.textEditingValue.selection;
    return !selection.isValid ||
        (selection.isCollapsed && selection.baseOffset == 0);
  }

  /// Past the last field: ask, if there is anything to ask about, then go.
  Future<void> _leave() async {
    final actions = widget.actions;
    if (actions.nextPage?.call() ?? false) {
      // On to the page's first field once it is built. A page with nothing to
      // type (a review) is passed straight through, to the save prompt.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_fields.isEmpty) {
          unawaited(_leave());
        } else {
          focusEdge(open: true);
        }
      });
      return;
    }
    if (!actions.isDirty()) {
      widget.flow?.moveOn(widget.id);
      return;
    }
    _asking = true;
    final choice = await showStepSaveDialog(
      context,
      title: actions.title(),
      blockedReason: actions.blockedReason?.call(),
    );
    _asking = false;
    if (!mounted) return;
    switch (choice) {
      case StepChoice.save:
        if (await actions.save()) {
          if (mounted) widget.flow?.moveOn(widget.id);
        } else if (mounted) {
          focusEdge();
        }
      case StepChoice.discard:
        await actions.discard();
        if (mounted) widget.flow?.moveOn(widget.id);
      case null:
        // Stay: the dialog hands focus back to the last field.
        break;
    }
  }

  Future<void> _saveAndAddAnother() async {
    final actions = widget.actions;
    final another = actions.saveAndAddAnother;
    if (another != null) {
      await another();
      return;
    }
    if (await actions.save() && mounted) widget.flow?.moveOn(widget.id);
  }

  @override
  Widget build(BuildContext context) {
    return Actions(
      actions: {
        // A dropdown's list closed on Tab: on from that field, as Tab there.
        TabOutIntent: CallbackAction<TabOutIntent>(
          // Null when the field is not one of this step's: plain traversal.
          onInvoke: (intent) =>
              _tabFrom(intent.from, back: intent.back) ? true : null,
        ),
      },
      child: Focus(
        focusNode: _node,
        onKeyEvent: _onKey,
        child: FocusTraversalGroup(policy: _policy, child: widget.child),
      ),
    );
  }
}

/// What the save prompt answered. Null: stay and keep typing.
enum StepChoice { save, discard }

/// "Save part 2?" — Save (Enter) or Discard; Esc stays.
Future<StepChoice?> showStepSaveDialog(
  BuildContext context, {
  required String title,
  String? blockedReason,
}) {
  return showDialog<StepChoice>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      key: const ValueKey<String>('step_save_dialog'),
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (blockedReason != null) ...[
            Text(
              'It cannot be saved yet: $blockedReason',
              style: TextStyle(
                fontSize: 14,
                color: SoftErpTheme.dangerText,
              ),
            ),
            const SizedBox(height: 10),
          ],
          Text(
            'Ctrl+Enter — save and add another',
            style: TextStyle(fontSize: 13, color: SoftErpTheme.textSecondary),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey<String>('step_discard'),
          onPressed: () => Navigator.of(dialogContext).pop(StepChoice.discard),
          child: const Text('Discard', style: TextStyle(fontSize: 14)),
        ),
        Tooltip(
          message: blockedReason ?? 'Enter',
          child: FilledButton(
            key: const ValueKey<String>('step_save'),
            autofocus: blockedReason == null,
            onPressed: blockedReason == null
                ? () => Navigator.of(dialogContext).pop(StepChoice.save)
                : null,
            child: const Text('Save', style: TextStyle(fontSize: 14)),
          ),
        ),
      ],
    ),
  );
}
