import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../domain/work_order_models.dart';
import 'job_pipeline.dart';

/// An order's pipeline hanging from its field on a dotted line: each stage in
/// order, one below another, and at the end what comes out (owner,
/// 2026-12-14: "make the dotted lines, and add those nodes in line below one
/// by one, with text", and then "dont show the folder"). A stage left out
/// keeps its place, to be put back from there.
class PipelineTree extends StatelessWidget {
  const PipelineTree({
    super.key,
    required this.name,
    required this.stages,
    required this.onSkipped,
    this.above = 0,
  });

  /// What its parts are found by.
  final String name;
  final List<JobStage> stages;

  /// Called with the id of every stage left out.
  final ValueChanged<Set<int>> onSkipped;

  /// How far above this the line starts: at the field it hangs from.
  final double above;

  static const double _row = 46;

  /// Where the line runs down, and where what hangs on it starts.
  static const double _trunk = 18;
  static const double _in = 46;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _LinesPainter(
      nodes: stages.length + 1,
      above: above,
      color: SoftErpTheme.textSecondary,
    ),
    child: Padding(
      padding: const EdgeInsets.only(left: _in),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final stage in stages)
            _Stage(
              key: ValueKey<String>('${name}_stage_${stage.name}'),
              stage: stage,
              fixed: stageFixedBecause(stages, stage),
              onTick: () => onSkipped(skippedAfter(stages, stage)),
            ),
          _Node(
            mark: Icon(Icons.circle, size: 10, color: SoftErpTheme.accentInk),
            text: kEndProduct,
            color: SoftErpTheme.textPrimary,
            weight: FontWeight.w700,
          ),
        ],
      ),
    ),
  );
}

/// What hangs on the line: its mark, and its name beside it.
class _Node extends StatelessWidget {
  const _Node({
    required this.mark,
    required this.text,
    required this.color,
    this.weight = FontWeight.w500,
  });

  final Widget mark;
  final String text;
  final Color color;
  final FontWeight weight;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: PipelineTree._row,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(width: 22, child: Center(child: mark)),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 16, fontWeight: weight, color: color),
          ),
        ),
        const SizedBox(width: 12),
      ],
    ),
  );
}

/// A stage, ticked while the order goes through it.
class _Stage extends StatelessWidget {
  const _Stage({
    super.key,
    required this.stage,
    required this.fixed,
    required this.onTick,
  });

  final JobStage stage;

  /// Why it cannot be ticked or unticked, or null when it can.
  final String? fixed;
  final VoidCallback onTick;

  @override
  Widget build(BuildContext context) {
    final on = !stage.isSkipped;
    return Tooltip(
      message: fixed ?? '',
      child: Semantics(
        checked: on,
        enabled: fixed == null,
        label: stage.name,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: fixed == null ? onTick : null,
            borderRadius: BorderRadius.circular(8),
            child: ExcludeSemantics(
              child: _Node(
                mark: Icon(
                  on
                      ? Icons.check_box_rounded
                      : Icons.check_box_outline_blank_rounded,
                  size: 22,
                  color: on && fixed == null
                      ? SoftErpTheme.accentInk
                      : SoftErpTheme.textSecondary,
                ),
                text: stage.name,
                color: on
                    ? SoftErpTheme.textPrimary
                    : SoftErpTheme.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The dotted line down from the field, and in to each of the [nodes].
class _LinesPainter extends CustomPainter {
  const _LinesPainter({
    required this.nodes,
    required this.above,
    required this.color,
  });

  final int nodes;
  final double above;
  final Color color;

  static const double _apart = 5;

  @override
  void paint(Canvas canvas, Size size) {
    const x = PipelineTree._trunk;
    const to = PipelineTree._in - 4;
    double middle(int i) => PipelineTree._row * (i + 0.5);
    final dots = <Offset>[
      // Up from the last one, so that its corner is a dot.
      for (var y = middle(nodes - 1); y >= 3 - above; y -= _apart) Offset(x, y),
      for (var i = 0; i < nodes; i += 1)
        for (var at = x + _apart; at <= to; at += _apart) Offset(at, middle(i)),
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
  bool shouldRepaint(_LinesPainter old) =>
      old.nodes != nodes || old.above != above || old.color != color;
}
