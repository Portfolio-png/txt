import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/labelled_field.dart';
import '../../../../core/widgets/searchable_select.dart';
import '../../../process_routes/data/process_route_service.dart';
import '../../../process_routes/domain/stage_pipeline.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';
import 'job_pipeline.dart' show kEndProduct;
import 'pipeline_node.dart';
import 'pipeline_tree.dart' show OnPipelineLine, PipelineScroll;

/// A kept pipeline drawn as a flowchart (owner, 2026-12-17: "this can be a
/// flowchart"), kept minimal as the owner drew it (2026-12-18): each stage a
/// box with its machine in the corner ("M" until it has one), a ⊕ hanging
/// under it, and the nodes under a main node as small circles on curved lines
/// below it, an order going through one of them. Every change is kept at once,
/// node by node: there is no form for the whole pipeline.
class PipelineFlowchart extends StatefulWidget {
  const PipelineFlowchart({
    super.key,
    required this.pipeline,
    required this.onSaved,
    this.machines = _none,
    this.keep,
  });

  final StagePipeline pipeline;

  /// How a change is kept: on the server, unless given (a new pipeline is
  /// kept on the screen until its Save).
  final Future<StagePipeline> Function(List<PipelineNode> nodes)? keep;

  /// The pipeline as the server kept it after a change.
  final ValueChanged<StagePipeline> onSaved;

  /// The machines a stage can be done with, as they are when it is asked.
  final List<OrderMachine> Function() machines;

  static List<OrderMachine> _none() => const <OrderMachine>[];

  static const double boxWidth = 420;
  static const double boxHeight = 44;

  @override
  State<PipelineFlowchart> createState() => _PipelineFlowchartState();
}

class _PipelineFlowchartState extends State<PipelineFlowchart> {
  /// Under the box: space for the dotted spine + subtle option link between stages.
  static const double _hang = 32;
  static const double _circle = 15;
  static const double _spineX = 18;
  static const double _spineInset = 44;

  /// Under a stage or option: height of each attached machine/bench row.
  static const double _blockHeight = 34;
  static const double _smallBlockHeight = 32;

  /// How far in from the box's left its blocks hang.
  static const double _blockInset = 16;

  final ScrollController _scroll = ScrollController();
  final TextEditingController _newStage = TextEditingController();
  final FocusNode _newStageFocus = FocusNode(debugLabel: 'pipeline_new_stage');
  final TextEditingController _typed = TextEditingController();

  /// A change is being kept.
  bool _busy = false;

  /// The node whose name is being typed over.
  PipelineNodeAt? _renaming;

  /// The stage whose ⊕ was pressed: a node under it is being named.
  int? _addingUnder;

  /// The × was pressed once on this node; the next press deletes it.
  PipelineNodeAt? _sure;

  ProcessRouteService get _service => context.read<ProcessRouteService>();
  List<PipelineStage> get _stages => widget.pipeline.stages;

  @override
  void didUpdateWidget(PipelineFlowchart old) {
    super.didUpdateWidget(old);
    if (!identical(old.pipeline, widget.pipeline)) {
      _renaming = null;
      _addingUnder = null;
      _sure = null;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _newStage.dispose();
    _newStageFocus.dispose();
    _typed.dispose();
    super.dispose();
  }

  void _say(String error) {
    if (mounted) showAppToast(context, error, kind: AppToastKind.error);
  }

  /// Changes the pipeline's nodes with [edit] and keeps it. False when it
  /// was refused: the reason is said.
  Future<bool> _change(void Function(List<PipelineNode> nodes) edit) async {
    if (_busy) return false;
    final nodes = pipelineNodesOf(widget.pipeline);
    edit(nodes);
    setState(() => _busy = true);
    try {
      final keep = widget.keep;
      final saved = keep != null
          ? await keep(nodes)
          : await savePipelineNodes(_service, widget.pipeline, nodes);
      if (!mounted) return true;
      widget.onSaved(saved);
      return true;
    } catch (error) {
      _say(pipelineRefusal(error));
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  PipelineNode _at(List<PipelineNode> nodes, PipelineNodeAt at) {
    final option = at.option;
    return option == null ? nodes[at.stage] : nodes[at.stage].options[option];
  }

  PipelineStage _stageAt(PipelineNodeAt at) {
    final option = at.option;
    return option == null
        ? _stages[at.stage]
        : _stages[at.stage].options[option];
  }

  bool _same(PipelineNodeAt? a, PipelineNodeAt b) =>
      a?.stage == b.stage && a?.option == b.option;

  // -- what is done to a node ------------------------------------------------

  void _startRename(PipelineNodeAt at) => setState(() {
    _renaming = at;
    _addingUnder = null;
    _sure = null;
    _typed.text = _stageAt(at).name;
    _typed.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _typed.text.length,
    );
  });

  void _stopTyping() => setState(() {
    _renaming = null;
    _addingUnder = null;
    _typed.clear();
  });

  Future<void> _rename(PipelineNodeAt at) async {
    final name = tidyPipelineName(_typed.text);
    final before = _stageAt(at).name;
    if (name.isEmpty || name == before) return _stopTyping();
    final taken = pipelineNameTaken(widget.pipeline, name);
    if (taken != null && taken.toLowerCase() != before.toLowerCase()) {
      return _say('$taken is already in this pipeline');
    }
    if (await _change((nodes) => _at(nodes, at).name = name)) _stopTyping();
  }

  void _startAddingUnder(int stage) => setState(() {
    _addingUnder = stage;
    _renaming = null;
    _sure = null;
    _typed.clear();
  });

  Future<void> _addUnder(int stage) async {
    final name = tidyPipelineName(_typed.text);
    if (name.isEmpty) return _stopTyping();
    if (pipelineNameTaken(widget.pipeline, name) case final taken?) {
      return _say('$taken is already in this pipeline');
    }
    if (await _change(
      (nodes) => nodes[stage].options.add(PipelineNode(name)),
    )) {
      _stopTyping();
    }
  }

  Future<void> _remove(PipelineNodeAt at) async {
    if (!_same(_sure, at)) return setState(() => _sure = at);
    final option = at.option;
    await _change((nodes) {
      option == null
          ? nodes.removeAt(at.stage)
          : nodes[at.stage].options.removeAt(option);
    });
  }

  Future<void> _moveOption(PipelineNodeAt at, int by) => _change((nodes) {
    final list = nodes[at.stage].options;
    final from = at.option!;
    list.insert(from + by, list.removeAt(from));
  });

  Future<void> _addStage() async {
    final name = tidyPipelineName(_newStage.text);
    if (name.isEmpty) return;
    if (pipelineNameTaken(widget.pipeline, name) case final taken?) {
      return _say('$taken is already in this pipeline');
    }
    if (!await _change((nodes) => nodes.add(PipelineNode(name)))) return;
    _newStage.clear();
    _newStageFocus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  /// The "M": one list of the machines, the benches and what else this node
  /// is done with. A row on it already takes it off; typing makes a bench
  /// or anything else.
  Future<void> _pickUses(BuildContext at, PipelineNodeAt where) async {
    final jobs = context.read<WorkOrdersProvider>();
    List<OrderBench> benches;
    try {
      benches = await jobs.benches();
    } catch (_) {
      benches = const <OrderBench>[];
    }
    if (!at.mounted) return;
    final node = _stageAt(where);
    String keyOf(StageUse use) => use.kind == StageUseKind.other
        ? 'other:${use.name.toLowerCase()}'
        : '${use.kind.name}:${use.id}';
    final on = {for (final use in node.uses) keyOf(use): use};
    String? said(String what, String key) =>
        on.containsKey(key) ? '$what · on it' : what;
    final picked = await showSearchableSelectDialog<String>(
      context: at,
      title: node.name,
      searchHintText: 'Machine, bench or anything else',
      emptyText: 'Nothing yet',
      minWidth: 340,
      options: [
        for (final one in widget.machines())
          SearchableSelectOption<String>(
            value: 'machine:${one.id}',
            label: one.name,
            section: 'Machines',
            subtitle: said(
              [
                one.kind,
                if (!one.takesWork) one.statusLabel,
              ].where((part) => part.isNotEmpty).join(' · '),
              'machine:${one.id}',
            ),
            searchText: '${one.name} ${one.kind}',
          ),
        for (final one in benches)
          SearchableSelectOption<String>(
            value: 'bench:${one.id}',
            label: one.name,
            section: 'Benches',
            subtitle: said('Bench', 'bench:${one.id}'),
          ),
        for (final use in node.uses)
          if (use.kind == StageUseKind.other || use.gone)
            SearchableSelectOption<String>(
              value: keyOf(use),
              label: use.name,
              section: 'Other',
              subtitle: said('', keyOf(use)),
            ),
      ],
      createOptionLabelBuilder: (name) => 'New bench "$name"',
      onCreateOption: (name) async {
        try {
          final made = await jobs.createBench(name);
          return SearchableSelectOption<String>(
            value: 'bench:${made.id}',
            label: made.name,
          );
        } catch (error) {
          _say(error is StateError ? error.message : '$error');
          return null;
        }
      },
      secondaryCreateOptionLabelBuilder: (name) => 'Other "$name"',
      onSecondaryCreateOption: (name) async => SearchableSelectOption<String>(
        value: 'other:${tidyPipelineName(name).toLowerCase()}',
        label: tidyPipelineName(name),
      ),
    );
    if (picked == null || !mounted) return;
    final key = picked.value;
    final kind = key.substring(0, key.indexOf(':'));
    final use = switch (kind) {
      'machine' => StageUse.machine(int.parse(key.substring(8)), picked.label),
      'bench' => StageUse.bench(int.parse(key.substring(6)), picked.label),
      _ => StageUse.other(picked.label),
    };
    await _change((nodes) {
      final uses = _at(nodes, where).uses;
      final there = uses.indexWhere((one) => one.sameAs(use));
      there >= 0 ? uses.removeAt(there) : uses.add(use);
    });
  }

  // -- drawing ---------------------------------------------------------------

  /// Each stage has its colour, and so do its lines, its ⊕ and the nodes
  /// under it (owner, 2026-12-19: "add some color").
  static const List<Color> _hues = <Color>[
    Color(0xFF6366F1),
    Color(0xFF0EA5E9),
    Color(0xFF14B8A6),
    Color(0xFFF43F5E),
    Color(0xFF8B5CF6),
    Color(0xFF10B981),
  ];

  static Color _hue(int i) => _hues[i % _hues.length];

  @override
  Widget build(BuildContext context) => PipelineScroll(
    controller: _scroll,
    fits: true,
    slivers: [
      SliverReorderableList(
        key: const ValueKey<String>('pipeline_stages'),
        itemCount: _stages.length,
        onReorder: (from, to) => _change((nodes) {
          nodes.insert(to > from ? to - 1 : to, nodes.removeAt(from));
        }),
        proxyDecorator: (child, _, _) => Material(
          color: Colors.transparent,
          elevation: 6,
          borderRadius: BorderRadius.circular(18),
          child: child,
        ),
        itemBuilder: (context, i) => _stage(i, _stages[i]),
      ),
      SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            OnPipelineLine(
              child: Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 8),
                child: _nextStage(),
              ),
            ),
            OnPipelineLine(ends: true, child: _end()),
            const SizedBox(height: 12),
          ],
        ),
      ),
    ],
  );

  /// A stage on the vertical dotted spine: its card, snapped machine blocks,
  /// inline radio options (when split), and the ⊕ add-option trigger below.
  Widget _stage(int i, PipelineStage stage) {
    final adding = _addingUnder == i;
    final hue = _hue(i);
    return CustomPaint(
      key: ValueKey<String>('pipeline_stage_${stage.name}'),
      painter: _SpineRowPainter(
        color: SoftErpTheme.textSecondary,
        dotColor: hue,
        trunkX: _spineX,
        inset: _spineInset,
        joinY: PipelineFlowchart.boxHeight / 2,
      ),
      child: Padding(
        padding: const EdgeInsets.only(left: _spineInset),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ReorderableDelayedDragStartListener(
              index: i,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _box(i, stage),
                  if (stage.uses.isNotEmpty)
                    _snapped((stage: i, option: null), stage),
                ],
              ),
            ),
            if (stage.isMain || adding) _options(i, stage, adding: adding),
            _underBox(i, stage),
          ],
        ),
      ),
    );
  }

  Widget _box(int i, PipelineStage stage) {
    final at = (stage: i, option: null);
    final hue = _hue(i);
    return SizedBox(
      key: ValueKey<String>('pipeline_box_${stage.name}'),
      width: PipelineFlowchart.boxWidth,
      height: PipelineFlowchart.boxHeight,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 24,
            height: 24,
            margin: const EdgeInsets.only(right: 10),
            alignment: Alignment.center,
            decoration: BoxDecoration(color: hue, shape: BoxShape.circle),
            child: Text(
              '${i + 1}',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
          Expanded(
            child: Row(
              children: [
                Flexible(child: _name(at, stage, size: 16.5)),
                if (stage.isMain && stage.options.isNotEmpty)
                  Flexible(
                    child: Text(
                      ' · ${stage.options.first.name}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                        color: SoftErpTheme.textSecondary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (stage.uses.isEmpty) ...[
            const SizedBox(width: 6),
            _uses(at, stage, hue),
          ],
          _remover(at, stage.name),
        ],
      ),
    );
  }

  /// A node's name; pressed, it is typed over in place.
  Widget _name(PipelineNodeAt at, PipelineStage stage, {required double size}) {
    if (_same(_renaming, at)) {
      return SizedBox(
        height: 30,
        child: CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.escape): _stopTyping,
          },
          child: TextField(
            key: const ValueKey<String>('pipeline_rename_field'),
            controller: _typed,
            autofocus: true,
            enabled: !_busy,
            style: TextStyle(fontSize: size, fontWeight: FontWeight.w600),
            decoration: const InputDecoration(
              isDense: true,
              border: InputBorder.none,
              contentPadding: EdgeInsets.zero,
            ),
            onSubmitted: (_) => _rename(at),
            onTapOutside: (_) => _stopTyping(),
          ),
        ),
      );
    }
    return MouseRegion(
      cursor: SystemMouseCursors.text,
      child: GestureDetector(
        key: ValueKey<String>('pipeline_name_${stage.name}'),
        onTap: _busy ? null : () => _startRename(at),
        child: Text(
          stage.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: size,
            fontWeight: FontWeight.w600,
            color: SoftErpTheme.textPrimary,
          ),
        ),
      ),
    );
  }

  /// Minimal clean machine/bench trigger ("M" link, no noisy boxes).
  Widget _uses(
    PipelineNodeAt at,
    PipelineStage stage,
    Color hue, {
    bool compact = false,
  }) {
    final held = stage.isMain;
    final tint = held
        ? SoftErpTheme.textSecondary.withValues(alpha: 0.35)
        : hue;
    return Tooltip(
      message: held
          ? 'Each option below has its own machine'
          : 'Assign machine, bench, or tool',
      child: Builder(
        builder: (at2) => InkWell(
          key: ValueKey<String>('pipeline_uses_${stage.name}'),
          borderRadius: BorderRadius.circular(6),
          onTap: _busy || held ? null : () => _pickUses(at2, at),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!held) ...[
                  Icon(
                    Icons.precision_manufacturing_outlined,
                    size: compact ? 15 : 16,
                    color: tint,
                  ),
                  const SizedBox(width: 3),
                ],
                Text(
                  'M',
                  style: TextStyle(
                    fontSize: compact ? 13 : 13.5,
                    fontWeight: FontWeight.w700,
                    color: tint,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// What a node is done with, as blocks snapped under it one below the
  /// other (owner, 2026-12-19, with a Scratch block: "when a machine is
  /// added, show that machine attached to our parent node"). Pressed, they
  /// give the same list as the "M", where a row already on it takes it off.
  Widget _snapped(
    PipelineNodeAt at,
    PipelineStage stage, {
    bool small = false,
  }) {
    final gone = [
      for (final use in stage.uses)
        if (use.gone)
          '${use.name}: no longer in '
              '${use.kind == StageUseKind.machine ? 'Machines' : 'Benches'}. '
              'It goes at the next change',
    ];
    final blocks = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [for (final use in stage.uses) _block(use, small: small)],
    );
    return Padding(
      padding: EdgeInsets.only(left: small ? 0 : _blockInset),
      child: Tooltip(
        message: [
          for (final use in stage.uses)
            if (!use.gone) use.name,
          ...gone,
        ].join('\n'),
        child: Builder(
          builder: (at2) => InkWell(
            key: ValueKey<String>('pipeline_uses_${stage.name}'),
            borderRadius: BorderRadius.circular(6),
            onTap: _busy ? null : () => _pickUses(at2, at),
            child: blocks,
          ),
        ),
      ),
    );
  }

  /// Attached machine/bench/tool rendered in the same clean tree language as
  /// `PipelineTree._Place` (icon + kind label + name, no toy puzzle blocks).
  Widget _block(StageUse use, {required bool small}) {
    final (icon, tint, word) = switch (use.kind) {
      StageUseKind.machine => (
        Icons.precision_manufacturing_outlined,
        SoftErpTheme.accentInk,
        'machine',
      ),
      StageUseKind.bench => (
        Icons.table_restaurant_outlined,
        SoftErpTheme.accentInk,
        'bench',
      ),
      _ => (Icons.build_outlined, SoftErpTheme.accentInk, 'with'),
    };
    return Opacity(
      opacity: use.gone ? 0.55 : 1,
      child: SizedBox(
        height: small ? _smallBlockHeight : _blockHeight,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: small ? 16 : 17, color: tint),
            const SizedBox(width: 6),
            Text(
              word,
              style: TextStyle(
                fontSize: small ? 13 : 13.5,
                color: SoftErpTheme.textSecondary,
              ),
            ),
            Text(
              ' · ',
              style: TextStyle(
                fontSize: small ? 13 : 13.5,
                color: SoftErpTheme.textSecondary,
              ),
            ),
            Flexible(
              child: Text(
                use.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: small ? 14 : 15,
                  fontWeight: FontWeight.w600,
                  color: SoftErpTheme.textPrimary,
                  decoration: use.gone ? TextDecoration.lineThrough : null,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The × of a node; pressed once it asks, in red.
  Widget _remover(PipelineNodeAt at, String name) {
    final sure = _same(_sure, at);
    return Align(
      alignment: Alignment.topRight,
      child: IconButton(
        key: ValueKey<String>('pipeline_remove_$name'),
        tooltip: sure
            ? 'Press again to delete'
            : at.option == null && _stages[at.stage].isMain
            ? 'Delete, with the nodes under it'
            : 'Delete',
        onPressed: _busy ? null : () => _remove(at),
        visualDensity: VisualDensity.compact,
        icon: Icon(
          sure ? Icons.delete_outline_rounded : Icons.close_rounded,
          size: 18,
          color: sure
              ? SoftErpTheme.dangerText
              : SoftErpTheme.textSecondary.withValues(alpha: 0.6),
        ),
      ),
    );
  }

  /// Under the stage/options: subtle text action to add another branch option,
  /// aligned under the stage text cleanly like the rest of the tree.
  Widget _underBox(int i, PipelineStage stage) {
    final why = stage.uses.isNotEmpty
        ? 'Take its machine off first: each option has its own'
        : stage.options.length >= kMostOptions
        ? 'It holds at most $kMostOptions options'
        : null;
    final tint = why == null
        ? SoftErpTheme.textSecondary
        : SoftErpTheme.textSecondary.withValues(alpha: 0.35);
    return SizedBox(
      height: _hang,
      child: Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: const EdgeInsets.only(left: 26),
          child: Tooltip(
            message: why ?? 'Add option',
            child: InkWell(
              key: ValueKey<String>('pipeline_add_under_${stage.name}'),
              borderRadius: BorderRadius.circular(6),
              onTap: _busy || why != null ? null : () => _startAddingUnder(i),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.add_rounded, size: 16, color: tint),
                    const SizedBox(width: 4),
                    Text(
                      'Option',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: tint,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static const double _optionWidth = 184;
  static const double _optionGap = 12;
  static const double _optionRailPad = 24;

  /// The options under a stage, drawn as uniform cards connected by an
  /// orthogonal dotted flowchart busbar from the stage badge `(i+1)` above
  /// and merging back cleanly below.
  Widget _options(int i, PipelineStage main, {required bool adding}) {
    final hue = _hue(i);
    final count = main.options.length + (adding ? 1 : 0);
    return Padding(
      key: ValueKey<String>('pipeline_options_${main.name}'),
      padding: const EdgeInsets.only(top: 2, bottom: 2),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: CustomPaint(
          painter: _OptionsFlowPainter(
            color: hue,
            count: count,
            width: _optionWidth,
            gap: _optionGap,
            pad: _optionRailPad,
            originX: 12,
            faintLast: adding,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              0,
              _optionRailPad,
              0,
              _optionRailPad,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var j = 0; j < main.options.length; j += 1) ...[
                  if (j > 0) const SizedBox(width: _optionGap),
                  _option((stage: i, option: j), main),
                ],
                if (adding) ...[
                  if (main.options.isNotEmpty) const SizedBox(width: _optionGap),
                  Container(
                    width: _optionWidth,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: SoftErpTheme.cardSurface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: hue.withValues(alpha: 0.45)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: _circle,
                          height: _circle,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: hue.withValues(alpha: 0.45),
                              width: 2,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(child: _naming(i)),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _option(PipelineNodeAt at, PipelineStage main) {
    final option = main.options[at.option!];
    final last = at.option! == main.options.length - 1;
    final hue = _hue(at.stage);
    final first = at.option == 0;
    return Container(
      width: _optionWidth,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: first
            ? Color.alphaBlend(
                hue.withValues(alpha: SoftErpTheme.isDark ? 0.12 : 0.05),
                SoftErpTheme.cardSurface,
              )
            : SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _same(_sure, at)
              ? SoftErpTheme.dangerText
              : first
              ? hue.withValues(alpha: 0.42)
              : SoftErpTheme.border,
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              PopupMenuButton<String>(
                key: ValueKey<String>('pipeline_option_${option.name}'),
                tooltip: first
                    ? '${option.name}: default option (tap to edit or reorder)'
                    : '${option.name} (tap to edit or reorder)',
                enabled: !_busy,
                padding: EdgeInsets.zero,
                onSelected: (what) => switch (what) {
                  'rename' => _startRename(at),
                  'left' => _moveOption(at, -1),
                  'right' => _moveOption(at, 1),
                  _ => _change(
                    (nodes) => nodes[at.stage].options.removeAt(at.option!),
                  ),
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    key: ValueKey<String>('pipeline_option_rename'),
                    value: 'rename',
                    child: Text('Rename', style: TextStyle(fontSize: 15)),
                  ),
                  if (at.option! > 0)
                    const PopupMenuItem(
                      key: ValueKey<String>('pipeline_option_left'),
                      value: 'left',
                      child: Text('Move left', style: TextStyle(fontSize: 15)),
                    ),
                  if (!last)
                    const PopupMenuItem(
                      key: ValueKey<String>('pipeline_option_right'),
                      value: 'right',
                      child: Text('Move right', style: TextStyle(fontSize: 15)),
                    ),
                  PopupMenuItem(
                    key: const ValueKey<String>('pipeline_option_out'),
                    value: 'out',
                    child: Text(
                      'Take out',
                      style: TextStyle(
                        fontSize: 15,
                        color: SoftErpTheme.dangerText,
                      ),
                    ),
                  ),
                ],
                child: Container(
                  width: _circle,
                  height: _circle,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: first ? hue : null,
                    border: Border.all(
                      color: _same(_sure, at) ? SoftErpTheme.dangerText : hue,
                      width: 2,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(child: _name(at, option, size: 15)),
            ],
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: option.uses.isEmpty
                ? _uses(at, option, hue, compact: true)
                : _snapped(at, option, small: true),
          ),
        ],
      ),
    );
  }

  /// The next node under a main node, being named: Enter keeps it.
  Widget _naming(int stage) => CallbackShortcuts(
    bindings: <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.escape): _stopTyping,
    },
    child: TextField(
      key: const ValueKey<String>('pipeline_new_option'),
      controller: _typed,
      autofocus: true,
      enabled: !_busy,
      style: const TextStyle(fontSize: 15),
      decoration: labelledFieldDecoration(hintText: 'Name it'),
      onEditingComplete: () {},
      onSubmitted: (_) => _addUnder(stage),
    ),
  );

  /// Where the next stage is typed: Enter keeps it at the end.
  Widget _nextStage() => SizedBox(
    width: PipelineFlowchart.boxWidth,
    child: TextField(
      key: const ValueKey<String>('pipeline_new_stage'),
      controller: _newStage,
      focusNode: _newStageFocus,
      enabled: !_busy,
      style: const TextStyle(fontSize: 16),
      decoration: labelledFieldDecoration(
        hintText: 'Add a stage',
        suffixIcon: Icons.add_rounded,
        onSuffixTap: _addStage,
      ),
      onEditingComplete: () {},
      onSubmitted: (_) => _addStage(),
    ),
  );

  /// What comes out of the last stage: matches `OnPipelineLine.end`.
  Widget _end() => SizedBox(
    key: const ValueKey<String>('pipeline_end'),
    height: OnPipelineLine.height,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(width: 8),
        Icon(Icons.circle, size: 10, color: SoftErpTheme.accentInk),
        const SizedBox(width: 8),
        Text(
          kEndProduct,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: SoftErpTheme.textPrimary,
          ),
        ),
      ],
    ),
  );
}

/// [path] drawn as round dots (owner, 2026-12-19: "make those lines
/// dotted").
void _dotted(Canvas canvas, Path path, Color color, {double gap = 7}) {
  final dot = Paint()..color = color;
  for (final metric in path.computeMetrics()) {
    for (var along = 0.0; along <= metric.length; along += gap) {
      final at = metric.getTangentForOffset(along);
      if (at != null) canvas.drawCircle(at.position, 1.6, dot);
    }
  }
}

/// Vertical dotted spine on the left of each stage row, matching the
/// `OnPipelineLine` tree standard used in order selection.
class _SpineRowPainter extends CustomPainter {
  const _SpineRowPainter({
    required this.color,
    required this.dotColor,
    required this.trunkX,
    required this.inset,
    required this.joinY,
  });

  final Color color;
  final Color dotColor;
  final double trunkX;
  final double inset;
  final double joinY;

  @override
  void paint(Canvas canvas, Size size) {
    final ink = color.withValues(alpha: 0.75);
    _dotted(
      canvas,
      Path()
        ..moveTo(trunkX, 0)
        ..lineTo(trunkX, size.height),
      ink,
      gap: 6,
    );
    _dotted(
      canvas,
      Path()
        ..moveTo(trunkX + 6, joinY)
        ..lineTo(inset, joinY),
      dotColor.withValues(alpha: 0.75),
      gap: 6,
    );
    canvas.drawCircle(Offset(trunkX, joinY), 3, Paint()..color = dotColor);
  }

  @override
  bool shouldRepaint(_SpineRowPainter old) =>
      old.color != color ||
      old.dotColor != dotColor ||
      old.trunkX != trunkX ||
      old.inset != inset ||
      old.joinY != joinY;
}

/// Dotted orthogonal flowchart rails connecting a main stage badge (`originX`)
/// down into each option card's center and merging back out cleanly underneath.
class _OptionsFlowPainter extends CustomPainter {
  const _OptionsFlowPainter({
    required this.color,
    required this.count,
    required this.width,
    required this.gap,
    required this.pad,
    required this.originX,
    required this.faintLast,
  });

  final Color color;
  final int count;
  final double width;
  final double gap;
  final double pad;
  final double originX;
  final bool faintLast;

  @override
  void paint(Canvas canvas, Size size) {
    if (count <= 0) return;
    final topRailY = pad * 0.5;
    final botRailY = size.height - pad * 0.5;
    final ink = color.withValues(alpha: 0.78);
    final faintInk = color.withValues(alpha: 0.35);
    final knot = Paint()..color = color;

    final centers = <double>[
      for (var j = 0; j < count; j += 1) j * (width + gap) + width / 2,
    ];
    final firstX = centers.first;
    final lastX = centers.last;

    // 1. Stem from stage badge down to top fork rail.
    _dotted(
      canvas,
      Path()
        ..moveTo(originX, 0)
        ..lineTo(originX, topRailY),
      ink,
      gap: 6,
    );
    canvas.drawCircle(Offset(originX, topRailY), 3, knot);

    // 2. Top horizontal distribution rail.
    final topLeft = originX < firstX ? originX : firstX;
    final topRight = originX > lastX ? originX : lastX;
    if (topRight - topLeft > 1) {
      _dotted(
        canvas,
        Path()
          ..moveTo(topLeft, topRailY)
          ..lineTo(topRight, topRailY),
        ink,
        gap: 6,
      );
    }

    // 3. Vertical stem behind each opaque option card (enters top, exits bottom).
    for (var j = 0; j < count; j += 1) {
      final x = centers[j];
      final faint = faintLast && j == count - 1;
      final paint = faint ? faintInk : ink;
      _dotted(
        canvas,
        Path()
          ..moveTo(x, topRailY)
          ..lineTo(x, faint ? pad : botRailY),
        paint,
        gap: 6,
      );
    }

    // 4. Bottom horizontal merge rail + return stem.
    final activeLastX = (faintLast && count > 1) ? centers[count - 2] : lastX;
    if (!(count == 1 && faintLast)) {
      final botLeft = originX < firstX ? originX : firstX;
      final botRight = originX > activeLastX ? originX : activeLastX;
      if (botRight - botLeft > 1) {
        _dotted(
          canvas,
          Path()
            ..moveTo(botLeft, botRailY)
            ..lineTo(botRight, botRailY),
          ink,
          gap: 6,
        );
      }
      canvas.drawCircle(Offset(originX, botRailY), 3, knot);
      _dotted(
        canvas,
        Path()
          ..moveTo(originX, botRailY)
          ..lineTo(originX, size.height),
        ink,
        gap: 6,
      );
    }
  }

  @override
  bool shouldRepaint(_OptionsFlowPainter old) =>
      old.color != color ||
      old.count != count ||
      old.width != width ||
      old.gap != gap ||
      old.pad != pad ||
      old.originX != originX ||
      old.faintLast != faintLast;
}
