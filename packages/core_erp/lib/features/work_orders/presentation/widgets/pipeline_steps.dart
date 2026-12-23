import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/utils/quantity_shorthand.dart';
import '../../../../core/widgets/labelled_field.dart';
import '../../../process_routes/domain/pipeline_graph.dart';
import '../../../process_routes/domain/pipeline_tracking.dart';
import '../../../process_routes/domain/process_stage.dart';
import '../../domain/work_order_models.dart' show JobLots;
import 'pipeline_node.dart' show tidyPipelineName;

/// A pipeline as a list of steps (doc 22 S1; owner, 2026-12-22, from his
/// Figma "Pipeline Template — idle time per stage"): what happens when an
/// order comes in, each step numbered on a card with its picture, the line
/// under its title and how long pieces may wait at it before the owner is
/// told, and "Done" at the end. A ⊕ between two steps puts a step there.
///
/// The same version the drawing shows, changed through the same edits: a
/// decision made on the floor right after a step is that step's "If" rows,
/// and the steps down each of its ways are listed under the card. A pipeline
/// whose ways cross instead of nesting cannot be a list: it is shown as a
/// drawing.
///
/// A way back (doc 22 S2: "if it fails, rework and inspect again, up to 2
/// times") ends its way with "Back to step N", the times beside it. With
/// [PipelineSteps.lots] it is one order's run: each card says where its
/// pieces are, and every rework the order went through is listed again under
/// the step it went back from, "Rework 1", "Rework 2", the pipeline as drawn
/// unchanged (owner, 2026-12-22: "it got to 14 or 16 steps due to rewinds").
class PipelineSteps extends StatefulWidget {
  const PipelineSteps({
    super.key,
    required this.graph,
    required this.title,
    required this.editable,
    required this.selected,
    required this.stages,
    required this.onChange,
    required this.onSelect,
    required this.onSay,
    this.onDrawing,
    this.notAList,
    this.numbers,
    this.lots,
    this.floorAt,
    this.onFloor,
    this.floorStrip,
  });

  final PipelineGraph graph;

  /// The pipeline's name, over the steps.
  final String title;

  /// A draft: steps can be put in, moved and taken out.
  final bool editable;

  /// The node whose settings are open at the right.
  final String? selected;

  /// The shop's stages, offered as a step's name is typed.
  final List<ProcessStage> stages;

  final ValueChanged<PipelineGraph> onChange;
  final ValueChanged<String?> onSelect;
  final ValueChanged<String> onSay;

  /// Shows it as a drawing; null when there is no switch to one.
  final VoidCallback? onDrawing;

  /// What stands in for the list when its ways cross: the drawing, where the
  /// list is the only view (the Pipelines screen); else a line saying so.
  final Widget Function()? notAList;

  /// The floor's numbers for this version (doc 21 P5), when it has orders.
  final PipelineTracking? numbers;

  /// One order's pieces, when the list is that order's run (doc 22 S2).
  final JobLots? lots;

  /// The card whose pieces are being moved: a node, on a rework pass.
  final ({String key, int pass})? floorAt;

  /// A card pressed on an order's run.
  final ValueChanged<({String key, int pass})>? onFloor;

  /// What can be done with the pieces at a node on a pass, under its card.
  final Widget Function(String key, int pass)? floorStrip;

  @override
  State<PipelineSteps> createState() => _PipelineStepsState();
}

/// The ways a step's card says how long pieces may wait there, in seconds.
const List<int> kPipelineNotifyChoices = [
  4 * 3600,
  8 * 3600,
  24 * 3600,
  2 * 24 * 3600,
  3 * 24 * 3600,
  5 * 24 * 3600,
  7 * 24 * 3600,
  14 * 24 * 3600,
];

/// [seconds] as a step's card says it: "2 days", "1 week", "4 hours".
String notifySpan(int seconds) {
  const hour = 3600;
  const day = 24 * hour;
  String count(int n, String word) => '$n $word${n == 1 ? '' : 's'}';
  if (seconds % (7 * day) == 0) return count(seconds ~/ (7 * day), 'week');
  if (seconds % day == 0) return count(seconds ~/ day, 'day');
  if (seconds % hour == 0) return count(seconds ~/ hour, 'hour');
  return count((seconds / hour).ceil(), 'hour');
}

/// The picture of [icon].
IconData pipelineStepIconData(PipelineStepIcon icon) => switch (icon) {
  PipelineStepIcon.material => Icons.inventory_2_outlined,
  PipelineStepIcon.buying => Icons.shopping_cart_outlined,
  PipelineStepIcon.outside => Icons.layers_outlined,
  PipelineStepIcon.shipping => Icons.local_shipping_outlined,
  PipelineStepIcon.machining => Icons.settings_outlined,
  PipelineStepIcon.quality => Icons.verified_user_outlined,
  PipelineStepIcon.approval => Icons.how_to_reg_outlined,
  PipelineStepIcon.wait => Icons.schedule_rounded,
  PipelineStepIcon.problem => Icons.warning_amber_rounded,
};

/// The colour of [icon]'s picture, lighter on the dark theme.
Color pipelineStepHue(PipelineStepIcon icon) {
  final hue = switch (icon) {
    PipelineStepIcon.material => const Color(0xFF2563EB),
    PipelineStepIcon.buying => const Color(0xFF7C3AED),
    PipelineStepIcon.outside => const Color(0xFFB45309),
    PipelineStepIcon.shipping => const Color(0xFF0E7490),
    PipelineStepIcon.machining => const Color(0xFF0F766E),
    PipelineStepIcon.quality => const Color(0xFF15803D),
    PipelineStepIcon.approval => const Color(0xFF4B5563),
    PipelineStepIcon.wait => const Color(0xFF4B5563),
    PipelineStepIcon.problem => const Color(0xFFDC2626),
  };
  return SoftErpTheme.isDark ? Color.lerp(hue, Colors.white, 0.35)! : hue;
}

/// The picture a step without one chosen is shown with, guessed from its
/// name. Only shown, never kept.
PipelineStepIcon guessStepIcon(String name) {
  final said = name.toLowerCase();
  bool has(List<String> words) => words.any(said.contains);
  if (has(['material', 'stock', 'raw', 'cut', 'saw'])) {
    return PipelineStepIcon.material;
  }
  if (has(['buy', 'purchase', 'quote', 'vendor', 'supplier'])) {
    return PipelineStepIcon.buying;
  }
  if (has(['inspect', 'quality', 'qc', 'check', 'cmm', 'test'])) {
    return PipelineStepIcon.quality;
  }
  if (has(['pack', 'ship', 'dispatch', 'deliver'])) {
    return PipelineStepIcon.shipping;
  }
  if (has(['anodi', 'plat', 'heat', 'outside', 'coat', 'paint', 'finish'])) {
    return PipelineStepIcon.outside;
  }
  if (has(['approv', 'sign'])) return PipelineStepIcon.approval;
  if (has(['wait', 'hold', 'dry', 'cure'])) return PipelineStepIcon.wait;
  if (has(['rework', 'scrap', 'reject'])) return PipelineStepIcon.problem;
  return PipelineStepIcon.machining;
}

/// Thrown while walking a graph that cannot be shown as a list.
class _NotAList implements Exception {
  const _NotAList();
}

class _PipelineStepsState extends State<PipelineSteps> {
  /// The ⊕ pressed: its pictures are open on this line.
  PipelineLine? _adding;

  /// A picture chosen: the new step's name is being typed onto this line.
  PipelineLine? _typingOn;
  PipelineStepIcon _typingIcon = PipelineStepIcon.machining;
  final TextEditingController _typed = TextEditingController();

  /// "Add an If" pressed on this split or decision.
  String? _wayFor;
  final TextEditingController _wayLabel = TextEditingController();
  final TextEditingController _wayStep = TextEditingController();

  /// Where a new "If" goes after its step: on (null), or back to this
  /// earlier stage, at most [_wayTimes] times (doc 22 S2).
  String? _wayBack;
  int _wayTimes = 2;

  /// Delete chosen on this step's menu; it asks once more.
  String? _sure;

  /// Steps counted so far while the list is laid out, and each one's number.
  int _count = 0;
  final Set<String> _seen = <String>{};
  final Map<String, int> _numberOf = <String, int>{};

  bool get _job => widget.lots != null;

  PipelineGraph get _g => widget.graph;

  @override
  void didUpdateWidget(PipelineSteps old) {
    super.didUpdateWidget(old);
    final lines = widget.graph.lines.toSet();
    if (_adding != null && !lines.contains(_adding)) _adding = null;
    if (_typingOn != null && !lines.contains(_typingOn)) _typingOn = null;
    if (_wayFor != null && widget.graph.node(_wayFor!) == null) _wayFor = null;
    if (!widget.editable) {
      _adding = null;
      _typingOn = null;
      _wayFor = null;
      _sure = null;
    }
  }

  @override
  void dispose() {
    _typed.dispose();
    _wayLabel.dispose();
    _wayStep.dispose();
    super.dispose();
  }

  void _close() => setState(() {
    _adding = null;
    _typingOn = null;
    _wayFor = null;
    _wayBack = null;
    _wayTimes = 2;
    _typed.clear();
  });

  // -- changes ----------------------------------------------------------------

  void _pickIcon(PipelineLine line, PipelineStepIcon icon) => setState(() {
    _adding = null;
    _typingOn = line;
    _typingIcon = icon;
    _typed.clear();
  });

  void _putStep([String? chosen]) {
    final line = _typingOn;
    if (line == null) return;
    final name = tidyPipelineName(chosen ?? _typed.text);
    if (name.isEmpty) return _close();
    if (name.length > 60) {
      return widget.onSay('Keep a step name under 60 characters.');
    }
    if (_g.nodes.length >= kMostPipelineNodes - 1) {
      return widget.onSay('A pipeline has at most $kMostPipelineNodes nodes.');
    }
    final key = _g.freshKey();
    final icon = _typingIcon;
    _close();
    widget.onChange(
      _g.insertOn(
        line,
        PipelineGraphNode(
          key: key,
          kind: PipelineNodeKind.operation,
          name: name,
          icon: icon,
        ),
      ),
    );
  }

  /// A split or a decision made on the floor put on [line], and its first
  /// "If" asked for at once.
  void _putBranch(PipelineLine line, PipelineNodeKind kind) {
    if (_g.nodes.length >= kMostPipelineNodes - 2) {
      return widget.onSay('A pipeline has at most $kMostPipelineNodes nodes.');
    }
    final key = _g.freshKey();
    final split = kind == PipelineNodeKind.split;
    widget.onChange(
      _g.insertOn(
        line,
        PipelineGraphNode(
          key: key,
          kind: kind,
          decided: split ? null : PipelineDecided.floor,
        ),
        firstWay: split ? 'Way 1' : 'Otherwise',
      ),
    );
    setState(() {
      _adding = null;
      _wayFor = key;
      _wayBack = null;
      _wayTimes = 2;
      _wayLabel.clear();
      _wayStep.clear();
    });
  }

  void _putWay(PipelineGraphNode branch) {
    final step = tidyPipelineName(_wayStep.text);
    final back = _wayBack;
    if (step.isEmpty && back == null) {
      return widget.onSay('Name the step this way starts with.');
    }
    if (step.length > 60) {
      return widget.onSay('Keep a step name under 60 characters.');
    }
    var label = tidyPipelineName(_wayLabel.text);
    if (label.length > 40) {
      return widget.onSay('Keep what it says under 40 characters.');
    }
    final ways = _g.allOut(branch.key);
    if (ways.length >= kMostPipelineWays) {
      return widget.onSay('At most $kMostPipelineWays ways out of one step.');
    }
    final taken = {for (final line in ways) line.label.toLowerCase()};
    if (label.isEmpty) {
      var n = ways.length + 1;
      while (taken.contains('way $n')) {
        n += 1;
      }
      label = 'Way $n';
    }
    if (taken.contains(label.toLowerCase())) {
      return widget.onSay('Two ways are called $label.');
    }
    if (back != null) {
      final times = _wayTimes;
      final next = _g.addBackWay(
        branch.key,
        step.isEmpty
            ? null
            : PipelineGraphNode(
                key: _g.freshKey(),
                kind: PipelineNodeKind.operation,
                name: step,
                icon: guessStepIcon(step),
              ),
        label,
        back,
        times,
      );
      setState(() {
        _wayFor = null;
        _wayBack = null;
        _wayTimes = 2;
        _wayLabel.clear();
        _wayStep.clear();
      });
      return widget.onChange(next);
    }
    final next = _g.addWay(
      branch.key,
      PipelineGraphNode(
        key: _g.freshKey(),
        kind: PipelineNodeKind.operation,
        name: step,
        icon: guessStepIcon(step),
      ),
      label,
    );
    if (next == null) return widget.onSay('Its ways do not meet again.');
    setState(() {
      _wayFor = null;
      _wayLabel.clear();
      _wayStep.clear();
    });
    widget.onChange(next);
  }

  void _changeNode(
    String key,
    PipelineGraphNode Function(PipelineGraphNode) to,
  ) => widget.onChange(_g.changeNode(key, to));

  // -- the list ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    _count = 0;
    _seen.clear();
    _numberOf.clear();
    List<Widget> rows;
    try {
      final start = _g.nodes
          .where((one) => one.kind == PipelineNodeKind.start)
          .toList();
      if (start.length != 1) throw const _NotAList();
      rows = _run(start.single.key, null, 0);
      // Merges are walked past; every other node must have been listed.
      for (final node in _g.nodes) {
        if (node.kind != PipelineNodeKind.merge && !_seen.contains(node.key)) {
          throw const _NotAList();
        }
      }
    } on _NotAList {
      return _notAList();
    }
    final steps = _g.nodes
        .where((one) => one.kind == PipelineNodeKind.operation)
        .length;
    var rules = 0;
    for (final node in _g.nodes) {
      if (node.kind.branches) rules += _g.allOut(node.key).length;
    }
    final numbers = widget.numbers;
    final orders = numbers?.orders ?? 0;
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): _close,
      },
      child: SingleChildScrollView(
        key: const ValueKey<String>('steps_list'),
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 28),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.title,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _chip('steps_count', '$steps step${steps == 1 ? '' : 's'}'),
                    if (rules > 0)
                      _chip(
                        'steps_rules',
                        '$rules “If” rule${rules == 1 ? '' : 's'}',
                      ),
                    if (numbers != null && orders > 0) ...[
                      _chip(
                        'steps_orders',
                        'Used by $orders order${orders == 1 ? '' : 's'}',
                        tip:
                            '${formatIndianNumber(numbers.open)} not done yet\n'
                            '${formatIndianNumber(numbers.pieces)} pieces '
                            'asked for',
                      ),
                      if (numbers.made > 0)
                        _chip(
                          'steps_made',
                          '${formatIndianNumber(numbers.made)} made',
                          tip: [
                            '${formatIndianNumber(numbers.made)} pieces made',
                            if (numbers.scrapped > 0)
                              '${formatIndianNumber(numbers.scrapped)} '
                                  'scrapped',
                          ].join('\n'),
                        ),
                      if (numbers.leadOrders > 0)
                        _chip(
                          'steps_lead',
                          '~${spanText(numbers.leadS)} an order',
                          tip:
                              'An order takes ${spanText(numbers.leadS)} from '
                              'its order to Done on average '
                              '(${formatIndianNumber(numbers.leadOrders)} '
                              '${numbers.leadOrders == 1 ? 'order' : 'orders'})',
                        ),
                    ],
                  ],
                ),
                const SizedBox(height: 16),
                ...rows,
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _notAList() =>
      widget.notAList?.call() ??
      Center(
        key: const ValueKey<String>('steps_not_a_list'),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Its ways cross, so it is shown as a drawing',
              style: TextStyle(fontSize: 15, color: SoftErpTheme.textSecondary),
            ),
            if (widget.onDrawing != null) ...[
              const SizedBox(height: 10),
              TextButton.icon(
                key: const ValueKey<String>('steps_open_drawing'),
                onPressed: widget.onDrawing,
                icon: const Icon(Icons.account_tree_outlined, size: 18),
                label: const Text(
                  'Open Drawing',
                  style: TextStyle(fontSize: 14),
                ),
              ),
            ],
          ],
        ),
      );

  Widget _chip(String key, String text, {String? tip}) {
    final chip = Container(
      key: ValueKey<String>(key),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w500,
          color: SoftErpTheme.textSecondary,
        ),
      ),
    );
    return tip == null ? chip : Tooltip(message: tip, child: chip);
  }

  void _see(String key) {
    if (!_seen.add(key)) throw const _NotAList();
  }

  PipelineLine _onlyOut(String key) {
    final outs = _g.out(key);
    if (outs.length != 1) throw const _NotAList();
    return outs.single;
  }

  /// The rows from [key] until [until] (a merge; null for the End).
  List<Widget> _run(String key, String? until, int depth) {
    final rows = <Widget>[];
    String? at = key;
    var first = true;
    while (at != null && at != until) {
      final node = _g.node(at);
      if (node == null) throw const _NotAList();
      _see(at);
      switch (node.kind) {
        case PipelineNodeKind.start:
          rows.add(_trigger(node));
          final line = _onlyOut(at);
          rows.add(_insert(line, depth));
          at = line.to;
        case PipelineNodeKind.end:
          if (until != null) throw const _NotAList();
          rows.add(_done(node));
          at = null;
        case PipelineNodeKind.merge:
          throw const _NotAList();
        case PipelineNodeKind.operation:
          _count += 1;
          final number = _count;
          _numberOf[at] = number;
          // The last step of a way back: its pieces go round again.
          final back = _g.backFrom(at);
          if (back != null && _g.out(at).isEmpty) {
            rows.add(_step(node, '$number', depth, first: first));
            rows.add(_backRow(back, depth));
            return rows;
          }
          final line = _onlyOut(at);
          final next = _g.node(line.to);
          final rules =
              next != null &&
                  next.kind == PipelineNodeKind.decision &&
                  next.decided == PipelineDecided.floor &&
                  line.to != until
              ? next
              : null;
          if (rules == null) {
            rows.add(_step(node, '$number', depth, first: first));
            rows.add(_insert(line, depth));
            at = line.to;
          } else {
            _see(rules.key);
            rows.add(_step(node, '$number', depth, first: first, rules: rules));
            at = _past(rules, depth, rows);
          }
        case PipelineNodeKind.split:
        case PipelineNodeKind.decision:
          rows.add(_branch(node, depth, first: first));
          at = _past(node, depth, rows);
      }
      first = false;
    }
    if (until != null && at != until) throw const _NotAList();
    return rows;
  }

  /// The ways out of [branch] put under its card into [rows], and where the
  /// run goes on: after its merge, or down its one way on when every other
  /// way goes back (doc 22 S2).
  String _past(PipelineGraphNode branch, int depth, List<Widget> rows) {
    final onward = _g.onwardOf(branch.key);
    if (onward != null) {
      rows.addAll(_ways(branch, null, depth));
      rows.addAll(_reworks(branch, depth));
      rows.add(_insert(onward, depth));
      return onward.to;
    }
    final merge = _g.mergeOf(branch.key);
    if (merge == null) throw const _NotAList();
    rows.addAll(_ways(branch, merge, depth));
    rows.addAll(_reworks(branch, depth));
    _see(merge);
    final after = _onlyOut(merge);
    rows.add(_insert(after, depth));
    return after.to;
  }

  /// The steps down each way out of [branch] that has any, under its card;
  /// a way back says where it goes.
  List<Widget> _ways(PipelineGraphNode branch, String? merge, int depth) {
    final rows = <Widget>[];
    final onward = _g.onwardOf(branch.key);
    for (final way in _g.allOut(branch.key)) {
      if (way.to == merge || way == onward) continue;
      rows.add(_Nest(depth: depth + 1, child: _wayHeading(branch, way)));
      if (way.back) {
        rows.add(_backRow(way, depth + 1));
        continue;
      }
      rows.add(_insert(way, depth + 1));
      rows.addAll(_run(way.to, merge, depth + 1));
    }
    return rows;
  }

  String _times(int n) => n == 1
      ? 'once'
      : n == 2
      ? 'twice'
      : '$n times';

  /// Where way back [back] goes: "back to step 2".
  String _backWord(PipelineLine back) {
    final number = _numberOf[back.to];
    return number == null
        ? 'back to ${_g.node(back.to)?.shown ?? 'an earlier step'}'
        : 'back to step $number';
  }

  /// The end of a way back: the step it goes back to, and at most how many
  /// times the same pieces go round.
  Widget _backRow(PipelineLine back, int depth) {
    final to = _g.node(back.to);
    final number = _numberOf[back.to];
    final times = back.mostTimes ?? 1;
    final said = [
      number == null ? 'Back to' : 'Back to step $number',
      ?to?.shown,
    ].join(' · ');
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: SoftErpTheme.sectionSurface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Text(
        'Up to ${_times(times)}',
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: SoftErpTheme.textSecondary,
        ),
      ),
    );
    return _railed(
      key: ValueKey<String>('steps_back_${back.from}'),
      depth: depth,
      last: true,
      top: 12,
      marker: _marker(
        fill: SoftErpTheme.cardSurface,
        border: SoftErpTheme.borderStrong,
        child: Icon(
          Icons.replay_rounded,
          size: 15,
          color: SoftErpTheme.textSecondary,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Flexible(
              child: Text(
                said,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: 10),
            if (widget.editable)
              PopupMenuButton<int>(
                key: ValueKey<String>('steps_times_${back.from}'),
                tooltip: 'At most how many times the same pieces go back',
                onSelected: (n) => widget.onChange(_g.backTimes(back, n)),
                itemBuilder: (_) => [
                  for (var n = 1; n <= kMostPipelineTimes; n += 1)
                    CheckedPopupMenuItem<int>(
                      key: ValueKey<String>('steps_times_${back.from}_$n'),
                      value: n,
                      checked: n == times,
                      child: Text(
                        _times(n),
                        style: const TextStyle(fontSize: 14),
                      ),
                    ),
                ],
                child: pill,
              )
            else
              Tooltip(
                message: 'The same pieces go back at most ${_times(times)}',
                child: pill,
              ),
          ],
        ),
      ),
    );
  }

  /// On an order's run: each rework its pieces went through after
  /// [decision], the steps it goes round listed again on that pass.
  List<Widget> _reworks(PipelineGraphNode decision, int depth) {
    final lots = widget.lots;
    if (lots == null) return const [];
    final backs = [
      for (final way in _g.allOut(decision.key))
        if (_g.goesBack(way)) way,
    ];
    if (backs.isEmpty) return const [];
    final first = backs.first;
    final backLine = first.back
        ? first
        : _g.backFrom(_g.wayNodes(first).lastOrNull ?? '');
    if (backLine == null) return const [];
    // The stages from the one gone back to up to the decision.
    final round = <String>[];
    final seen = <String>{};
    String? at = backLine.to;
    while (at != null && at != decision.key && seen.add(at)) {
      round.add(at);
      final on = _g.out(at);
      at = on.length == 1 ? on.single.to : null;
    }
    if (at != decision.key || round.isEmpty) return const [];
    final reworked = [for (final way in backs) ..._g.wayNodes(way)];
    final keys = {...round, decision.key, ...reworked};
    var most = 0;
    for (final visit in lots.visits) {
      if (keys.contains(visit.nodeKey) && visit.pass > most) most = visit.pass;
    }
    final rows = <Widget>[];
    for (var pass = 1; pass <= most; pass += 1) {
      rows.add(_reworkHeading(backLine.to, pass, depth + 1));
      for (final key in round) {
        final node = _g.node(key);
        if (node == null || node.kind != PipelineNodeKind.operation) continue;
        rows.add(
          _step(
            node,
            '${_numberOf[key] ?? ''}',
            depth + 1,
            first: false,
            rules: key == round.last ? decision : null,
            pass: pass,
          ),
        );
      }
      for (final key in reworked) {
        final node = _g.node(key);
        if (node == null || node.kind != PipelineNodeKind.operation) continue;
        rows.add(
          _step(
            node,
            '${_numberOf[key] ?? ''}',
            depth + 2,
            first: false,
            pass: pass,
          ),
        );
      }
    }
    return rows;
  }

  /// "Rework 1", and how many pieces came back to [to] on it.
  Widget _reworkHeading(String to, int pass, int depth) {
    final came = widget.lots?.visitAt(to, pass)?.came ?? 0;
    return _Nest(
      key: ValueKey<String>('steps_rework_$pass'),
      depth: depth,
      child: Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 4),
        child: Row(
          children: [
            Icon(
              Icons.replay_rounded,
              size: 18,
              color: SoftErpTheme.warningText,
            ),
            const SizedBox(width: 8),
            Text(
              'Rework $pass',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: SoftErpTheme.textPrimary,
              ),
            ),
            if (came > 0) ...[
              const SizedBox(width: 10),
              Text(
                '${formatIndianNumber(came)} came back',
                style: TextStyle(
                  fontSize: 14,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _wayHeading(PipelineGraphNode branch, PipelineLine way) => Padding(
    padding: const EdgeInsets.only(top: 4, bottom: 2),
    child: Row(
      children: [
        Icon(
          branch.kind == PipelineNodeKind.split
              ? Icons.call_split_rounded
              : Icons.alt_route_rounded,
          size: 17,
          color: SoftErpTheme.textSecondary,
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            _wayWord(branch, way.label),
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: SoftErpTheme.textSecondary,
            ),
          ),
        ),
      ],
    ),
  );

  String _wayWord(PipelineGraphNode branch, String label) => switch (branch) {
    PipelineGraphNode(kind: PipelineNodeKind.split) => label,
    PipelineGraphNode(decided: PipelineDecided.order) => 'Done as $label',
    _ => 'If $label',
  };

  // -- the rail ---------------------------------------------------------------

  Widget _line({double? height, bool hidden = false}) => Container(
    width: 2,
    height: height,
    color: hidden ? Colors.transparent : SoftErpTheme.borderStrong,
  );

  /// A row with the rail at its left: [marker] on it, [child] beside it.
  Widget _railed({
    required Key key,
    required int depth,
    required Widget marker,
    required Widget child,
    bool first = false,
    bool last = false,
    double top = 20,
  }) => _Nest(
    key: key,
    depth: depth,
    child: IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 28,
            child: Column(
              children: [
                _line(height: top, hidden: first && depth == 0),
                marker,
                Expanded(child: _line(hidden: last)),
              ],
            ),
          ),
          const SizedBox(width: 20),
          Expanded(child: child),
        ],
      ),
    ),
  );

  Widget _marker({required Color fill, Color? border, Widget? child}) =>
      Container(
        width: 28,
        height: 28,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: fill,
          border: border == null ? null : Border.all(color: border, width: 1.5),
        ),
        child: child,
      );

  Widget _numberMarker(String number) => _marker(
    fill: SoftErpTheme.cardSurface,
    border: SoftErpTheme.borderStrong,
    child: Text(
      number,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: SoftErpTheme.textPrimary,
      ),
    ),
  );

  // -- between two steps ------------------------------------------------------

  String _between(PipelineLine line) {
    final next = _g.node(line.to);
    if (_count == 0) return 'Add before step 1';
    if (next?.kind == PipelineNodeKind.end) return 'Add after step $_count';
    if (next?.kind == PipelineNodeKind.merge) return 'Add after step $_count';
    return 'Add between $_count and ${_count + 1}';
  }

  Widget _insert(PipelineLine line, int depth) {
    final key = 'steps_add_${line.from}_${line.to}';
    if (!widget.editable) {
      return _Nest(
        key: ValueKey<String>('steps_gap_${line.from}_${line.to}'),
        depth: depth,
        child: Padding(
          padding: const EdgeInsets.only(left: 13),
          child: Align(
            alignment: Alignment.centerLeft,
            child: _line(height: 14),
          ),
        ),
      );
    }
    final open = _adding == line;
    final typing = _typingOn == line;
    final hue = SoftErpTheme.accent;
    return _Nest(
      depth: depth,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 28,
                child: Column(
                  children: [
                    _line(height: 5),
                    Tooltip(
                      message: 'Put a step here',
                      child: InkWell(
                        key: ValueKey<String>(key),
                        customBorder: const CircleBorder(),
                        onTap: () => setState(() {
                          _adding = open ? null : line;
                          _typingOn = null;
                          _wayFor = null;
                        }),
                        child: Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: open ? hue : SoftErpTheme.accentSurface,
                            border: Border.all(color: hue, width: 1.5),
                          ),
                          child: Icon(
                            open ? Icons.close_rounded : Icons.add_rounded,
                            size: 15,
                            color: open ? Colors.white : hue,
                          ),
                        ),
                      ),
                    ),
                    _line(height: 5),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Text(
                _between(line),
                style: TextStyle(fontSize: 13, color: SoftErpTheme.textMuted),
              ),
            ],
          ),
          if (open) _bubbles(line),
          if (typing) _typing(),
        ],
      ),
    );
  }

  /// The pictures a new step can be, then a split and an "If".
  Widget _bubbles(PipelineLine line) {
    Widget bubble(
      String key,
      String tip,
      IconData icon,
      Color hue,
      VoidCallback onTap,
    ) => Tooltip(
      message: tip,
      child: InkWell(
        key: ValueKey<String>(key),
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: hue.withValues(alpha: SoftErpTheme.isDark ? 0.22 : 0.12),
          ),
          child: Icon(icon, size: 20, color: hue),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(left: 42, top: 6, bottom: 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Container(
          key: const ValueKey<String>('steps_bubbles'),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: SoftErpTheme.cardSurface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: SoftErpTheme.border),
            boxShadow: const [
              BoxShadow(
                color: Color(0x1F141A26),
                blurRadius: 18,
                offset: Offset(0, 6),
              ),
            ],
          ),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final icon in PipelineStepIcon.values)
                bubble(
                  'steps_pick_${icon.name}',
                  icon.label,
                  pipelineStepIconData(icon),
                  pipelineStepHue(icon),
                  () => _pickIcon(line, icon),
                ),
              Container(width: 1, height: 28, color: SoftErpTheme.border),
              bubble(
                'steps_pick_if',
                'If: each piece goes one way',
                Icons.alt_route_rounded,
                SoftErpTheme.textSecondary,
                () => _putBranch(line, PipelineNodeKind.decision),
              ),
              bubble(
                'steps_pick_split',
                'Split: the pieces are divided and every way runs',
                Icons.call_split_rounded,
                SoftErpTheme.textSecondary,
                () => _putBranch(line, PipelineNodeKind.split),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The new step's name, typed where it goes.
  Widget _typing() {
    final typed = _typed.text.trim().toLowerCase();
    final offered = [
      for (final stage in widget.stages)
        if (stage.active &&
            typed.isNotEmpty &&
            stage.name.toLowerCase().contains(typed) &&
            stage.name.toLowerCase() != typed)
          stage.name,
    ].take(4).toList();
    final hue = pipelineStepHue(_typingIcon);
    return Padding(
      padding: const EdgeInsets.only(left: 48, top: 6, bottom: 8),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: SoftErpTheme.cardSurface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: SoftErpTheme.accent, width: 1.5),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                _tile(pipelineStepIconData(_typingIcon), hue),
                const SizedBox(width: 14),
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('steps_type'),
                    controller: _typed,
                    autofocus: true,
                    style: const TextStyle(fontSize: 16),
                    decoration: labelledFieldDecoration(
                      hintText: 'Check material, Machine the parts…',
                    ),
                    onChanged: (_) => setState(() {}),
                    onEditingComplete: () {},
                    onSubmitted: (_) => _putStep(),
                  ),
                ),
              ],
            ),
            for (final name in offered)
              InkWell(
                key: ValueKey<String>('steps_offer_$name'),
                onTap: () => _putStep(name),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(54, 8, 10, 8),
                  child: Text(name, style: const TextStyle(fontSize: 14.5)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // -- cards ------------------------------------------------------------------

  Widget _tile(IconData icon, Color hue, {double size = 40}) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: hue.withValues(alpha: SoftErpTheme.isDark ? 0.22 : 0.12),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Icon(icon, size: size / 2, color: hue),
  );

  Widget _card({
    required PipelineGraphNode node,
    required Widget leading,
    required String title,
    String note = '',
    List<Widget> trailing = const [],
    List<Widget> below = const [],
    String? id,
    VoidCallback? onTap,
  }) {
    final selected = id == null && widget.selected == node.key;
    final problems = _g.problemsOf(node.key);
    final edge = problems.isNotEmpty
        ? SoftErpTheme.dangerText
        : selected
        ? SoftErpTheme.accent
        : SoftErpTheme.border;
    final card = Material(
      color: SoftErpTheme.cardSurface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        key: ValueKey<String>('steps_card_${id ?? node.key}'),
        borderRadius: BorderRadius.circular(14),
        onTap: onTap ?? () => widget.onSelect(selected ? null : node.key),
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: edge,
              width: selected || problems.isNotEmpty ? 1.5 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  leading,
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: SoftErpTheme.textPrimary,
                          ),
                        ),
                        if (note.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            note,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              color: SoftErpTheme.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  ...trailing,
                ],
              ),
              ...below,
            ],
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: problems.isEmpty
          ? card
          : Tooltip(
              message: problems.map((one) => one.message).join('\n'),
              child: card,
            ),
    );
  }

  /// What happens when an order comes in: the Start.
  Widget _trigger(PipelineGraphNode node) {
    final hue = SoftErpTheme.accent;
    return _railed(
      key: const ValueKey<String>('steps_row_start'),
      depth: 0,
      first: true,
      marker: _marker(
        fill: hue,
        child: const Icon(Icons.bolt_rounded, size: 16, color: Colors.white),
      ),
      top: 10,
      child: _card(
        node: node,
        leading: _tile(Icons.bolt_rounded, hue),
        title: node.name.isEmpty || node.name == 'Start'
            ? 'When an order is taken'
            : node.name,
        note: node.note,
      ),
    );
  }

  /// The End: the pieces are done.
  Widget _done(PipelineGraphNode node) {
    final green = SoftErpTheme.successText;
    final name = node.shown;
    return Padding(
      key: const ValueKey<String>('steps_row_end'),
      padding: const EdgeInsets.only(top: 2),
      child: InkWell(
        key: ValueKey<String>('steps_card_${node.key}'),
        borderRadius: BorderRadius.circular(10),
        onTap: () =>
            widget.onSelect(widget.selected == node.key ? null : node.key),
        child: Row(
          children: [
            _marker(
              fill: green,
              child: const Icon(
                Icons.check_rounded,
                size: 16,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 20),
            Flexible(
              child: Text(
                name == 'End product' ? 'Done' : 'Done — $name',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: widget.selected == node.key
                      ? SoftErpTheme.accentInk
                      : SoftErpTheme.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// A stage, numbered; [rules] is the decision made on the floor right
  /// after it, whose ways are its "If" rows.
  Widget _step(
    PipelineGraphNode node,
    String number,
    int depth, {
    required bool first,
    PipelineGraphNode? rules,
    int pass = 0,
  }) {
    final icon = node.icon ?? guessStepIcon(node.name);
    final hue = pipelineStepHue(icon);
    final id = _placeId(node.key, pass);
    final lots = widget.lots;
    final pressed = widget.floorAt == (key: node.key, pass: pass);
    return _railed(
      key: ValueKey<String>('steps_row_$id'),
      depth: depth,
      first: first,
      marker: _numberMarker(number),
      child: _card(
        node: node,
        id: _job ? id : null,
        onTap: lots == null
            ? null
            : () => widget.onFloor?.call((key: node.key, pass: pass)),
        leading: _iconPicker(node, icon, hue),
        title: node.shown,
        note: node.note,
        trailing: [
          if (lots == null)
            ..._numbersOf(node)
          else
            ..._piecesOf(node.key, pass),
          _notify(node),
          if (widget.editable) _menu(node),
        ],
        below: [
          if (pressed) ?widget.floorStrip?.call(node.key, pass),
          if (rules != null) ..._rules(rules, pass: pass),
          if (_sure == node.key) _sureRow(node),
        ],
      ),
    );
  }

  /// A node on a pass, as a key says it: "k3" the first go, "k3@1" after.
  static String _placeId(String key, int pass) =>
      pass == 0 ? key : '$key@$pass';

  /// Where an order's pieces are at [key] on [pass]: waiting, done, scrapped.
  List<Widget> _piecesOf(String key, int pass) {
    final lots = widget.lots!;
    final here = lots.piecesAt(key, pass);
    final visit = lots.visitAt(key, pass);
    final id = _placeId(key, pass);
    Widget chip(String what, String text, Color fill, Color ink) => Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Container(
        key: ValueKey<String>('steps_${what}_$id'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: ink,
          ),
        ),
      ),
    );
    return [
      if (here > 0)
        chip(
          'here',
          '${formatIndianNumber(here)} here',
          SoftErpTheme.infoBg,
          SoftErpTheme.infoText,
        )
      else if ((visit?.done ?? 0) > 0)
        chip(
          'done',
          '${formatIndianNumber(visit!.done)} done',
          SoftErpTheme.successBg,
          SoftErpTheme.successText,
        ),
      if ((visit?.scrapped ?? 0) > 0)
        chip(
          'scrapped',
          '${formatIndianNumber(visit!.scrapped)} scrapped',
          SoftErpTheme.dangerBg,
          SoftErpTheme.dangerText,
        ),
    ];
  }

  /// A split, or a decision that is not right after a stage.
  Widget _branch(PipelineGraphNode node, int depth, {required bool first}) {
    final split = node.kind == PipelineNodeKind.split;
    final icon = split ? Icons.call_split_rounded : Icons.alt_route_rounded;
    final hue = SoftErpTheme.textSecondary;
    return _railed(
      key: ValueKey<String>('steps_row_${node.key}'),
      depth: depth,
      first: first,
      marker: _marker(
        fill: SoftErpTheme.cardSurface,
        border: SoftErpTheme.borderStrong,
        child: Icon(icon, size: 15, color: hue),
      ),
      child: _card(
        node: node,
        leading: _tile(icon, hue),
        title: node.name.isNotEmpty
            ? node.name
            : split
            ? 'Split'
            : 'If',
        note: node.note,
        trailing: [
          if (widget.lots == null) ..._numbersOf(node),
          if (node.holdsPieces) _notify(node),
          if (widget.editable) _menu(node),
        ],
        below: [..._rules(node), if (_sure == node.key) _sureRow(node)],
      ),
    );
  }

  /// The ways out of [branch], each a row of the card it is under; on an
  /// order's run, the pieces waiting there to be divided on [pass].
  List<Widget> _rules(PipelineGraphNode branch, {int pass = 0}) {
    final merge = _g.mergeOf(branch.key);
    final rows = <Widget>[
      for (final way in _g.allOut(branch.key))
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: _rule(branch, way, merge),
        ),
    ];
    final waiting = widget.lots?.piecesAt(branch.key, pass) ?? 0;
    if (waiting > 0) {
      final id = _placeId(branch.key, pass);
      rows.add(
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: ValueKey<String>('steps_divide_$id'),
              onPressed: () =>
                  widget.onFloor?.call((key: branch.key, pass: pass)),
              icon: const Icon(Icons.alt_route_rounded, size: 17),
              label: Text(
                '${formatIndianNumber(waiting)} waiting to be divided',
                style: const TextStyle(fontSize: 14),
              ),
            ),
          ),
        ),
      );
      if (widget.floorAt == (key: branch.key, pass: pass)) {
        final strip = widget.floorStrip?.call(branch.key, pass);
        if (strip != null) rows.add(strip);
      }
    }
    if (widget.editable) {
      rows.add(
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: _wayFor == branch.key
              ? _wayForm(branch)
              : Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: ValueKey<String>('steps_add_way_${branch.key}'),
                    onPressed: () => setState(() {
                      _wayFor = branch.key;
                      _wayBack = null;
                      _wayTimes = 2;
                      _adding = null;
                      _typingOn = null;
                      _wayLabel.clear();
                      _wayStep.clear();
                    }),
                    icon: const Icon(Icons.add_rounded, size: 17),
                    label: Text(
                      branch.kind == PipelineNodeKind.split
                          ? 'Add a Way'
                          : 'Add an If',
                      style: const TextStyle(fontSize: 14),
                    ),
                  ),
                ),
        ),
      );
    }
    return rows;
  }

  Widget _rule(PipelineGraphNode branch, PipelineLine way, String? merge) {
    final on = _g.wayNodes(way);
    final names = [
      for (final key in on)
        if (_g.node(key) case final node?)
          if (node.kind != PipelineNodeKind.merge) node.shown,
    ];
    final back = way.back ? way : _g.backFrom(on.lastOrNull ?? '');
    final then = <String>[
      if (way.back)
        _backWord(way)
      else if (way.to == merge || names.isEmpty)
        'carry on'
      else ...[
        ...(names.length <= 3 ? names : [...names.take(2), '… ${names.last}']),
        if (back != null) _backWord(back),
      ],
    ];
    final said = way.label.isEmpty ? 'Way' : way.label;
    final numbers = widget.numbers;
    String? share;
    if (numbers != null) {
      final all = numbers.outOf(branch.key);
      final went = numbers.way(way.from, way.to);
      if (all.pieces > 0 && went != null) {
        share = '${(100 * went.pieces / all.pieces).round()}%';
      }
    }
    return Material(
      color: SoftErpTheme.sectionSurface,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        key: ValueKey<String>('steps_rule_${way.from}_${way.to}'),
        borderRadius: BorderRadius.circular(8),
        onTap: () => widget.onSelect(branch.key),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 12, 8),
          child: Row(
            children: [
              Icon(
                branch.kind == PipelineNodeKind.split
                    ? Icons.call_split_rounded
                    : Icons.alt_route_rounded,
                size: 16,
                color: SoftErpTheme.textSecondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _arrowed(
                  [_wayWord(branch, said), ...then],
                  TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              ),
              if (share != null)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(
                    share,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: SoftErpTheme.accentInk,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// [parts] one after another, an arrow drawn between each two.
  Widget _arrowed(List<String> parts, TextStyle style) => Text.rich(
    key: ValueKey<String>('steps_said_${parts.join(' > ')}'),
    TextSpan(
      style: style,
      children: [
        for (var i = 0; i < parts.length; i += 1) ...[
          TextSpan(text: parts[i]),
          if (i < parts.length - 1)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 5),
                child: Icon(
                  Icons.arrow_forward_rounded,
                  size: 15,
                  color: style.color,
                ),
              ),
            ),
        ],
      ],
    ),
  );

  /// A new way out of [branch]: what it says, the step it starts with, and
  /// after a decision made on the floor, whether it then goes back.
  Widget _wayForm(PipelineGraphNode branch) {
    final split = branch.kind == PipelineNodeKind.split;
    final floor =
        branch.kind == PipelineNodeKind.decision &&
        branch.decided != PipelineDecided.order;
    final targets = floor
        ? _g.backTargets(branch.key)
        : const <PipelineGraphNode>[];
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): _close,
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _wayFields(branch, split),
          if (targets.isNotEmpty) ...[
            const SizedBox(height: 8),
            _wayThen(targets),
          ],
        ],
      ),
    );
  }

  /// After the way's step: carry on, or back to an earlier step, how often.
  Widget _wayThen(List<PipelineGraphNode> targets) {
    final back = _wayBack == null ? null : _g.node(_wayBack!);
    String said(PipelineGraphNode? to) {
      if (to == null) return 'Then carry on';
      final number = _numberOf[to.key];
      return number == null
          ? 'Then back to ${to.shown}'
          : 'Then back to step $number · ${to.shown}';
    }

    Widget pill(String text, {required bool on}) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: on ? SoftErpTheme.accentSurface : SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: on ? SoftErpTheme.accent : SoftErpTheme.border,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              text,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: on ? SoftErpTheme.accentInk : SoftErpTheme.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: 4),
          Icon(
            Icons.expand_more_rounded,
            size: 18,
            color: on ? SoftErpTheme.accentInk : SoftErpTheme.textSecondary,
          ),
        ],
      ),
    );
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        PopupMenuButton<String>(
          key: const ValueKey<String>('steps_way_then'),
          tooltip: 'Where the pieces go after this way',
          onSelected: (key) =>
              setState(() => _wayBack = key.isEmpty ? null : key),
          itemBuilder: (_) => [
            CheckedPopupMenuItem<String>(
              key: const ValueKey<String>('steps_way_then_'),
              value: '',
              checked: back == null,
              child: const Text('Carry on', style: TextStyle(fontSize: 14)),
            ),
            for (final to in targets)
              CheckedPopupMenuItem<String>(
                key: ValueKey<String>('steps_way_then_${to.key}'),
                value: to.key,
                checked: back?.key == to.key,
                child: Text(
                  said(to).replaceFirst('Then b', 'B'),
                  style: const TextStyle(fontSize: 14),
                ),
              ),
          ],
          child: pill(said(back), on: back != null),
        ),
        if (back != null)
          PopupMenuButton<int>(
            key: const ValueKey<String>('steps_way_times'),
            tooltip: 'At most how many times the same pieces go back',
            onSelected: (n) => setState(() => _wayTimes = n),
            itemBuilder: (_) => [
              for (var n = 1; n <= kMostPipelineTimes; n += 1)
                CheckedPopupMenuItem<int>(
                  key: ValueKey<String>('steps_way_times_$n'),
                  value: n,
                  checked: n == _wayTimes,
                  child: Text(_times(n), style: const TextStyle(fontSize: 14)),
                ),
            ],
            child: pill('Up to ${_times(_wayTimes)}', on: true),
          ),
      ],
    );
  }

  Widget _wayFields(PipelineGraphNode branch, bool split) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            key: const ValueKey<String>('steps_way_label'),
            controller: _wayLabel,
            autofocus: true,
            style: const TextStyle(fontSize: 15),
            decoration: labelledFieldDecoration(
              hintText: split ? 'Way' : 'If… (it fails)',
            ),
            onSubmitted: (_) => _putWay(branch),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Icon(
            Icons.arrow_forward_rounded,
            size: 18,
            color: SoftErpTheme.textSecondary,
          ),
        ),
        Expanded(
          child: TextField(
            key: const ValueKey<String>('steps_way_step'),
            controller: _wayStep,
            style: const TextStyle(fontSize: 15),
            decoration: labelledFieldDecoration(
              hintText: _wayBack == null
                  ? 'Then (Rework)'
                  : 'Then (Rework), or none',
            ),
            onSubmitted: (_) => _putWay(branch),
          ),
        ),
        IconButton(
          key: ValueKey<String>('steps_way_keep_${branch.key}'),
          tooltip: 'Add it',
          onPressed: () => _putWay(branch),
          icon: Icon(
            Icons.check_rounded,
            size: 20,
            color: SoftErpTheme.accentInk,
          ),
        ),
      ],
    );
  }

  /// The picture of [node]: pressed in a draft, the others to choose from.
  Widget _iconPicker(PipelineGraphNode node, PipelineStepIcon icon, Color hue) {
    final tile = _tile(pipelineStepIconData(icon), hue);
    if (!widget.editable) return tile;
    return PopupMenuButton<PipelineStepIcon>(
      key: ValueKey<String>('steps_icon_${node.key}'),
      tooltip: 'Picture',
      onSelected: (chosen) =>
          _changeNode(node.key, (one) => one.copyWith(icon: chosen)),
      itemBuilder: (_) => [
        for (final one in PipelineStepIcon.values)
          PopupMenuItem<PipelineStepIcon>(
            key: ValueKey<String>('steps_icon_${node.key}_${one.name}'),
            value: one,
            child: Row(
              children: [
                Icon(
                  pipelineStepIconData(one),
                  size: 20,
                  color: pipelineStepHue(one),
                ),
                const SizedBox(width: 10),
                Text(one.label, style: const TextStyle(fontSize: 14)),
              ],
            ),
          ),
      ],
      child: tile,
    );
  }

  /// How long pieces may wait at [node] before the owner is told.
  Widget _notify(PipelineGraphNode node) {
    final after = node.notifyAfterS;
    if (!node.holdsPieces || (after == null && !widget.editable)) {
      return const SizedBox.shrink();
    }
    final set = after != null;
    final pill = Container(
      padding: const EdgeInsets.fromLTRB(8, 5, 10, 5),
      decoration: BoxDecoration(
        color: set ? SoftErpTheme.sectionSurface : Colors.transparent,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            set ? Icons.schedule_rounded : Icons.notifications_none_rounded,
            size: 15,
            color: set ? SoftErpTheme.textSecondary : SoftErpTheme.textMuted,
          ),
          const SizedBox(width: 5),
          Text(
            set ? 'Notify in ${notifySpan(after)}' : 'Notify',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: set ? SoftErpTheme.textSecondary : SoftErpTheme.textMuted,
            ),
          ),
        ],
      ),
    );
    final key = ValueKey<String>('steps_notify_${node.key}');
    if (!widget.editable) {
      return Padding(
        padding: const EdgeInsets.only(left: 8),
        child: Tooltip(
          key: key,
          message:
              'The owner is told when pieces have waited here '
              '${notifySpan(after!)}',
          child: pill,
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: PopupMenuButton<int>(
        key: key,
        tooltip: 'Tell the owner when pieces wait here this long',
        onSelected: (seconds) => _changeNode(
          node.key,
          (one) => seconds == 0
              ? one.copyWith(forgetNotify: true)
              : one.copyWith(notifyAfterS: seconds),
        ),
        itemBuilder: (_) => [
          PopupMenuItem<int>(
            key: ValueKey<String>('steps_notify_${node.key}_0'),
            value: 0,
            child: const Text('Don’t notify', style: TextStyle(fontSize: 14)),
          ),
          for (final seconds in kPipelineNotifyChoices)
            CheckedPopupMenuItem<int>(
              key: ValueKey<String>('steps_notify_${node.key}_$seconds'),
              value: seconds,
              checked: seconds == after,
              child: Text(
                notifySpan(seconds),
                style: const TextStyle(fontSize: 14),
              ),
            ),
        ],
        child: pill,
      ),
    );
  }

  /// What the floor's numbers say of [node] (doc 21 P5): how many pieces
  /// wait there now, how long a piece spends there, how much is scrapped
  /// there; the same the drawing said over it before the list was the only
  /// view (owner, 2026-12-22: "remove drawing tab").
  List<Widget> _numbersOf(PipelineGraphNode node) {
    final here = widget.numbers?.at(node.key);
    if (here == null) return const [];
    final scrap = here.scrapShare;
    final word = [
      if (here.waiting > 0) '${formatIndianNumber(here.waiting)} waiting',
      if (here.timedPieces > 0) '~${spanText(here.averageS)}',
      if (scrap != null && scrap > 0) '${shareText(scrap)} scrap',
    ].join(' · ');
    if (word.isEmpty) return const [];
    final tip = [
      if (here.waiting > 0)
        '${formatIndianNumber(here.waiting)} pieces of ${here.orders} '
            '${here.orders == 1 ? 'order' : 'orders'} wait here, the longest '
            'for ${spanText(here.oldestS)}',
      if (here.timedPieces > 0)
        'A piece spends ${spanText(here.averageS)} here on average '
            '(${formatIndianNumber(here.timedPieces)} pieces that left)',
      if (here.scrapped > 0)
        '${formatIndianNumber(here.scrapped)} scrapped here: '
            '${shareText(scrap!)} of the pieces done with here',
    ];
    final waits = here.waiting > 0;
    return [
      Padding(
        padding: const EdgeInsets.only(left: 8),
        child: Tooltip(
          message: tip.join('\n'),
          child: Container(
            key: ValueKey<String>('steps_numbers_${node.key}'),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: waits ? SoftErpTheme.infoBg : SoftErpTheme.canvas,
              borderRadius: BorderRadius.circular(999),
              border: waits ? null : Border.all(color: SoftErpTheme.border),
            ),
            child: Text(
              word,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: waits
                    ? SoftErpTheme.infoText
                    : SoftErpTheme.textSecondary,
              ),
            ),
          ),
        ),
      ),
    ];
  }

  Widget _menu(PipelineGraphNode node) {
    final up = _g.moveStep(node.key, -1);
    final down = _g.moveStep(node.key, 1);
    final canUp = !identical(up, _g);
    final canDown = !identical(down, _g);
    return PopupMenuButton<String>(
      key: ValueKey<String>('steps_menu_${node.key}'),
      tooltip: 'More',
      icon: Icon(
        Icons.more_vert_rounded,
        size: 20,
        color: SoftErpTheme.textSecondary,
      ),
      onSelected: (chosen) {
        switch (chosen) {
          case 'up':
            widget.onChange(up);
          case 'down':
            widget.onChange(down);
          case 'delete':
            setState(() => _sure = node.key);
        }
      },
      itemBuilder: (_) => [
        if (node.kind == PipelineNodeKind.operation) ...[
          PopupMenuItem<String>(
            key: ValueKey<String>('steps_up_${node.key}'),
            value: 'up',
            enabled: canUp,
            child: const Text('Move Up', style: TextStyle(fontSize: 14)),
          ),
          PopupMenuItem<String>(
            key: ValueKey<String>('steps_down_${node.key}'),
            value: 'down',
            enabled: canDown,
            child: const Text('Move Down', style: TextStyle(fontSize: 14)),
          ),
        ],
        PopupMenuItem<String>(
          key: ValueKey<String>('steps_delete_${node.key}'),
          value: 'delete',
          child: Text(
            node.kind.branches ? 'Delete With Its Ways' : 'Delete',
            style: TextStyle(fontSize: 14, color: SoftErpTheme.dangerText),
          ),
        ),
      ],
    );
  }

  Widget _sureRow(PipelineGraphNode node) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Row(
      children: [
        Expanded(
          child: Text(
            node.kind.branches
                ? 'Delete it with every step on its ways?'
                : 'Delete this step?',
            style: TextStyle(fontSize: 14, color: SoftErpTheme.dangerText),
          ),
        ),
        TextButton(
          key: ValueKey<String>('steps_keep_${node.key}'),
          onPressed: () => setState(() => _sure = null),
          child: const Text('Keep', style: TextStyle(fontSize: 14)),
        ),
        TextButton(
          key: ValueKey<String>('steps_sure_${node.key}'),
          onPressed: () {
            setState(() => _sure = null);
            if (widget.selected == node.key) widget.onSelect(null);
            widget.onChange(_g.remove(node.key));
          },
          child: Text(
            'Delete',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: SoftErpTheme.dangerText,
            ),
          ),
        ),
      ],
    ),
  );
}

/// [child] under a way [depth] ways in: the rail of each way it is in runs
/// on at its left.
class _Nest extends StatelessWidget {
  const _Nest({super.key, required this.depth, required this.child});

  final int depth;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (depth == 0) return child;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var d = 0; d < depth; d += 1) ...[
            const SizedBox(width: 13),
            Container(width: 2, color: SoftErpTheme.borderStrong),
            const SizedBox(width: 33),
          ],
          Expanded(child: child),
        ],
      ),
    );
  }
}
