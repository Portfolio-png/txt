import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/app_flow_hooks.dart';
import '../../../../core/theme/soft_erp_theme.dart';
import '../../../process_routes/domain/journal_pipeline.dart';
import '../../../process_routes/domain/pipeline_graph.dart';
import 'pipeline_steps.dart'
    show guessStepIcon, notifySpan, pipelineStepIconData;

/// The pipeline as version 1 builds and follows it (doc 22, "Version 1";
/// the owner's Figma, "Version 1 — Pipeline is the journal"): one straight
/// line down the middle, a card for each node, and a node's options as
/// bubbles side by side just under it, the line running between them.

/// How a node is drawn.
enum JournalLook { edit, selected, done, now, timeUp, waiting }

/// How an option is drawn: [picked] once its node is done with it.
enum JournalBubbleLook { edit, picked, now, timeUp }

const double _cardWidth = 280;
const double _panelWidth = 400;

/// The panel laid over the line on a narrow builder.
const double _narrowPanel = 360;

/// The narrowest builder that shows the line and the panel side by side.
const double _sideBySide = _cardWidth + 80 + _panelWidth;

/// A piece of the line between two things on it.
class JournalStretch extends StatelessWidget {
  const JournalStretch({super.key, this.height = 28, this.colour});

  final double height;
  final Color? colour;

  @override
  Widget build(BuildContext context) => Container(
    width: 2,
    height: height,
    color: colour ?? SoftErpTheme.textSecondary.withValues(alpha: 0.45),
  );
}

/// The pill the line starts or ends at.
class JournalEnd extends StatelessWidget {
  const JournalEnd({
    super.key,
    required this.icon,
    required this.label,
    this.reached = false,
  });

  final IconData icon;
  final String label;

  /// Drawn green: the order came in, or every node is done.
  final bool reached;

  @override
  Widget build(BuildContext context) {
    final ink = reached ? SoftErpTheme.successText : SoftErpTheme.textPrimary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
      decoration: BoxDecoration(
        color: reached ? SoftErpTheme.successBg : SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: reached ? SoftErpTheme.successBorder : SoftErpTheme.border,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: ink),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: ink,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One node: its picture, its name and the line under it.
class JournalCard extends StatelessWidget {
  const JournalCard({
    super.key,
    required this.name,
    required this.icon,
    required this.sub,
    required this.look,
    this.subIcon,
    this.subAccent = false,
    this.onTap,
    this.bottomRoom = 0,
  });

  final String name;
  final IconData icon;
  final String sub;
  final IconData? subIcon;

  /// The line under the name in the accent colour ("Pick one").
  final bool subAccent;
  final JournalLook look;
  final VoidCallback? onTap;

  /// Room left under the text for a bubble stuck to the card's foot.
  final double bottomRoom;

  @override
  Widget build(BuildContext context) {
    final accent = SoftErpTheme.accent;
    final (Color fill, Color edge, double width) = switch (look) {
      JournalLook.selected => (SoftErpTheme.cardSurface, accent, 2),
      JournalLook.now => (SoftErpTheme.cardSurface, accent, 2),
      JournalLook.done => (
        SoftErpTheme.successBg,
        SoftErpTheme.successBorder,
        1.2,
      ),
      JournalLook.timeUp => (
        SoftErpTheme.dangerBg,
        SoftErpTheme.dangerText,
        1.5,
      ),
      _ => (SoftErpTheme.cardSurface, SoftErpTheme.border, 1),
    };
    final faded = look == JournalLook.waiting;
    final subInk = switch (look) {
      JournalLook.done => SoftErpTheme.successText,
      JournalLook.now => accent,
      JournalLook.timeUp => SoftErpTheme.dangerText,
      _ => subAccent ? accent : SoftErpTheme.textSecondary,
    };
    final tileInk = switch (look) {
      JournalLook.done => SoftErpTheme.successText,
      JournalLook.now => Colors.white,
      JournalLook.timeUp => SoftErpTheme.dangerText,
      JournalLook.waiting => SoftErpTheme.textMuted,
      _ => accent,
    };
    final card = AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      width: _cardWidth,
      padding: EdgeInsets.fromLTRB(14, 12, 14, 12 + bottomRoom),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: edge, width: width),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: switch (look) {
                JournalLook.now => accent,
                JournalLook.done ||
                JournalLook.timeUp => SoftErpTheme.cardSurface,
                _ => SoftErpTheme.accentSoft,
              },
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 21, color: tileInk),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: faded
                        ? SoftErpTheme.textSecondary
                        : SoftErpTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    if (subIcon != null) ...[
                      Icon(subIcon, size: 15, color: subInk),
                      const SizedBox(width: 5),
                    ],
                    Flexible(
                      child: Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, color: subInk),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (look == JournalLook.done)
            Icon(
              Icons.check_rounded,
              size: 20,
              color: SoftErpTheme.successText,
            ),
        ],
      ),
    );
    return Opacity(
      opacity: faded ? 0.72 : 1,
      child: onTap == null
          ? card
          : MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(onTap: onTap, child: card),
            ),
    );
  }
}

/// One option: its name and its time.
class JournalBubble extends StatelessWidget {
  const JournalBubble({
    super.key,
    required this.name,
    required this.time,
    this.look = JournalBubbleLook.edit,
    this.onTap,
    this.icon,
  });

  final String name;
  final String time;
  final JournalBubbleLook look;
  final VoidCallback? onTap;

  /// A picture in front of the name, in place of the look's own.
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final accent = SoftErpTheme.accent;
    final (Color fill, Color edge, Color ink, IconData? mark) = switch (look) {
      JournalBubbleLook.edit => (
        SoftErpTheme.cardSurface,
        SoftErpTheme.border,
        SoftErpTheme.textPrimary,
        null,
      ),
      JournalBubbleLook.picked => (
        SoftErpTheme.successBg,
        SoftErpTheme.successBorder,
        SoftErpTheme.successText,
        Icons.check_rounded,
      ),
      JournalBubbleLook.now => (accent, accent, Colors.white, Icons.schedule),
      JournalBubbleLook.timeUp => (
        SoftErpTheme.dangerBg,
        SoftErpTheme.dangerText,
        SoftErpTheme.dangerText,
        Icons.alarm_rounded,
      ),
    };
    final shown = icon ?? mark;
    final bubble = Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: edge),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (shown != null) ...[
            Icon(
              shown,
              size: 16,
              color: look == JournalBubbleLook.edit ? SoftErpTheme.accent : ink,
            ),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: ink,
              ),
            ),
          ),
          if (time.isNotEmpty)
            Text(
              '  ·  $time',
              style: TextStyle(
                fontSize: 14,
                color: look == JournalBubbleLook.edit
                    ? SoftErpTheme.textSecondary
                    : ink,
              ),
            ),
        ],
      ),
    );
    return onTap == null
        ? bubble
        : MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(onTap: onTap, child: bubble),
          );
  }
}

/// A node's options side by side on the line, which runs on behind them.
class JournalBubbles extends StatelessWidget {
  const JournalBubbles({super.key, required this.bubbles, this.colour});

  final List<Widget> bubbles;
  final Color? colour;

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.center,
    children: [
      Positioned.fill(
        child: Center(child: JournalStretch(height: 200, colour: colour)),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Wrap(
          alignment: WrapAlignment.center,
          spacing: 30,
          runSpacing: 8,
          children: bubbles,
        ),
      ),
    ],
  );
}

/// The picture a node is drawn with: its own, or one guessed from its name.
IconData journalIcon(JournalStep step) =>
    pipelineStepIconData(step.icon ?? guessStepIcon(step.name));

/// [seconds] as a card says it, or '' for no time.
String journalTime(int? seconds) {
  if (seconds == null) return '';
  const hour = 3600;
  if (seconds % hour == 0) return notifySpan(seconds);
  final hours = seconds ~/ hour;
  final minutes = (seconds % hour + 59) ~/ 60;
  final rest = '$minutes min';
  if (hours == 0) return rest;
  return '$hours hour${hours == 1 ? '' : 's'} $rest';
}

/// A time as typed in a time box, read the way a calculator user types it:
/// a number alone is days (`2`), else a number and a unit (`4h`, `30m`,
/// `1w`, `1.5d`, `1 day 4 hours`). Hindi digits read as digits and capitals
/// as small letters. Empty is no time; [ok] false is a time that cannot be
/// read, kept out.
({bool ok, int? seconds}) readJournalTime(String typed) {
  const bad = (ok: false, seconds: null);
  const hindi = '०१२३४५६७८९';
  final text = String.fromCharCodes(
    typed.trim().toLowerCase().runes.map((rune) {
      final at = hindi.indexOf(String.fromCharCode(rune));
      return at < 0 ? rune : 0x30 + at;
    }),
  );
  if (text.isEmpty || text == 'no time') return (ok: true, seconds: null);
  final part = RegExp(r'(\d+(?:\.\d+)?)\s*([a-z]*)');
  var total = 0.0;
  var at = 0;
  for (final match in part.allMatches(text)) {
    if (text.substring(at, match.start).trim().isNotEmpty) return bad;
    at = match.end;
    final each = switch (match[2]!) {
      '' || 'd' || 'day' || 'days' => 24 * 3600,
      'h' || 'hr' || 'hrs' || 'hour' || 'hours' => 3600,
      'm' || 'min' || 'mins' || 'minute' || 'minutes' => 60,
      'w' || 'wk' || 'week' || 'weeks' => 7 * 24 * 3600,
      _ => 0,
    };
    if (each == 0) return bad;
    total += double.parse(match[1]!) * each;
  }
  if (at == 0 || text.substring(at).trim().isNotEmpty) return bad;
  final seconds = (total / 60).round() * 60;
  if (seconds <= 0 || seconds > 366 * 24 * 3600) return bad;
  return (ok: true, seconds: seconds);
}

/// Whether [node] is a text box's: the box's focus sits on a Focus inside
/// its EditableText, so the node's own widget is not the EditableText.
bool isTypingIn(FocusNode? node) {
  final context = node?.context;
  if (context == null) return false;
  return context.widget is EditableText ||
      context.findAncestorWidgetOfExactType<EditableText>() != null;
}

/// A change to the nodes, made on the pipeline as it is when it is made: a
/// name kept as a field is left and a time picked at once are two changes,
/// the second made on the first.
typedef JournalEdit =
    List<JournalStep> Function(PipelineGraph graph, List<JournalStep> steps);

/// A box at the right to put the cursor in once it is drawn: [id] is
/// `name`, `time`, `oname:<option>` or `otime:<option>`; [seed] is typed
/// over what it holds (a key pressed on a node), else all of it is chosen.
@immutable
class _Ask {
  const _Ask(this.id, this.serial, {this.seed});

  final String id;
  final int serial;
  final String? seed;
}

/// The keys, said in the tooltip over the line.
String _keysHelp() {
  final save = defaultTargetPlatform == TargetPlatform.macOS ? '⌘S' : 'Ctrl+S';
  return '↑ ↓   go to the node above or below\n'
      'Enter   type in the next box; at the last box, a new node\n'
      '+   add a variant\n'
      'Backspace   delete the node\n'
      'Esc   step back\n'
      '$save   publish';
}

/// The Pipelines screen's three places for the keys (doc 22, "Keyboard
/// path"): the list of pipelines, the chosen one's name, its nodes. The page
/// says how to reach the list and the name; the builder showing the nodes
/// says how to reach them, and how to publish.
class PipelineKeyPlaces {
  /// The list of pipelines takes the keys.
  VoidCallback? toList;

  /// The pipeline's name box takes the keys.
  VoidCallback? toName;

  /// Set by the builder in view: its nodes take the keys.
  VoidCallback? get onNodes => _onNodes;
  VoidCallback? _onNodes;
  set onNodes(VoidCallback? go) {
    _onNodes = go;
    // Asked for while the builder was still reading its pipeline (a new one
    // just made): it gets them once it is there.
    if (go == null || !_waiting) return;
    _waiting = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_onNodes == go) go();
    });
  }

  bool _waiting = false;

  /// Set by the builder in view: Ctrl+S / ⌘S.
  VoidCallback? publish;

  /// The nodes take the keys, now or once a builder is in view.
  bool toNodes() {
    final go = _onNodes;
    if (go == null) {
      _waiting = true;
      return false;
    }
    _waiting = false;
    go();
    return true;
  }

  /// The keys went somewhere else: a wait for the nodes is over.
  void stopWaiting() => _waiting = false;
}

/// The pipeline being built (owner's Figma, "1 · Build the pipeline"): the
/// line with a ⊕ between every two things on it, and the node pressed set
/// at the right — its name, its time, its variants.
///
/// Built to be used from the keyboard alone (doc 22, "Keyboard only"): the
/// line holds the keys while no box is being typed in — ↑ ↓ go from node to
/// node and its settings follow, a key typed starts its name, Enter goes
/// box to box and makes the next node at the last, + adds a variant,
/// Backspace asks to delete. Only plain keys, matched by the character they
/// type, so a laptop's Shift+= and a desktop's numpad + are both +.
class PipelineJournalBuilder extends StatefulWidget {
  const PipelineJournalBuilder({
    super.key,
    required this.graph,
    required this.steps,
    required this.editable,
    required this.selected,
    required this.onChange,
    required this.onSelect,
    required this.latest,
    this.onStartEdit,
    this.places,
  });

  final PipelineGraph graph;

  /// The screen's places for the keys: ← and Esc go to the list, ↑ on the
  /// first node to the name. With them the screen says where the keys are
  /// when it opens; without, the line takes them on opening.
  final PipelineKeyPlaces? places;

  /// The pipeline as it is now, which may be newer than [graph] when two
  /// changes come in one frame.
  final PipelineGraph Function() latest;

  /// [graph] as one line ([JournalPipeline.read]).
  final List<JournalStep> steps;
  final bool editable;

  /// The node whose settings are open at the right.
  final String? selected;
  final ValueChanged<PipelineGraph> onChange;
  final ValueChanged<String?> onSelect;

  /// Enter on a version that is only shown: start the next draft of it.
  final VoidCallback? onStartEdit;

  @override
  State<PipelineJournalBuilder> createState() => _PipelineJournalBuilderState();
}

class _PipelineJournalBuilderState extends State<PipelineJournalBuilder> {
  final FocusNode _keys = FocusNode(debugLabel: 'journal_line');
  _Ask? _ask;
  int _serial = 0;

  /// The node Backspace asked about: Enter deletes it, Esc keeps it.
  String? _deleting;

  /// A node just made by Enter and not named yet: Esc takes it away again.
  String? _fresh;

  /// Keys already written to the log once, so a key held down writes once.
  final Set<int> _told = <int>{};

  /// Each node's place on the line, to scroll the chosen one into view.
  final Map<String, GlobalKey> _places = <String, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    widget.places?.onNodes = _enterLine;
    _keys.addListener(_outline);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _takeKeys(opening: widget.places == null),
    );
  }

  /// The line's outline follows the keys.
  void _outline() {
    if (mounted) setState(() {});
  }

  /// Onto the nodes from the list or the name: the chosen node, or the
  /// first, is chosen and the line holds the keys.
  void _enterLine() {
    if (!mounted) return;
    final steps = _now;
    if (widget.selected == null && steps.isNotEmpty) {
      _select(steps.first.key);
    }
    _moving();
  }

  @override
  void didUpdateWidget(covariant PipelineJournalBuilder old) {
    super.didUpdateWidget(old);
    if (old.places != widget.places) {
      if (old.places?.onNodes == _enterLine) old.places!.onNodes = null;
      widget.places?.onNodes = _enterLine;
    }
    if (old.selected != widget.selected && _deleting != widget.selected) {
      _deleting = null;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _takeKeys();
      if (old.selected != widget.selected) _showChosen();
    });
  }

  @override
  void dispose() {
    if (widget.places?.onNodes == _enterLine) widget.places!.onNodes = null;
    _keys.removeListener(_outline);
    _keys.dispose();
    super.dispose();
  }

  /// The line takes the keys when nothing below the page holds them, and
  /// on [opening] from wherever they are (the sidebar item just clicked to
  /// get here keeps them otherwise) unless a box is being typed in.
  void _takeKeys({bool opening = false}) {
    if (!mounted) return;
    final now = FocusManager.instance.primaryFocus;
    if (now == null || now == _keys || _keys.ancestors.contains(now)) {
      _keys.requestFocus();
      return;
    }
    if (opening && !isTypingIn(now)) {
      AppFlowHooks.diagnostic?.call(
        'KEYS',
        'pipeline builder took the keys from ${now.debugLabel ?? now.runtimeType}',
      );
      _keys.requestFocus();
    }
  }

  /// The chosen node scrolled into view: on a laptop's short screen ↑ ↓
  /// would otherwise leave it below the edge.
  void _showChosen() {
    final place = _places[widget.selected]?.currentContext;
    if (!mounted || place == null) return;
    Scrollable.ensureVisible(
      place,
      alignment: 0.4,
      duration: const Duration(milliseconds: 160),
      alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
    );
  }

  List<JournalStep> get _now =>
      JournalPipeline.read(widget.latest()) ?? widget.steps;

  void _edit(JournalEdit edit) {
    final now = widget.latest();
    final steps = JournalPipeline.read(now);
    if (steps == null) return;
    widget.onChange(JournalPipeline.write(now, edit(now, steps)));
  }

  void _focus(String id, {String? seed}) =>
      setState(() => _ask = _Ask(id, ++_serial, seed: seed));

  void _select(String? key) {
    if (key != _fresh) _fresh = null;
    widget.onSelect(key);
  }

  /// Back to the line: the keys move from node to node again.
  void _moving() {
    setState(() => _ask = null);
    _keys.requestFocus();
  }

  // -- changes -----------------------------------------------------------------

  /// A new node at [at], its settings open and its name chosen to be typed
  /// over.
  void _put(int at) {
    late String key;
    _edit((graph, steps) {
      key = JournalPipeline.freshKey(graph, steps);
      return [
        ...steps.take(at),
        JournalStep(key: key, name: 'New node', notifyAfterS: 24 * 3600),
        ...steps.skip(at),
      ];
    });
    _select(key);
    _fresh = key;
    _focus('name');
  }

  /// Variants for a node that had none: two to start, each with the node's
  /// time; else one more. The cursor goes to the first new one's name.
  void _addVariant(String stepKey) {
    final step = _now.where((one) => one.key == stepKey).firstOrNull;
    if (step == null || !widget.editable) return;
    if (step.options.length >= kMostPipelineWays) return;
    String? first;
    _edit((graph, steps) {
      final taken = <String>{
        for (final one in steps) ...[
          one.key,
          for (final option in one.options) option.key,
          ?one.mergeKey,
        ],
      };
      String key() {
        final made = graph.freshKey(taken);
        taken.add(made);
        first ??= made;
        return made;
      }

      return [
        for (final now in steps)
          if (now.key != stepKey)
            now
          else if (!now.hasOptions)
            now.copyWith(
              forgetNotify: true,
              options: [
                for (final n in [1, 2])
                  JournalOption(
                    key: key(),
                    name: 'Variant $n',
                    notifyAfterS: now.notifyAfterS ?? 24 * 3600,
                  ),
              ],
            )
          else
            now.copyWith(
              options: [
                ...now.options,
                JournalOption(
                  key: key(),
                  name: 'Variant ${now.options.length + 1}',
                  notifyAfterS: now.options.last.notifyAfterS,
                ),
              ],
            ),
      ];
    });
    if (widget.selected != stepKey) _select(stepKey);
    if (first != null) _focus('oname:$first');
  }

  void _removeVariant(String stepKey, String gone) => _change(stepKey, (now) {
    final left = [
      for (final option in now.options)
        if (option.key != gone) option,
    ];
    if (left.length >= 2) return now.copyWith(options: left);
    return JournalStep(
      key: now.key,
      name: now.name,
      icon: now.icon,
      notifyAfterS: left.firstOrNull?.notifyAfterS,
    );
  });

  void _change(String stepKey, JournalStep Function(JournalStep now) to) =>
      _edit(
        (graph, steps) => [
          for (final one in steps) one.key == stepKey ? to(one) : one,
        ],
      );

  void _changeVariant(
    String stepKey,
    String key,
    JournalOption Function(JournalOption) to,
  ) => _change(
    stepKey,
    (now) => now.copyWith(
      options: [
        for (final option in now.options)
          option.key == key ? to(option) : option,
      ],
    ),
  );

  /// Takes [stepKey] out; the node above it (else below) is chosen next.
  void _delete(String stepKey) {
    final steps = _now;
    final at = steps.indexWhere((one) => one.key == stepKey);
    if (at < 0) return;
    final next = at > 0
        ? steps[at - 1].key
        : at + 1 < steps.length
        ? steps[at + 1].key
        : null;
    _edit(
      (_, steps) => [
        for (final one in steps)
          if (one.key != stepKey) one,
      ],
    );
    setState(() {
      _deleting = null;
      if (_fresh == stepKey) _fresh = null;
    });
    _select(next);
    _moving();
  }

  // -- the boxes at the right ------------------------------------------------

  /// The boxes of [step] in the order Enter goes through them.
  List<String> _boxes(JournalStep step) => [
    'name',
    if (!step.hasOptions)
      'time'
    else
      for (final option in step.options) ...[
        'oname:${option.key}',
        'otime:${option.key}',
      ],
  ];

  /// Enter in box [id] of [stepKey]: the next box, or after the last a new
  /// node under this one.
  void _next(String stepKey, String id) {
    final steps = _now;
    final at = steps.indexWhere((one) => one.key == stepKey);
    if (at < 0) return;
    final boxes = _boxes(steps[at]);
    final here = boxes.indexOf(id);
    if (id == 'name' && _fresh == stepKey) _fresh = null;
    if (here >= 0 && here + 1 < boxes.length) {
      _focus(boxes[here + 1]);
    } else if (widget.editable) {
      _put(at + 1);
    }
  }

  /// ↑ or ↓ in a box: the box above or below in this node's settings, as in
  /// a form (a node with variants has a name and a time for each); past the
  /// first or the last, back on the line with the node still open.
  void _walkBoxes(String stepKey, String id, int by) {
    final step = _now.where((one) => one.key == stepKey).firstOrNull;
    final boxes = step == null ? const <String>[] : _boxes(step);
    final to = boxes.indexOf(id) + by;
    if (boxes.contains(id) && to >= 0 && to < boxes.length) {
      _focus(boxes[to]);
      return;
    }
    _moving();
  }

  /// ↑ or ↓ on the line: the node above or below.
  void _step(int by) {
    final steps = _now;
    if (steps.isEmpty) return;
    final at = steps.indexWhere((one) => one.key == widget.selected);
    final to = at < 0
        ? (by > 0 ? 0 : steps.length - 1)
        : (at + by).clamp(0, steps.length - 1);
    _select(steps[to].key);
    _moving();
  }

  /// Esc in a box: what was typed is gone; a node just made and not named
  /// yet goes too.
  void _back(String stepKey, String id) {
    if (id == 'name' && _fresh == stepKey) {
      _delete(stepKey);
      return;
    }
    _moving();
  }

  // -- the keys on the line ----------------------------------------------------

  static bool _isPlus(KeyEvent event) =>
      event.logicalKey == LogicalKeyboardKey.numpadAdd ||
      event.character == '+' ||
      event.character == '=';

  static bool _isMinus(KeyEvent event) =>
      event.logicalKey == LogicalKeyboardKey.backspace ||
      event.logicalKey == LogicalKeyboardKey.delete ||
      event.logicalKey == LogicalKeyboardKey.numpadSubtract ||
      event.character == '-';

  static bool _isEnter(KeyEvent event) =>
      event.logicalKey == LogicalKeyboardKey.enter ||
      event.logicalKey == LogicalKeyboardKey.numpadEnter;

  /// A key that types a letter, a digit or a sign.
  static String? _typed(KeyEvent event) {
    final char = event.character;
    if (char == null || char.isEmpty || char.runes.length != 1) return null;
    final rune = char.runes.first;
    if (rune < 0x20 || rune == 0x7f) return null;
    return char;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    // Combinations (Ctrl+S, ⌘1, AltGr) belong to the app, not the line.
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final steps = _now;
    final open = steps.where((one) => one.key == widget.selected).firstOrNull;

    if (key == LogicalKeyboardKey.arrowDown) {
      _step(1);
      return KeyEventResult.handled;
    }
    final places = widget.places;
    if (key == LogicalKeyboardKey.arrowUp) {
      // Above the first node is the pipeline's name.
      final first =
          steps.isEmpty || open == null || open.key == steps.first.key;
      if (places?.toName != null && first) {
        places!.toName!();
      } else {
        _step(-1);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft && places?.toList != null) {
      places!.toList!();
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) return KeyEventResult.ignored;

    if (_deleting != null) {
      if (_isEnter(event)) {
        _delete(_deleting!);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.escape) {
        setState(() => _deleting = null);
        return KeyEventResult.handled;
      }
    }
    // Esc with a node open closes it (the page does); with none, out to the
    // list.
    if (key == LogicalKeyboardKey.escape &&
        open == null &&
        places?.toList != null) {
      places!.toList!();
      return KeyEventResult.handled;
    }

    if (_isEnter(event)) {
      if (!widget.editable) {
        widget.onStartEdit?.call();
        return KeyEventResult.handled;
      }
      if (steps.isEmpty) {
        _put(0);
      } else if (open == null) {
        _select(steps.first.key);
      } else {
        _focus('name');
      }
      return KeyEventResult.handled;
    }
    if (!widget.editable || open == null) return _untold(event);
    if (_isPlus(event)) {
      _addVariant(open.key);
      return KeyEventResult.handled;
    }
    if (_isMinus(event)) {
      setState(() => _deleting = open.key);
      return KeyEventResult.handled;
    }
    final typed = _typed(event);
    if (typed != null) {
      _focus('name', seed: typed);
      return KeyEventResult.handled;
    }
    return _untold(event);
  }

  /// A key the line has nothing for: written once to the app's log (and so
  /// to Sentry's trail), so a key that does nothing on a client's PC can be
  /// seen from here.
  KeyEventResult _untold(KeyEvent event) {
    final key = event.logicalKey;
    final quiet =
        key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.tab ||
        key == LogicalKeyboardKey.shiftLeft ||
        key == LogicalKeyboardKey.shiftRight ||
        key == LogicalKeyboardKey.capsLock ||
        key == LogicalKeyboardKey.numLock ||
        HardwareKeyboard.instance.logicalKeysPressed.length > 1;
    if (!quiet && _told.add(key.keyId)) {
      final line =
          'pipeline builder: no action for key "${key.keyLabel}" '
          '(logical 0x${key.keyId.toRadixString(16)}, physical '
          '0x${event.physicalKey.usbHidUsage.toRadixString(16)}, '
          'character ${event.character == null ? 'none' : '"${event.character}"'}'
          ', ${defaultTargetPlatform.name})';
      debugPrint(line);
      AppFlowHooks.diagnostic?.call('KEYS', line);
    }
    return KeyEventResult.ignored;
  }

  // -- drawing -----------------------------------------------------------------

  Widget _plus(int at) => Stack(
    alignment: Alignment.center,
    children: [
      const JournalStretch(height: 46),
      if (widget.editable)
        Tooltip(
          message: 'Put a node in here',
          child: Material(
            color: SoftErpTheme.cardSurface,
            shape: CircleBorder(
              side: BorderSide(color: SoftErpTheme.accent, width: 1.5),
            ),
            child: InkWell(
              key: ValueKey<String>('journal_put_$at'),
              customBorder: const CircleBorder(),
              canRequestFocus: false,
              onTap: () => _put(at),
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: Icon(
                  Icons.add_rounded,
                  size: 18,
                  color: SoftErpTheme.accent,
                ),
              ),
            ),
          ),
        ),
    ],
  );

  /// A node or its pill clicked: it opens (already open, it stays open; a
  /// second click closing it lost the node the keys had just opened). The
  /// × or Esc closes it.
  void _press(String key) {
    _select(key);
    _moving();
  }

  /// A node; one with variants carries a pill with how many, stuck to its
  /// foot, and either opens the variants at the right.
  Widget _node(JournalStep step) {
    final card = JournalCard(
      key: ValueKey<String>('journal_node_${step.key}'),
      name: step.name,
      icon: journalIcon(step),
      sub: step.hasOptions
          ? 'Pick one'
          : step.notifyAfterS == null
          ? 'No time set'
          : journalTime(step.notifyAfterS),
      subIcon: step.hasOptions || step.notifyAfterS == null
          ? null
          : Icons.schedule_rounded,
      subAccent: step.hasOptions,
      look: step.key == widget.selected
          ? JournalLook.selected
          : JournalLook.edit,
      onTap: () => _press(step.key),
      bottomRoom: step.hasOptions ? 14 : 0,
    );
    if (!step.hasOptions) return card;
    return Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.bottomCenter,
      children: [
        Padding(padding: const EdgeInsets.only(bottom: 18), child: card),
        Tooltip(
          message: [
            for (final option in step.options) option.name,
          ].join('  ·  '),
          child: JournalBubble(
            key: ValueKey<String>('journal_variants_${step.key}'),
            name: '${step.options.length} variants',
            time: '',
            icon: Icons.call_split_rounded,
            onTap: () => _press(step.key),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final steps = widget.steps;
    final open = steps.where((step) => step.key == widget.selected).firstOrNull;
    Widget lineFor({required bool left}) => Focus(
      focusNode: _keys,
      onKeyEvent: _onKey,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        // On release: a text box losing the click on press must not take
        // the focus back to nothing after the line asked for it.
        onPointerUp: (_) => _keys.requestFocus(),
        child: Stack(
          children: [
            Positioned.fill(
              child: ListView(
                padding: const EdgeInsets.symmetric(
                  vertical: 28,
                  horizontal: 20,
                ),
                children: [
                  Align(
                    alignment: left ? Alignment.topLeft : Alignment.topCenter,
                    child: Column(
                      children: [
                        const JournalEnd(
                          icon: Icons.bolt_rounded,
                          label: 'New order comes in',
                        ),
                        for (final (i, step) in steps.indexed) ...[
                          _plus(i),
                          KeyedSubtree(
                            key: _places.putIfAbsent(step.key, GlobalKey.new),
                            child: _node(step),
                          ),
                        ],
                        _plus(steps.length),
                        const JournalEnd(
                          icon: Icons.check_rounded,
                          label: 'Done',
                          reached: true,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              top: 14,
              right: 14,
              child: Tooltip(
                key: const ValueKey<String>('journal_keys_help'),
                message: _keysHelp(),
                textStyle: const TextStyle(
                  fontSize: 14,
                  color: Colors.white,
                  height: 1.5,
                ),
                child: Icon(
                  Icons.keyboard_outlined,
                  size: 24,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
            ),
            // Where the keys are: the line outlined while it holds them.
            if (_keys.hasPrimaryFocus)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: const ValueKey<String>('journal_line_has_keys'),
                    decoration: BoxDecoration(
                      border: Border.all(color: SoftErpTheme.accent, width: 2),
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    final panel = open == null
        ? null
        : KeyedSubtree(
            key: ValueKey<String>('journal_panel_${open.key}'),
            child: _panel(open),
          );
    return LayoutBuilder(
      builder: (context, room) {
        // A 1366×768 laptop at 125% (the client's likely PC) leaves the
        // builder about 520 wide: too narrow for the line and the panel side
        // by side, so the panel lies over the line's right side instead.
        if (room.maxWidth >= _sideBySide || panel == null) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: lineFor(left: false)),
              if (panel != null) ...[
                VerticalDivider(width: 1, color: SoftErpTheme.border),
                SizedBox(width: _panelWidth, child: panel),
              ],
            ],
          );
        }
        final over = room.maxWidth - 160 < _narrowPanel
            ? _narrowPanel
            : room.maxWidth - 160 > _panelWidth
            ? _panelWidth
            : room.maxWidth - 160;
        return Stack(
          children: [
            Positioned.fill(child: lineFor(left: true)),
            Positioned(
              top: 0,
              bottom: 0,
              right: 0,
              width: over > room.maxWidth ? room.maxWidth : over,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: SoftErpTheme.cardSurface,
                  border: Border(
                    left: BorderSide(
                      color: SoftErpTheme.textSecondary.withValues(alpha: 0.45),
                      width: 1.5,
                    ),
                  ),
                ),
                child: panel,
              ),
            ),
          ],
        );
      },
    );
  }

  /// A box's settings at the right: what Enter, ↑ ↓, + and Esc do in it.
  _BoxKeys _boxKeys(JournalStep step, String id) => _BoxKeys(
    id: id,
    ask: _ask,
    onEnter: () => _next(step.key, id),
    onStep: (by) => _walkBoxes(step.key, id, by),
    onBack: () => _back(step.key, id),
    onPlus: id == 'time' || id.startsWith('otime:')
        ? () => _addVariant(step.key)
        : null,
  );

  /// A node's settings at the right: name, time, variants.
  Widget _panel(JournalStep step) {
    final editable = widget.editable;
    final label = TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w600,
      color: SoftErpTheme.textSecondary,
    );
    return ColoredBox(
      color: SoftErpTheme.cardSurface,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 24),
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: SoftErpTheme.accent,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(journalIcon(step), size: 21, color: Colors.white),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  step.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey<String>('journal_panel_close'),
                tooltip: 'Close · Esc',
                onPressed: () {
                  _select(null);
                  _moving();
                },
                icon: Icon(
                  Icons.close_rounded,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
            ],
          ),
          if (_deleting == step.key) ...[
            const SizedBox(height: 14),
            Container(
              key: const ValueKey<String>('journal_delete_ask'),
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
              decoration: BoxDecoration(
                color: SoftErpTheme.dangerBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: SoftErpTheme.dangerText),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Delete ${step.name}?',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: SoftErpTheme.dangerText,
                      ),
                    ),
                  ),
                  Tooltip(
                    message: 'Enter',
                    child: TextButton(
                      key: const ValueKey<String>('journal_delete_yes'),
                      style: TextButton.styleFrom(
                        foregroundColor: SoftErpTheme.dangerText,
                      ),
                      onPressed: () => _delete(step.key),
                      child: const Text(
                        'Delete',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  Tooltip(
                    message: 'Esc',
                    child: TextButton(
                      key: const ValueKey<String>('journal_delete_no'),
                      onPressed: () {
                        setState(() => _deleting = null);
                        _moving();
                      },
                      child: const Text('Keep', style: TextStyle(fontSize: 15)),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 18),
          Text('Name', style: label),
          const SizedBox(height: 6),
          _KeptField(
            key: ValueKey<String>('journal_name_${step.key}'),
            text: step.name,
            enabled: editable,
            keys: _boxKeys(step, 'name'),
            onKept: (name) =>
                _change(step.key, (now) => now.copyWith(name: name)),
          ),
          if (!step.hasOptions) ...[
            const SizedBox(height: 18),
            Text('Time', style: label),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: SizedBox(
                width: 170,
                child: _TimeField(
                  key: ValueKey<String>('journal_time_${step.key}'),
                  seconds: step.notifyAfterS,
                  enabled: editable,
                  keys: _boxKeys(step, 'time'),
                  onKept: (seconds) => _change(
                    step.key,
                    (now) => now.copyWith(
                      notifyAfterS: seconds,
                      forgetNotify: seconds == null,
                    ),
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 18),
          Text('Variants', style: label),
          const SizedBox(height: 6),
          for (final option in step.options)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  Expanded(
                    child: _KeptField(
                      key: ValueKey<String>(
                        'journal_option_name_${option.key}',
                      ),
                      text: option.name,
                      enabled: editable,
                      keys: _boxKeys(step, 'oname:${option.key}'),
                      onKept: (name) => _changeVariant(
                        step.key,
                        option.key,
                        (now) => now.copyWith(name: name),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 112,
                    child: _TimeField(
                      key: ValueKey<String>(
                        'journal_option_time_${option.key}',
                      ),
                      seconds: option.notifyAfterS,
                      enabled: editable,
                      keys: _boxKeys(step, 'otime:${option.key}'),
                      onKept: (seconds) => _changeVariant(
                        step.key,
                        option.key,
                        (now) => now.copyWith(
                          notifyAfterS: seconds,
                          forgetNotify: seconds == null,
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    key: ValueKey<String>(
                      'journal_option_remove_${option.key}',
                    ),
                    tooltip: 'Take this variant out',
                    onPressed: editable
                        ? () => _removeVariant(step.key, option.key)
                        : null,
                    icon: Icon(
                      Icons.close_rounded,
                      size: 20,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: Tooltip(
              message: step.hasOptions
                  ? 'Another way this node can be done  ·  +'
                  : 'Two or more ways this node can be done, each with its '
                        'own time: self procured or client procured, one '
                        'machine or another  ·  +',
              child: TextButton.icon(
                key: const ValueKey<String>('journal_add_option'),
                onPressed: editable && step.options.length < kMostPipelineWays
                    ? () => _addVariant(step.key)
                    : null,
                icon: const Icon(Icons.add_rounded, size: 20),
                label: const Text(
                  'Add a variant',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ),
          const SizedBox(height: 28),
          Align(
            alignment: Alignment.centerLeft,
            child: Tooltip(
              message: 'Backspace',
              child: TextButton.icon(
                key: const ValueKey<String>('journal_delete_node'),
                style: TextButton.styleFrom(
                  foregroundColor: SoftErpTheme.dangerText,
                ),
                onPressed: editable ? () => _delete(step.key) : null,
                icon: const Icon(Icons.close_rounded, size: 20),
                label: const Text(
                  'Delete this node',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// What the keys do in one box at the right.
class _BoxKeys {
  const _BoxKeys({
    required this.id,
    required this.ask,
    required this.onEnter,
    required this.onStep,
    required this.onBack,
    this.onPlus,
  });

  final String id;
  final _Ask? ask;

  /// Enter, once what was typed is kept.
  final VoidCallback onEnter;

  /// ↑ (-1) or ↓ (1), once what was typed is kept.
  final ValueChanged<int> onStep;

  /// Esc, once what was typed is put back.
  final VoidCallback onBack;

  /// +, in a time box: a variant.
  final VoidCallback? onPlus;
}

/// The keys of a box at the right and its turn to take the cursor, shared
/// by the name box and the time box.
mixin _Boxed<T extends StatefulWidget> on State<T> {
  final TextEditingController controller = TextEditingController();
  final FocusNode focus = FocusNode();
  int _served = 0;

  _BoxKeys get keys;

  /// What the box holds when it is not being typed in.
  String get shown;

  /// Keeps what was typed; false when it cannot be kept, so the cursor
  /// stays.
  bool keep();

  void listenForLeaving() {
    focus.addListener(() {
      if (!focus.hasFocus) {
        if (!keep()) controller.text = shown;
      }
    });
  }

  /// Takes the cursor when the builder asked for this box.
  void answerAsk() {
    final ask = keys.ask;
    if (ask == null || ask.id != keys.id || ask.serial == _served) return;
    _served = ask.serial;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      focus.requestFocus();
      final seed = ask.seed;
      if (seed != null) {
        controller.value = TextEditingValue(
          text: seed,
          selection: TextSelection.collapsed(offset: seed.length),
        );
      } else {
        controller.selection = TextSelection(
          baseOffset: 0,
          extentOffset: controller.text.length,
        );
      }
    });
  }

  /// ↑ ↓ + Esc; Enter comes as the field's own submit, so a word half
  /// typed with a Hindi keyboard is finished, not cut off.
  KeyEventResult onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (controller.value.composing.isValid) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp) {
      if (!keep()) return KeyEventResult.handled;
      keys.onStep(key == LogicalKeyboardKey.arrowDown ? 1 : -1);
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.escape) {
      controller.text = shown;
      keys.onBack();
      return KeyEventResult.handled;
    }
    final plus = keys.onPlus;
    if (plus != null &&
        (key == LogicalKeyboardKey.numpadAdd ||
            event.character == '+' ||
            event.character == '=')) {
      if (!keep()) return KeyEventResult.handled;
      plus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void submitted() {
    if (!keep()) {
      focus.requestFocus();
      return;
    }
    keys.onEnter();
  }

  void disposeBox() {
    controller.dispose();
    focus.dispose();
  }
}

/// A name typed in, kept on Enter or when the box is left. An empty one is
/// not kept: the name it had comes back.
class _KeptField extends StatefulWidget {
  const _KeptField({
    super.key,
    required this.text,
    required this.enabled,
    required this.onKept,
    required this.keys,
  });

  final String text;
  final bool enabled;
  final ValueChanged<String> onKept;
  final _BoxKeys keys;

  @override
  State<_KeptField> createState() => _KeptFieldState();
}

class _KeptFieldState extends State<_KeptField> with _Boxed<_KeptField> {
  @override
  _BoxKeys get keys => widget.keys;

  @override
  String get shown => widget.text;

  @override
  void initState() {
    super.initState();
    controller.text = widget.text;
    listenForLeaving();
    answerAsk();
  }

  @override
  void didUpdateWidget(covariant _KeptField old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text && !focus.hasFocus) {
      controller.text = widget.text;
    }
    answerAsk();
  }

  @override
  void dispose() {
    disposeBox();
    super.dispose();
  }

  @override
  bool keep() {
    final typed = controller.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (typed.isEmpty) {
      controller.text = widget.text;
      return true;
    }
    if (typed != widget.text) widget.onKept(typed);
    return true;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: onKey,
    child: TextField(
      controller: controller,
      focusNode: focus,
      enabled: widget.enabled,
      maxLength: 60,
      style: TextStyle(fontSize: 15, color: SoftErpTheme.textPrimary),
      decoration: const InputDecoration(
        isDense: true,
        counterText: '',
        border: OutlineInputBorder(),
        contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      ),
      onEditingComplete: () {},
      onSubmitted: (_) => submitted(),
    ),
  );
}

/// How long a node or a variant may take, typed: `2` is 2 days, `4h` 4
/// hours ([readJournalTime]). A time that cannot be read keeps the cursor
/// and goes red; left like that, the time it had comes back.
class _TimeField extends StatefulWidget {
  const _TimeField({
    super.key,
    required this.seconds,
    required this.enabled,
    required this.onKept,
    required this.keys,
  });

  final int? seconds;
  final bool enabled;
  final ValueChanged<int?> onKept;
  final _BoxKeys keys;

  @override
  State<_TimeField> createState() => _TimeFieldState();
}

class _TimeFieldState extends State<_TimeField> with _Boxed<_TimeField> {
  bool _wrong = false;

  @override
  _BoxKeys get keys => widget.keys;

  @override
  String get shown => journalTime(widget.seconds);

  @override
  void initState() {
    super.initState();
    controller.text = shown;
    controller.addListener(() {
      if (_wrong) setState(() => _wrong = false);
    });
    listenForLeaving();
    answerAsk();
  }

  @override
  void didUpdateWidget(covariant _TimeField old) {
    super.didUpdateWidget(old);
    if (old.seconds != widget.seconds && !focus.hasFocus) {
      controller.text = shown;
    }
    answerAsk();
  }

  @override
  void dispose() {
    disposeBox();
    super.dispose();
  }

  @override
  bool keep() {
    final read = readJournalTime(controller.text);
    if (!read.ok) {
      if (focus.hasFocus) setState(() => _wrong = true);
      return false;
    }
    if (read.seconds != widget.seconds) widget.onKept(read.seconds);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final wrong = BorderSide(color: SoftErpTheme.dangerText, width: 1.5);
    return Tooltip(
      message: '2 = 2 days  ·  4h = 4 hours  ·  30m = 30 minutes',
      waitDuration: const Duration(milliseconds: 600),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: onKey,
        child: TextField(
          controller: controller,
          focusNode: focus,
          enabled: widget.enabled,
          style: TextStyle(fontSize: 15, color: SoftErpTheme.textPrimary),
          decoration: InputDecoration(
            isDense: true,
            hintText: 'No time',
            border: const OutlineInputBorder(),
            enabledBorder: _wrong
                ? OutlineInputBorder(borderSide: wrong)
                : null,
            focusedBorder: _wrong
                ? OutlineInputBorder(borderSide: wrong)
                : null,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 12,
            ),
          ),
          onEditingComplete: () {},
          onSubmitted: (_) => submitted(),
        ),
      ),
    );
  }
}

/// How a node of an order is coloured in its short row of capsules.
enum JobLineLook {
  /// Its pieces have gone on.
  done,

  /// Its pieces are here, within its time.
  now,

  /// Its pieces are here and one of its options is to be picked.
  pick,

  /// Its pieces are here past its time.
  timeUp,

  /// Nothing has reached it yet.
  waiting,
}

/// One node of an order in its short row: a capsule with the node's name and
/// what it is now, coloured by [look].
class JobLineCapsule extends StatelessWidget {
  const JobLineCapsule({
    super.key,
    required this.name,
    required this.detail,
    required this.look,
    this.selected = false,
  });

  final String name;

  /// The option taken, the time left, "Pick one" or "Time up"; may be empty.
  final String detail;
  final JobLineLook look;

  /// Its report is open beside the order: drawn with a ring round it.
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final (Color fill, Color edge, Color ink, IconData icon, double width) =
        switch (look) {
          JobLineLook.done => (
            SoftErpTheme.successBg,
            SoftErpTheme.successBorder,
            SoftErpTheme.successText,
            Icons.check_rounded,
            1.0,
          ),
          JobLineLook.now => (
            SoftErpTheme.accentSurface,
            SoftErpTheme.accent,
            SoftErpTheme.accent,
            Icons.schedule_rounded,
            2.0,
          ),
          JobLineLook.pick => (
            SoftErpTheme.warningBg,
            SoftErpTheme.warningBorder,
            SoftErpTheme.warningText,
            Icons.call_split_rounded,
            1.0,
          ),
          JobLineLook.timeUp => (
            SoftErpTheme.dangerBg,
            SoftErpTheme.dangerText,
            SoftErpTheme.dangerText,
            Icons.alarm_rounded,
            2.0,
          ),
          JobLineLook.waiting => (
            SoftErpTheme.sectionSurface,
            SoftErpTheme.border,
            SoftErpTheme.textSecondary,
            Icons.radio_button_unchecked_rounded,
            1.0,
          ),
        };
    final nameInk = look == JobLineLook.waiting
        ? SoftErpTheme.textPrimary
        : ink;
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: edge, width: width),
        boxShadow: selected
            ? [
                BoxShadow(
                  color: SoftErpTheme.accent.withAlpha(90),
                  spreadRadius: 4,
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: ink),
          const SizedBox(width: 6),
          Flexible(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: name,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: nameInk,
                    ),
                  ),
                  if (detail.isNotEmpty)
                    TextSpan(
                      text: ' · $detail',
                      style: TextStyle(color: ink),
                    ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14),
            ),
          ),
        ],
      ),
    );
  }
}

/// The arrow between two capsules of an order's short row.
class JobLineArrow extends StatelessWidget {
  const JobLineArrow({super.key});

  @override
  Widget build(BuildContext context) => Icon(
    Icons.arrow_right_alt_rounded,
    size: 20,
    color: SoftErpTheme.textMuted,
  );
}
