import 'package:flutter/material.dart';

import '../../../../core/theme/soft_erp_theme.dart';

/// How one node of an order is drawn on the phone (owner's sketch,
/// 2026-12-27; Figma Mumbai 23–26).
enum PipelineDotLook { done, now, timeUp, pick, waiting }

/// One node's dot: green with a tick when done, a ring with a dot in it when
/// it is now (red when its time is up), a hollow ring when its option is to
/// be picked, and a small grey ring still to come.
class PipelineDot extends StatelessWidget {
  const PipelineDot({super.key, required this.look, this.size = 22});

  final PipelineDotLook look;
  final double size;

  @override
  Widget build(BuildContext context) {
    final ring = switch (look) {
      PipelineDotLook.timeUp => SoftErpTheme.dangerText,
      _ => SoftErpTheme.accent,
    };
    return SizedBox(
      width: size + 4,
      height: size + 4,
      child: Center(
        child: switch (look) {
          PipelineDotLook.done => Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: SoftErpTheme.successText,
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.check_rounded,
              size: size * 0.72,
              color: Colors.white,
            ),
          ),
          PipelineDotLook.now || PipelineDotLook.timeUp => Container(
            width: size + 4,
            height: size + 4,
            decoration: BoxDecoration(
              color: SoftErpTheme.cardSurface,
              shape: BoxShape.circle,
              border: Border.all(color: ring, width: 3),
            ),
            child: Center(
              child: Container(
                width: size * 0.45,
                height: size * 0.45,
                decoration: BoxDecoration(color: ring, shape: BoxShape.circle),
              ),
            ),
          ),
          PipelineDotLook.pick => Container(
            width: size + 4,
            height: size + 4,
            decoration: BoxDecoration(
              color: SoftErpTheme.accentSoft,
              shape: BoxShape.circle,
              border: Border.all(color: ring, width: 3),
            ),
          ),
          PipelineDotLook.waiting => Container(
            width: size - 4,
            height: size - 4,
            decoration: BoxDecoration(
              color: SoftErpTheme.cardSurface,
              shape: BoxShape.circle,
              border: Border.all(color: SoftErpTheme.textMuted, width: 2),
            ),
          ),
        },
      ),
    );
  }
}

/// The colour a node's name is written in beside or under its dot.
Color pipelineInkOf(PipelineDotLook look) => switch (look) {
  PipelineDotLook.done => SoftErpTheme.textPrimary,
  PipelineDotLook.now || PipelineDotLook.pick => SoftErpTheme.accent,
  PipelineDotLook.timeUp => SoftErpTheme.dangerText,
  PipelineDotLook.waiting => SoftErpTheme.textSecondary,
};

/// The green line runs up to the last node that is reached: done, now, time
/// up or to pick at.
int pipelineReached(List<PipelineDotLook> looks) {
  var last = -1;
  for (final (i, look) in looks.indexed) {
    if (look != PipelineDotLook.waiting) last = i;
  }
  return last;
}

class PipelineAcrossNode {
  const PipelineAcrossNode({
    required this.name,
    required this.look,
    this.key = '',
  });

  /// "Pre-processing".
  final String name;
  final PipelineDotLook look;

  /// The pipeline's node key, for tests and for picking a node.
  final String key;
}

/// An order's pipeline across, in circles with each node's name under it,
/// and a green line filled from dot to dot up to where the order is (the
/// owner's phone). Past what fits, the row scrolls sideways, opened at the
/// node that is now, with a fade at the edge.
class PipelineAcross extends StatefulWidget {
  const PipelineAcross({
    super.key,
    required this.nodes,
    this.dot = 22,
    this.nameSize = 13,
    this.selected,
    this.onTap,
  });

  final List<PipelineAcrossNode> nodes;
  final double dot;
  final double nameSize;

  /// The node drawn as picked out, by its index.
  final int? selected;
  final ValueChanged<int>? onTap;

  /// The narrowest a node is given before the row scrolls.
  static const double slotAtLeast = 72;

  @override
  State<PipelineAcross> createState() => _PipelineAcrossState();
}

class _PipelineAcrossState extends State<PipelineAcross> {
  final ScrollController _scroll = ScrollController();
  bool _opened = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  int get _nowAt {
    final nodes = widget.nodes;
    for (final (i, node) in nodes.indexed) {
      if (node.look != PipelineDotLook.done &&
          node.look != PipelineDotLook.waiting) {
        return i;
      }
    }
    return pipelineReached([for (final node in nodes) node.look]);
  }

  @override
  Widget build(BuildContext context) {
    final nodes = widget.nodes;
    if (nodes.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, box) {
        final fits = nodes.length * PipelineAcross.slotAtLeast <= box.maxWidth;
        final slot = fits
            ? box.maxWidth / nodes.length
            : PipelineAcross.slotAtLeast + 4;
        if (!fits && !_opened) {
          _opened = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!_scroll.hasClients) return;
            final to = (_nowAt - 1) * slot;
            _scroll.jumpTo(to.clamp(0, _scroll.position.maxScrollExtent));
          });
        }
        final row = Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (i, node) in nodes.indexed) _slot(i, node, slot),
          ],
        );
        if (fits) return row;
        return ShaderMask(
          shaderCallback: (rect) => const LinearGradient(
            colors: [Colors.white, Colors.white, Colors.transparent],
            stops: [0, 0.88, 1],
          ).createShader(rect),
          blendMode: BlendMode.dstIn,
          child: SingleChildScrollView(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            child: row,
          ),
        );
      },
    );
  }

  Widget _slot(int i, PipelineAcrossNode node, double slot) {
    final looks = [for (final one in widget.nodes) one.look];
    final reached = pipelineReached(looks);
    final last = widget.nodes.length - 1;
    Color lineOf(bool green) =>
        green ? SoftErpTheme.successText : SoftErpTheme.textMuted;
    final selected = widget.selected == i;
    final ink = pipelineInkOf(node.look);
    final strong =
        node.look != PipelineDotLook.done &&
        node.look != PipelineDotLook.waiting;
    final drawn = SizedBox(
      width: slot,
      child: Column(
        children: [
          SizedBox(
            height: widget.dot + 8,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: i == 0
                          ? const SizedBox.shrink()
                          : Container(height: 3, color: lineOf(i <= reached)),
                    ),
                    Expanded(
                      child: i == last
                          ? const SizedBox.shrink()
                          : Container(
                              height: 3,
                              color: lineOf(i + 1 <= reached),
                            ),
                    ),
                  ],
                ),
                PipelineDot(look: node.look, size: widget.dot),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
            decoration: selected
                ? BoxDecoration(
                    color: SoftErpTheme.accentSoft,
                    borderRadius: BorderRadius.circular(8),
                  )
                : null,
            child: Text(
              node.name,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: widget.nameSize,
                height: 1.2,
                fontWeight: strong || selected
                    ? FontWeight.w700
                    : FontWeight.w400,
                color: ink,
              ),
            ),
          ),
        ],
      ),
    );
    final tap = widget.onTap;
    return KeyedSubtree(
      key: ValueKey<String>(
        'pipeline_across_${node.key.isEmpty ? i : node.key}',
      ),
      child: tap == null
          ? drawn
          : InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => tap(i),
              child: drawn,
            ),
    );
  }
}
