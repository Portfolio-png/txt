import 'dart:math' as math;
import 'dart:ui';

import '../../../process_routes/domain/pipeline_graph.dart';

/// Where everything of a pipeline's graph is drawn (doc 21: positions are not
/// stored, the builder lays the graph out itself, top to bottom, the ways of a
/// split side by side, as in the owner's pictures).
class PipelineBuilderLayout {
  PipelineBuilderLayout._({
    required this.boxes,
    required this.lines,
    required this.adders,
    required this.size,
    required this.tidy,
  });

  /// Each node's box, by key: a stage's box holds what it is done with.
  final Map<String, Rect> boxes;
  final List<LaidLine> lines;

  /// Where "another way" is offered, by the split or decision it is for.
  final Map<String, Offset> adders;
  final Size size;

  /// False when the graph is not one the builder draws (made another way, or
  /// broken): it is then laid out row by row.
  final bool tidy;

  static const double margin = 56;
  static const double rowGap = 64;
  static const double branchDrop = 104;
  static const double joinDrop = 60;
  static const double columnGap = 44;
  static const double emptyWay = 150;
  static const double adderRoom = 64;

  /// How far a way back (doc 22 S2) swings out to the right of the boxes
  /// it joins.
  static const double backReach = 64;

  /// What a node's box needs: [usesHeight] a row for each thing a stage is
  /// done with.
  static Size sizeOf(PipelineGraphNode node) => switch (node.kind) {
    PipelineNodeKind.start => const Size(150, 46),
    PipelineNodeKind.end => const Size(176, 46),
    PipelineNodeKind.merge => const Size(36, 36),
    PipelineNodeKind.split || PipelineNodeKind.decision => const Size(232, 68),
    PipelineNodeKind.operation => Size(244, 68 + node.uses.length * usesHeight),
  };

  static const double usesHeight = 32;

  static PipelineBuilderLayout of(PipelineGraph graph) {
    final boxes = <String, Rect>{};
    final vias = <PipelineLine, List<Offset>>{};
    final adders = <String, Offset>{};
    var tidy = true;
    var size = Size.zero;
    final start = graph.nodes
        .where((one) => one.kind == PipelineNodeKind.start)
        .firstOrNull;
    final chained = start == null
        ? null
        : _Chainer(graph).chain(start.key, null);
    if (chained == null) {
      tidy = false;
    } else {
      chained.place(const Offset(margin, margin), boxes, vias, adders);
      size = Size(chained.width + margin * 2, chained.height + margin * 2);
    }
    if (!tidy) {
      boxes.clear();
      vias.clear();
      adders.clear();
      size = _rows(graph, boxes);
    } else {
      // Nodes nothing leads to: a row of their own under the rest.
      final loose = [
        for (final node in graph.nodes)
          if (!boxes.containsKey(node.key)) node,
      ];
      if (loose.isNotEmpty) {
        var x = margin;
        final y = size.height;
        var tallest = 0.0;
        for (final node in loose) {
          final s = sizeOf(node);
          boxes[node.key] = Offset(x, y) & s;
          x += s.width + columnGap;
          tallest = math.max(tallest, s.height);
        }
        size = Size(
          math.max(size.width, x - columnGap + margin),
          y + tallest + margin,
        );
      }
    }
    final laid = <LaidLine>[];
    for (final line in graph.lines) {
      final from = boxes[line.from];
      final to = boxes[line.to];
      if (from == null || to == null) continue;
      final fromNode = graph.node(line.from);
      final toNode = graph.node(line.to);
      if (line.back) {
        // Out of the right side, round and up into the right side of the
        // earlier stage.
        final reach = math.max(from.right, to.right) + backReach;
        size = Size(math.max(size.width, reach + margin), size.height);
        laid.add(
          LaidLine(
            line: line,
            from: from.centerRight,
            to: to.centerRight,
            through: [
              Offset(reach, from.center.dy),
              Offset(reach, to.center.dy),
            ],
            outOfBranch: fromNode?.kind.branches ?? false,
            back: true,
          ),
        );
        continue;
      }
      laid.add(
        LaidLine(
          line: line,
          from: from.bottomCenter,
          to: to.topCenter,
          through: vias[line] ?? const <Offset>[],
          outOfBranch: fromNode?.kind.branches ?? false,
          intoMerge: toNode?.kind == PipelineNodeKind.merge,
        ),
      );
    }
    return PipelineBuilderLayout._(
      boxes: boxes,
      lines: laid,
      adders: adders,
      size: size,
      tidy: tidy,
    );
  }

  /// Row by row, a row for each step from the Start: for a graph the
  /// builder does not draw itself.
  static Size _rows(PipelineGraph graph, Map<String, Rect> boxes) {
    final depth = <String, int>{};
    final left = {
      for (final node in graph.nodes) node.key: graph.into(node.key).length,
    };
    final ready = [
      for (final node in graph.nodes)
        if (left[node.key] == 0) node.key,
    ];
    for (final key in ready) {
      depth[key] = 0;
    }
    while (ready.isNotEmpty) {
      final key = ready.removeAt(0);
      for (final line in graph.out(key)) {
        if (!left.containsKey(line.to)) continue;
        depth[line.to] = math.max(depth[line.to] ?? 0, (depth[key] ?? 0) + 1);
        left[line.to] = left[line.to]! - 1;
        if (left[line.to] == 0) ready.add(line.to);
      }
    }
    final deepest = depth.values.fold<int>(0, math.max);
    for (final node in graph.nodes) {
      depth.putIfAbsent(node.key, () => deepest + 1);
    }
    final rows = <int, List<PipelineGraphNode>>{};
    for (final node in graph.nodes) {
      rows.putIfAbsent(depth[node.key]!, () => []).add(node);
    }
    final widths = {
      for (final entry in rows.entries)
        entry.key:
            entry.value.fold<double>(0, (sum, n) => sum + sizeOf(n).width) +
            columnGap * (entry.value.length - 1),
    };
    final widest = widths.values.fold<double>(0, math.max);
    var y = margin;
    for (final row in rows.keys.toList()..sort()) {
      var x = margin + (widest - widths[row]!) / 2;
      var tallest = 0.0;
      for (final node in rows[row]!) {
        final s = sizeOf(node);
        boxes[node.key] = Offset(x, y) & s;
        x += s.width + columnGap;
        tallest = math.max(tallest, s.height);
      }
      y += tallest + rowGap;
    }
    return Size(widest + margin * 2, y - rowGap + margin);
  }
}

/// A line as drawn: out of the bottom of one box into the top of the next,
/// [through] the top and the bottom of its own column when it is a way with
/// nothing on it.
class LaidLine {
  const LaidLine({
    required this.line,
    required this.from,
    required this.to,
    this.through = const <Offset>[],
    this.outOfBranch = false,
    this.intoMerge = false,
    this.back = false,
  });

  final PipelineLine line;
  final Offset from;
  final Offset to;
  final List<Offset> through;
  final bool outOfBranch;
  final bool intoMerge;

  /// A way back: out of a box's right side, up, into the earlier box's.
  final bool back;

  /// The curve: an S between points at different places across, straight
  /// down between two one under the other; a way back rounds the corners
  /// of its swing out to the right.
  Path get path {
    if (back && through.length == 2) {
      final out = through.first;
      final up = through.last;
      final bend = math.min(24.0, (out.dy - up.dy).abs() / 2);
      return Path()
        ..moveTo(from.dx, from.dy)
        ..lineTo(out.dx - bend, out.dy)
        ..quadraticBezierTo(out.dx, out.dy, out.dx, out.dy - bend)
        ..lineTo(up.dx, up.dy + bend)
        ..quadraticBezierTo(up.dx, up.dy, up.dx - bend, up.dy)
        ..lineTo(to.dx, to.dy);
    }
    final path = Path()..moveTo(from.dx, from.dy);
    var at = from;
    for (final next in [...through, to]) {
      if ((next.dx - at.dx).abs() < 0.5) {
        path.lineTo(next.dx, next.dy);
      } else {
        final half = (next.dy - at.dy) / 2;
        path.cubicTo(
          at.dx,
          at.dy + half,
          next.dx,
          next.dy - half,
          next.dx,
          next.dy,
        );
      }
      at = next;
    }
    return path;
  }

  /// Where its ⊕ sits: something is put on the line there; on a way back,
  /// where it says how many times.
  Offset get plus {
    if (back && through.length == 2) {
      return Offset(through.first.dx, (through.first.dy + through.last.dy) / 2);
    }
    if (through.length >= 2) {
      return Offset(through.first.dx, (through.first.dy + through.last.dy) / 2);
    }
    if (through.length == 1) return through.first;
    if (outOfBranch) return Offset(to.dx, to.dy - 18);
    if (intoMerge) return Offset(from.dx, from.dy + 18);
    return Offset((from.dx + to.dx) / 2, (from.dy + to.dy) / 2);
  }

  /// Where a way's name sits: the middle of the curve out of the split.
  Offset get labelAt {
    if (back && through.isNotEmpty) {
      return Offset((from.dx + through.first.dx) / 2, from.dy - 18);
    }
    final end = through.isEmpty ? to : through.first;
    final t = through.isEmpty ? 0.42 : 0.5;
    return Offset(
      from.dx + (end.dx - from.dx) * 0.5,
      from.dy + (end.dy - from.dy) * t,
    );
  }
}

/// A part of the drawing laid out on its own, placed once its corner is
/// known.
class _Block {
  _Block(this.width, this.height, this.place);

  final double width;
  final double height;
  final void Function(
    Offset corner,
    Map<String, Rect> boxes,
    Map<PipelineLine, List<Offset>> vias,
    Map<String, Offset> adders,
  )
  place;
}

class _Chainer {
  _Chainer(this.graph);

  final PipelineGraph graph;
  final Set<String> _seen = <String>{};

  /// The nodes from [from] on, one under the other, until [until] (not
  /// drawn here). Null when the graph is not one the builder draws.
  _Block? chain(String from, String? until) {
    final items = <_Block>[];
    String? at = from;
    while (at != null && at != until) {
      final node = graph.node(at);
      if (node == null || !_seen.add(at)) return null;
      final outs = graph.out(at);
      final onward = node.kind.branches ? graph.onwardOf(at) : null;
      if (onward != null && graph.mergeOf(at) == null) {
        final side = _aside(node);
        if (side == null) return null;
        items.add(side);
        at = onward.to;
        continue;
      }
      if (node.kind.branches && outs.isNotEmpty) {
        final merge = graph.mergeOf(at);
        if (merge == null || _seen.contains(merge)) return null;
        final group = _branch(node, outs, merge);
        if (group == null) return null;
        items.add(group);
        _seen.add(merge);
        final after = graph.out(merge);
        if (after.length > 1) return null;
        at = after.isEmpty ? null : after.first.to;
        continue;
      }
      items.add(_single(node));
      if (outs.length > 1) return null;
      // The last stage of a way back: the way ends here (doc 22 S2).
      if (outs.isEmpty && graph.backFrom(at) != null) break;
      at = outs.isEmpty ? null : outs.first.to;
    }
    if (at != null &&
        graph.node(at) != null &&
        graph.out(at).isEmpty &&
        graph.backFrom(at) != null &&
        until == null) {
      at = null;
    }
    if (until != null && at != until) return null;
    if (items.isEmpty) return _Block(0, 0, (_, _, _, _) {});
    final width = items.fold<double>(0, (most, b) => math.max(most, b.width));
    final height =
        items.fold<double>(0, (sum, b) => sum + b.height) +
        PipelineBuilderLayout.rowGap * (items.length - 1);
    return _Block(width, height, (corner, boxes, vias, adders) {
      var y = corner.dy;
      for (final item in items) {
        item.place(
          Offset(corner.dx + (width - item.width) / 2, y),
          boxes,
          vias,
          adders,
        );
        y += item.height + PipelineBuilderLayout.rowGap;
      }
    });
  }

  /// A split or a decision whose ways go back but one (doc 22 S2): the ways
  /// back side by side to its right, the run going on below it.
  _Block? _aside(PipelineGraphNode node) {
    final ways = <_Block>[];
    for (final line in graph.out(node.key)) {
      if (!graph.goesBack(line)) continue;
      final way = chain(line.to, null);
      if (way == null) return null;
      ways.add(way);
    }
    final top = PipelineBuilderLayout.sizeOf(node);
    final sideWidth = ways.isEmpty
        ? 0.0
        : ways.fold<double>(0, (sum, w) => sum + w.width) +
              PipelineBuilderLayout.columnGap * ways.length;
    final sideHeight = ways.fold<double>(
      0,
      (most, w) => math.max(most, w.height),
    );
    final drop = PipelineBuilderLayout.branchDrop;
    final width = top.width + sideWidth * 2;
    final height = ways.isEmpty
        ? top.height
        : math.max(top.height, top.height + drop / 2 + sideHeight);
    return _Block(width, height, (corner, boxes, vias, adders) {
      final left = corner.dx + (width - top.width) / 2;
      boxes[node.key] = Offset(left, corner.dy) & top;
      var x = left + top.width + PipelineBuilderLayout.columnGap;
      final y = corner.dy + top.height + drop / 2;
      for (final way in ways) {
        way.place(Offset(x, y), boxes, vias, adders);
        x += way.width + PipelineBuilderLayout.columnGap;
      }
    });
  }

  _Block _single(PipelineGraphNode node) {
    final size = PipelineBuilderLayout.sizeOf(node);
    return _Block(size.width, size.height, (corner, boxes, _, _) {
      boxes[node.key] = corner & size;
    });
  }

  /// A split or a decision, its ways side by side under it, and the merge
  /// where they meet.
  _Block? _branch(
    PipelineGraphNode node,
    List<PipelineLine> outs,
    String mergeKey,
  ) {
    final merge = graph.node(mergeKey)!;
    final ways = <_Block?>[];
    for (final line in outs) {
      if (line.to == mergeKey) {
        ways.add(null);
        continue;
      }
      final way = chain(line.to, mergeKey);
      if (way == null) return null;
      ways.add(way);
    }
    final top = PipelineBuilderLayout.sizeOf(node);
    final bottom = PipelineBuilderLayout.sizeOf(merge);
    final widths = [
      for (final way in ways)
        math.max(way?.width ?? 0, PipelineBuilderLayout.emptyWay),
    ];
    final waysWidth =
        widths.fold<double>(0, (sum, w) => sum + w) +
        PipelineBuilderLayout.columnGap * (ways.length - 1);
    final tallest = ways.fold<double>(
      0,
      (most, way) => math.max(most, way?.height ?? 0),
    );
    final waysHeight = math.max(tallest, 24.0);
    final width = math.max(
      math.max(top.width, bottom.width),
      waysWidth + PipelineBuilderLayout.adderRoom * 2,
    );
    final height =
        top.height +
        PipelineBuilderLayout.branchDrop +
        waysHeight +
        PipelineBuilderLayout.joinDrop +
        bottom.height;
    return _Block(width, height, (corner, boxes, vias, adders) {
      boxes[node.key] =
          Offset(corner.dx + (width - top.width) / 2, corner.dy) & top;
      final waysTop = corner.dy + top.height + PipelineBuilderLayout.branchDrop;
      var x = corner.dx + (width - waysWidth) / 2;
      for (var i = 0; i < ways.length; i += 1) {
        final way = ways[i];
        if (way == null) {
          // Straight down its own column, so it never crosses another way.
          final column = x + widths[i] / 2;
          vias[outs[i]] = [
            Offset(column, waysTop),
            Offset(column, waysTop + waysHeight),
          ];
        } else {
          way.place(
            Offset(x + (widths[i] - way.width) / 2, waysTop),
            boxes,
            vias,
            adders,
          );
        }
        x += widths[i] + PipelineBuilderLayout.columnGap;
      }
      adders[node.key] = Offset(
        x -
            PipelineBuilderLayout.columnGap +
            PipelineBuilderLayout.adderRoom / 2,
        waysTop - 18,
      );
      boxes[mergeKey] =
          Offset(
            corner.dx + (width - bottom.width) / 2,
            waysTop + waysHeight + PipelineBuilderLayout.joinDrop,
          ) &
          bottom;
    });
  }
}
