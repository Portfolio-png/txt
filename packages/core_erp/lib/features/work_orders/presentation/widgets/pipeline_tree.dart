import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../process_routes/domain/stage_pipeline.dart';
import '../../domain/work_order_models.dart';
import 'job_pipeline.dart';

/// One row hanging from the Pipeline field on a dotted line (owner,
/// 2026-12-14: "make the dotted lines, and add those nodes in line below one
/// by one, with text"). Each row draws its own piece of the line, so rows can
/// be scrolled, added and moved.
class OnPipelineLine extends StatelessWidget {
  const OnPipelineLine({
    super.key,
    required this.child,
    this.joined = true,
    this.ends = false,
  });

  /// The first piece: from the field down to the first row.
  static const Widget top = SizedBox(
    height: 10,
    child: OnPipelineLine(joined: false, child: SizedBox()),
  );

  /// The last piece: round a soft corner into what comes out.
  static Widget get end => OnPipelineLine(
    ends: true,
    child: SizedBox(
      height: height,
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
    ),
  );

  static const double height = 40;

  /// Where the line runs down, and where what hangs on it starts.
  static const double _trunk = 18;
  static const double inset = 44;

  final Widget child;

  /// The line goes in to the middle of this row; it passes a row it does not.
  final bool joined;
  final bool ends;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _LinePainter(
      joined: joined,
      ends: ends,
      color: SoftErpTheme.textSecondary,
    ),
    child: Padding(
      padding: const EdgeInsets.only(left: inset),
      child: child,
    ),
  );
}

class _LinePainter extends CustomPainter {
  const _LinePainter({
    required this.joined,
    required this.ends,
    required this.color,
  });

  final bool joined;
  final bool ends;
  final Color color;

  /// A stage's row is a whole number of these high, so the dots keep their
  /// distance from one to the next.
  static const double _apart = 5;
  static const double _corner = 18;

  @override
  void paint(Canvas canvas, Size size) {
    const x = OnPipelineLine._trunk;
    const to = OnPipelineLine.inset + 2;
    final middle = size.height / 2;
    final corner = Path()
      ..moveTo(x, 0)
      ..lineTo(x, middle - _corner)
      ..arcToPoint(
        Offset(x + _corner, middle),
        radius: const Radius.circular(_corner),
        clockwise: false,
      )
      ..lineTo(to, middle);
    final dots = <Offset>[
      if (ends)
        for (final part in corner.computeMetrics())
          for (var at = 0.0; at <= part.length; at += _apart)
            part.getTangentForOffset(at)!.position
      else ...[
        for (var y = 0.0; y < size.height; y += _apart) Offset(x, y),
        if (joined)
          for (var at = x + _apart; at <= to; at += _apart) Offset(at, middle),
      ],
    ];
    canvas.drawPoints(
      ui.PointMode.points,
      dots,
      Paint()
        ..color = color
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_LinePainter old) =>
      old.joined != joined || old.ends != ends || old.color != color;
}

/// What hangs from the field, scrolled in the room there is: more stages never
/// make the form bigger (owner: "if the stages are increasing, then don't
/// enlarge the pop-up that we have for create order").
class PipelineScroll extends StatelessWidget {
  const PipelineScroll({
    super.key,
    required this.controller,
    required this.fits,
    required this.slivers,
  });

  final ScrollController controller;

  /// There is a height to keep to. When not, what holds it scrolls.
  final bool fits;
  final List<Widget> slivers;

  @override
  Widget build(BuildContext context) {
    if (!fits) {
      return CustomScrollView(
        shrinkWrap: true,
        primary: false,
        physics: const NeverScrollableScrollPhysics(),
        slivers: slivers,
      );
    }
    return Scrollbar(
      controller: controller,
      thumbVisibility: true,
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: CustomScrollView(
          controller: controller,
          shrinkWrap: true,
          slivers: slivers,
        ),
      ),
    );
  }
}

/// Lets a person choose the machine, or with [bench] the bench, [stage] is
/// done at. [at] is the row it will stand in: the list opens by it.
typedef StagePlacing =
    Future<void> Function(
      BuildContext at,
      JobStage stage, {
      required bool bench,
    });

/// An order's pipeline on its line: each stage in order, one below another,
/// and at the end what comes out.
///
/// Clicking a stage gives two dots under it (owner, 2026-12-15: "instead of
/// deselecting by single click"), the first for a machine and the second for a
/// bench. Each grows a branch under the stage with what was chosen. Where the
/// material comes in they say who brings it instead. The × at
/// its end leaves the stage out: the line passes it by, and it keeps its place
/// to be put back from there.
/// The nodes under a main node, an order going through one of them.
typedef PipelineWays = ({int mainStageId, List<PipelineStage> options});

class PipelineTree extends StatefulWidget {
  const PipelineTree({
    super.key,
    required this.name,
    required this.stages,
    required this.onSkipped,
    required this.onPlace,
    required this.onUnplace,
    required this.onMaterial,
    this.ways = const <int, PipelineWays>{},
    this.onWay,
    this.fits = false,
  });

  /// What its parts are found by.
  final String name;
  final List<JobStage> stages;

  /// The nodes a stage is one of, by the stage id of the one it is now: its
  /// main node's and the others under it (owner, 2026-12-18: "any one of
  /// them"). Opened, the stage offers them.
  final Map<int, PipelineWays> ways;

  /// Another node under a main node was chosen: the main node's stage id and
  /// the node's.
  final void Function(int mainStageId, int stageId)? onWay;

  /// Called with the id of every stage left out.
  final ValueChanged<Set<int>> onSkipped;
  final StagePlacing onPlace;

  /// Takes the machine, or the bench, off a stage.
  final void Function(JobStage stage, {required bool bench}) onUnplace;

  /// Who brings the material, said at the stage it comes in at; null: not said.
  final void Function(JobStage stage, MaterialFrom? from) onMaterial;

  /// See [PipelineScroll.fits].
  final bool fits;

  @override
  State<PipelineTree> createState() => _PipelineTreeState();
}

class _PipelineTreeState extends State<PipelineTree> {
  final ScrollController _scroll = ScrollController();
  final GlobalKey _branch = GlobalKey(debugLabel: 'stage_branch');

  /// The stage whose dots are shown, by id.
  int? _open;

  /// The branch something is being chosen for; drawn before there is anything
  /// on it.
  ({int stageId, bool bench})? _choosing;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _choose(JobStage stage, {required bool bench}) {
    if (_choosing != null) return;
    setState(() => _choosing = (stageId: stage.stageId, bench: bench));
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final at = _branch.currentContext;
      try {
        if (at == null || !at.mounted) return;
        Scrollable.ensureVisible(
          at,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        );
        await widget.onPlace(at, stage, bench: bench);
      } finally {
        if (mounted) setState(() => _choosing = null);
      }
    });
  }

  @override
  Widget build(BuildContext context) => PipelineScroll(
    controller: _scroll,
    fits: widget.fits,
    slivers: [
      SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            OnPipelineLine.top,
            for (final stage in widget.stages) ..._stage(stage),
            OnPipelineLine.end,
          ],
        ),
      ),
    ],
  );

  List<Widget> _stage(JobStage stage) {
    final on = !stage.isSkipped;
    final open = on && _open == stage.stageId;
    final branches = [
      for (final bench in const [false, true])
        if (on &&
            !stage.takesMaterial &&
            (_nameOf(stage, bench).isNotEmpty ||
                _choosing == (stageId: stage.stageId, bench: bench)))
          bench,
    ];
    final material = on && stage.takesMaterial ? stage.place.material : null;
    final ways = widget.ways[stage.stageId];
    void skip() => widget.onSkipped(skippedAfter(widget.stages, stage));
    return [
      OnPipelineLine(
        joined: on,
        child: _Stage(
          key: ValueKey<String>('${widget.name}_stage_${stage.name}'),
          skipKey: ValueKey<String>('${widget.name}_skip_${stage.name}'),
          stage: stage,
          open: open,
          fixed: stageFixedBecause(widget.stages, stage),
          onTap: on
              ? () => setState(() => _open = open ? null : stage.stageId)
              : skip,
          onSkip: skip,
        ),
      ),
      if (open && ways != null && widget.onWay != null)
        OnPipelineLine(
          joined: false,
          child: Padding(
            padding: const EdgeInsets.only(left: 3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final option in ways.options)
                  _Dot(
                    key: ValueKey<String>(
                      '${widget.name}_way_${option.name}',
                    ),
                    label: option.name,
                    filled: option.stageId == stage.stageId,
                    // It stays open on the one chosen.
                    onTap: () {
                      setState(() => _open = option.stageId);
                      widget.onWay!(ways.mainStageId, option.stageId);
                    },
                  ),
              ],
            ),
          ),
        ),
      if (open)
        OnPipelineLine(
          joined: false,
          child: Padding(
            padding: const EdgeInsets.only(left: 3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (stage.takesMaterial)
                  for (final from in MaterialFrom.values)
                    _Dot(
                      key: ValueKey<String>(
                        '${widget.name}_${from.name}_${stage.name}',
                      ),
                      label: from.label,
                      filled: material == from,
                      onTap: () => widget.onMaterial(stage, from),
                    )
                else
                  for (final bench in const [false, true])
                    _Dot(
                      key: ValueKey<String>(
                        '${widget.name}_${_kind(bench)}_${stage.name}',
                      ),
                      label: bench ? 'Bench' : 'Machine',
                      filled: _nameOf(stage, bench).isNotEmpty,
                      onTap: () => _choose(stage, bench: bench),
                    ),
              ],
            ),
          ),
        ),
      if (material != null)
        OnPipelineLine(
          joined: false,
          child: OnPipelineLine(
            ends: true,
            child: _Place(
              key: ValueKey<String>('${widget.name}_material_of_${stage.name}'),
              removeKey: ValueKey<String>(
                '${widget.name}_material_off_${stage.name}',
              ),
              what: 'Material',
              icon: Icons.inventory_2_outlined,
              name: material.label,
              onTap: () => setState(() => _open = stage.stageId),
              onRemove: () => widget.onMaterial(stage, null),
            ),
          ),
        ),
      for (final bench in branches)
        OnPipelineLine(
          joined: false,
          child: OnPipelineLine(
            ends: bench == branches.last,
            child: _Place(
              key: _choosing == (stageId: stage.stageId, bench: bench)
                  ? _branch
                  : ValueKey<String>(
                      '${widget.name}_${_kind(bench)}_of_${stage.name}',
                    ),
              removeKey: ValueKey<String>(
                '${widget.name}_${_kind(bench)}_off_${stage.name}',
              ),
              what: bench ? 'Bench' : 'Machine',
              icon: bench
                  ? Icons.table_restaurant_outlined
                  : Icons.precision_manufacturing_outlined,
              name: _nameOf(stage, bench),
              onTap: () => _choose(stage, bench: bench),
              onRemove: () => widget.onUnplace(stage, bench: bench),
            ),
          ),
        ),
    ];
  }

  static String _kind(bool bench) => bench ? 'bench' : 'machine';

  static String _nameOf(JobStage stage, bool bench) =>
      bench ? stage.place.benchName : stage.place.machineName;
}

/// One of the two dots under a stage, with what it gives beside it (owner,
/// 2026-12-15: "don't just give those 2 circles"); full once it has been given
/// one.
class _Dot extends StatelessWidget {
  const _Dot({
    super.key,
    required this.label,
    required this.filled,
    required this.onTap,
  });

  final String label;
  final bool filled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        height: 25,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 13,
              height: 13,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: filled ? SoftErpTheme.accentInk : null,
                border: Border.all(color: SoftErpTheme.accentInk, width: 2),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(fontSize: 14, color: SoftErpTheme.textPrimary),
            ),
          ],
        ),
      ),
    ),
  );
}

/// What is on a stage's branch: a machine, a bench, or who brings the material.
/// A click chooses another.
class _Place extends StatelessWidget {
  const _Place({
    super.key,
    required this.removeKey,
    required this.what,
    required this.icon,
    required this.name,
    required this.onTap,
    required this.onRemove,
  });

  final Key removeKey;
  final String what;
  final IconData icon;

  /// Empty while the first one is being chosen.
  final String name;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 35,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Tooltip(
              message: what,
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(icon, size: 18, color: SoftErpTheme.accentInk),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            name.isEmpty ? what : name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              color: name.isEmpty
                                  ? SoftErpTheme.textSecondary
                                  : SoftErpTheme.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (name.isNotEmpty)
            IconButton(
              key: removeKey,
              tooltip: 'Take $name off',
              onPressed: onRemove,
              constraints: const BoxConstraints.tightFor(width: 28, height: 28),
              padding: EdgeInsets.zero,
              icon: Icon(
                Icons.close_rounded,
                size: 16,
                color: SoftErpTheme.textSecondary,
              ),
            ),
        ],
      ),
    );
  }
}

/// A stage's name, and after it, while it is pointed at or open, what leaves
/// it out or puts it back.
class _Stage extends StatefulWidget {
  const _Stage({
    super.key,
    required this.skipKey,
    required this.stage,
    required this.open,
    required this.fixed,
    required this.onTap,
    required this.onSkip,
  });

  final Key skipKey;
  final JobStage stage;

  /// Its dots are shown.
  final bool open;

  /// Why it cannot be left out or put back, or null when it can.
  final String? fixed;
  final VoidCallback onTap;
  final VoidCallback onSkip;

  @override
  State<_Stage> createState() => _StageState();
}

class _StageState extends State<_Stage> {
  bool _pointed = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final on = !widget.stage.isSkipped;
    final free = widget.fixed == null;
    return MouseRegion(
      onEnter: (_) => setState(() => _pointed = true),
      onExit: (_) => setState(() => _pointed = false),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (has) => setState(() => _focused = has),
        child: SizedBox(
          height: OnPipelineLine.height,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Tooltip(
                  message: !on
                      ? ''
                      : widget.stage.takesMaterial
                      ? 'Who brings the material'
                      : 'Machine and bench',
                  waitDuration: const Duration(milliseconds: 600),
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      onTap: widget.onTap,
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 8,
                        ),
                        child: Text(
                          widget.stage.fullName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: widget.open
                                ? FontWeight.w700
                                : on
                                ? FontWeight.w500
                                : FontWeight.w400,
                            color: on
                                ? SoftErpTheme.textPrimary
                                : SoftErpTheme.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              // Its room is always kept, so no name moves.
              Opacity(
                opacity: _pointed || _focused || widget.open || !on ? 1 : 0,
                child: IconButton(
                  key: widget.skipKey,
                  tooltip: widget.fixed ?? (on ? 'Leave out' : 'Put back'),
                  onPressed: free ? widget.onSkip : null,
                  constraints: const BoxConstraints.tightFor(
                    width: 30,
                    height: 30,
                  ),
                  padding: EdgeInsets.zero,
                  icon: Icon(
                    on ? Icons.close_rounded : Icons.add_rounded,
                    size: 18,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
