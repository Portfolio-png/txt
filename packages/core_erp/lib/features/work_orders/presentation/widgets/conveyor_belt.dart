import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import 'pipeline_across.dart';

/// The order's line drawn as a conveyor seen from above (owner, 2026-12-28;
/// Figma Mumbai, "Conveyor · open box and vertical"). Each node is a station
/// on the belt. A node that is done keeps a green receipt; the node that is
/// now holds the order as an open box, its white squares the pieces done
/// there; a node still to come shows an empty spot.

/// The belt and the carton keep their own colours in light and dark.
class ConveyorColors {
  static const belt = Color(0xFF2F3441);
  static const roller = Color(0xFF3A404E);
  static const rail = Color(0xFF8A90A0);
  static const cardboard = Color(0xFFC9965A);
  static const cardboardEdge = Color(0xFFA57640);
  static const cardboardInside = Color(0xFF7E5530);
  static const tape = Color(0xFFE4C28F);
}

/// How the squares of an open box stand for an order of [total] pieces with
/// [done] of them done: over 100 pieces, 100 squares of total ÷ 100 each;
/// up to 100, one square a piece. A square partly done is drawn faint.
class BoxSquares {
  const BoxSquares._(this.count, this.full, this.part);

  factory BoxSquares.of(int done, int total) {
    if (total <= 0) return const BoxSquares._(100, 0, 0);
    final count = total > 100 ? 100 : total;
    final each = total > 100 ? total / 100 : 1.0;
    final units = math.min(done.clamp(0, total) / each, count.toDouble());
    final full = units.floor();
    return BoxSquares._(count, full, units - full);
  }

  /// Squares drawn.
  final int count;

  /// Squares all white.
  final int full;

  /// How much of the next square is done, 0 to 1; drawn faint above 0.02.
  final double part;

  bool get hasPart => part > 0.02 && full < count;

  /// "1 square = 100 pcs", "1 square = 1 pc".
  static String eachSaid(int total) {
    if (total <= 100) return '1 square = 1 pc';
    final each = total / 100;
    final said = each == each.roundToDouble()
        ? each.round().toString()
        : each.toStringAsFixed(1);
    return '1 square = $said pcs';
  }
}

/// Draws the open carton from above into [box] (a square): four flaps folded
/// out, the inside, and its squares.
void paintOpenBox(Canvas canvas, Rect box, int done, int total) {
  final k = box.width / 104;
  Offset at(double x, double y) => box.topLeft + Offset(x * k, y * k);
  Path poly(List<List<double>> points) {
    final path = Path()
      ..moveTo(
        at(points[0][0], points[0][1]).dx,
        at(points[0][0], points[0][1]).dy,
      );
    for (final p in points.skip(1)) {
      final o = at(p[0], p[1]);
      path.lineTo(o.dx, o.dy);
    }
    return path..close();
  }

  final flaps = [
    poly([
      [19, 1],
      [85, 1],
      [90, 14],
      [14, 14],
    ]),
    poly([
      [14, 90],
      [90, 90],
      [85, 103],
      [19, 103],
    ]),
    poly([
      [1, 19],
      [14, 14],
      [14, 90],
      [1, 85],
    ]),
    poly([
      [103, 19],
      [90, 14],
      [90, 90],
      [103, 85],
    ]),
  ];
  final shadow = Paint()
    ..color = Colors.black.withValues(alpha: 0.35)
    ..maskFilter = MaskFilter.blur(BlurStyle.normal, 4 * k);
  final outline = Path();
  for (final flap in flaps) {
    outline.addPath(flap, Offset.zero);
  }
  outline.addRect(Rect.fromPoints(at(14, 14), at(90, 90)));
  canvas.drawPath(outline.shift(Offset(0, 3 * k)), shadow);
  final flapFill = Paint()..color = ConveyorColors.cardboard;
  final edge = Paint()
    ..color = ConveyorColors.cardboardEdge
    ..style = PaintingStyle.stroke
    ..strokeWidth = math.max(0.8, 1.2 * k)
    ..strokeJoin = StrokeJoin.round;
  for (final flap in flaps) {
    canvas.drawPath(flap, flapFill);
    canvas.drawPath(flap, edge);
  }
  final inside = Rect.fromPoints(at(14, 14), at(90, 90));
  canvas.drawRect(inside, Paint()..color = ConveyorColors.cardboardInside);
  canvas.drawRect(
    inside.deflate(k),
    Paint()
      ..color = ConveyorColors.cardboardEdge
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2 * k,
  );

  final squares = BoxSquares.of(done, total);
  const c = 5.6, g = 1.2, o = (76 - (10 * c + 9 * g)) / 2;
  final empty = Paint()..color = ConveyorColors.cardboardEdge;
  final white = Paint()..color = Colors.white;
  final faint = Paint()..color = Colors.white.withValues(alpha: 0.35);
  final radius = Radius.circular(math.max(0.5, k));
  for (var i = 0; i < squares.count; i += 1) {
    final x = 14 + o + (i % 10) * (c + g), y = 14 + o + (i ~/ 10) * (c + g);
    final cell = RRect.fromRectAndRadius(
      Rect.fromPoints(at(x, y), at(x + c, y + c)),
      radius,
    );
    canvas.drawRRect(
      cell,
      i < squares.full
          ? white
          : i == squares.full && squares.hasPart
          ? faint
          : empty,
    );
  }
}

/// The green receipt a done node keeps: a slip with a torn edge and a tick,
/// drawn into [slip] (56 wide by 64 high, scaled).
/// A closed carton seen from above: taped down the middle, the pieces in it
/// waiting to be taken.
void paintClosedBox(Canvas canvas, Rect box) {
  final r = Radius.circular(box.width * 0.08);
  canvas.drawRRect(
    RRect.fromRectAndRadius(box, r),
    Paint()..color = ConveyorColors.cardboard,
  );
  canvas.drawRRect(
    RRect.fromRectAndRadius(box, r),
    Paint()
      ..color = ConveyorColors.cardboardEdge
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1,
  );
  final seam = box.height * 0.02;
  canvas.drawRect(
    Rect.fromLTWH(box.left, box.center.dy - seam / 2, box.width, seam),
    Paint()..color = ConveyorColors.cardboardEdge,
  );
  final tape = box.width * 0.22;
  canvas.drawRect(
    Rect.fromLTWH(box.center.dx - tape / 2, box.top, tape, box.height),
    Paint()..color = ConveyorColors.tape,
  );
}

void paintReceipt(Canvas canvas, Rect slip, Color paper, Color ink) {
  final k = slip.width / 56;
  Offset at(double x, double y) => slip.topLeft + Offset(x * k, y * k);
  final path = Path()
    ..moveTo(at(4, 0).dx, at(4, 0).dy)
    ..lineTo(at(52, 0).dx, at(52, 0).dy)
    ..quadraticBezierTo(at(56, 0).dx, at(56, 0).dy, at(56, 4).dx, at(56, 4).dy)
    ..lineTo(at(56, 58).dx, at(56, 58).dy);
  const teeth = 8;
  for (var i = 0; i < teeth; i += 1) {
    final a = at(56 - 7 * (i + 0.5), 64), b = at(56 - 7.0 * (i + 1), 58);
    path
      ..lineTo(a.dx, a.dy)
      ..lineTo(b.dx, b.dy);
  }
  path
    ..lineTo(at(0, 4).dx, at(0, 4).dy)
    ..quadraticBezierTo(at(0, 0).dx, at(0, 0).dy, at(4, 0).dx, at(4, 0).dy)
    ..close();
  canvas.drawPath(
    path.shift(Offset(0, 2 * k)),
    Paint()
      ..color = Colors.black.withValues(alpha: 0.25)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, 3 * k),
  );
  canvas.drawPath(path, Paint()..color = paper);
  final pen = Paint()
    ..color = ink
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  canvas.drawPath(path, pen..strokeWidth = 2 * k);
  final tick = Path()
    ..moveTo(at(17, 27).dx, at(17, 27).dy)
    ..lineTo(at(25, 35).dx, at(25, 35).dy)
    ..lineTo(at(40, 19).dx, at(40, 19).dy);
  canvas.drawPath(tick, pen..strokeWidth = 4.5 * k);
  canvas.drawLine(
    at(15, 46),
    at(41, 46),
    Paint()
      ..color = ink.withValues(alpha: 0.5)
      ..strokeWidth = 2.5 * k
      ..strokeCap = StrokeCap.round,
  );
}

void _paintDashedRRect(
  Canvas canvas,
  RRect r,
  Paint paint,
  double dash,
  double gap,
) {
  for (final metric in (Path()..addRRect(r)).computeMetrics()) {
    var d = 0.0;
    while (d < metric.length) {
      canvas.drawPath(
        metric.extractPath(d, math.min(d + dash, metric.length)),
        paint,
      );
      d += dash + gap;
    }
  }
}

/// One station of the belt, which runs top to bottom: the rollers, the rails
/// at its sides, and on it the receipt, the open box (ringed when its time
/// is up or an option is to be picked) or an empty spot.
class ConveyorStation extends StatelessWidget {
  const ConveyorStation({
    super.key,
    required this.look,
    this.done = 0,
    this.total = 0,
    this.width = 64,
    this.height = 76,
    this.roundTop = false,
    this.roundBottom = false,
    this.crate = false,
    this.across = false,
  });

  final PipelineDotLook look;

  /// The belt runs left to right, as on an order's card (Figma Mumbai,
  /// "Mini · on the phone's order card"): [roundTop] rounds its left end,
  /// [roundBottom] its right.
  final bool across;

  /// A closed carton on the belt instead of the node's own look: pieces
  /// done at the step before, waiting to be taken (owner, 2026-12-28).
  final bool crate;

  /// Pieces done at this node, of the order's [total].
  final int done;
  final int total;
  final double width;
  final double height;
  final bool roundTop;
  final bool roundBottom;

  @override
  Widget build(BuildContext context) {
    final r = Radius.circular(width * 0.2);
    return ClipRRect(
      borderRadius: across
          ? BorderRadius.horizontal(
              left: roundTop ? r : Radius.zero,
              right: roundBottom ? r : Radius.zero,
            )
          : BorderRadius.vertical(
              top: roundTop ? r : Radius.zero,
              bottom: roundBottom ? r : Radius.zero,
            ),
      child: CustomPaint(
        size: Size(width, height),
        painter: _StationPainter(
          look: look,
          crate: crate,
          across: across,
          done: done,
          total: total,
          paper: SoftErpTheme.successBg,
          ink: SoftErpTheme.successText,
          danger: SoftErpTheme.dangerText,
          warning: SoftErpTheme.warningText,
        ),
      ),
    );
  }
}

class _StationPainter extends CustomPainter {
  const _StationPainter({
    required this.look,
    this.crate = false,
    this.across = false,
    required this.done,
    required this.total,
    required this.paper,
    required this.ink,
    required this.danger,
    required this.warning,
  });

  final PipelineDotLook look;
  final bool crate;
  final bool across;
  final int done;
  final int total;
  final Color paper;
  final Color ink;
  final Color danger;
  final Color warning;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    canvas.drawRect(Offset.zero & size, Paint()..color = ConveyorColors.belt);
    final roller = Paint()..color = ConveyorColors.roller;
    final rail = Paint()..color = ConveyorColors.rail;
    // Across the belt is its short side; the rollers lie across it and the
    // rails run along it.
    final across = this.across;
    final short = across ? h : w;
    final long = across ? w : h;
    final step = short * 0.16, thick = math.max(2.0, short * 0.035);
    for (var at = step / 2; at < long; at += step) {
      canvas.drawRect(
        across
            ? Rect.fromLTWH(at, 0, thick, h)
            : Rect.fromLTWH(0, at, w, thick),
        roller,
      );
    }
    final side = math.max(4.0, short * 0.07);
    if (across) {
      canvas.drawRect(Rect.fromLTWH(0, 0, w, side), rail);
      canvas.drawRect(Rect.fromLTWH(0, h - side, w, side), rail);
    } else {
      canvas.drawRect(Rect.fromLTWH(0, 0, side, h), rail);
      canvas.drawRect(Rect.fromLTWH(w - side, 0, side, h), rail);
    }

    final centre = Offset(w / 2, h / 2);
    final room = math.min(long, short - 2 * side) - 6;
    if (crate) {
      paintClosedBox(
        canvas,
        Rect.fromCenter(center: centre, width: room * 0.8, height: room * 0.8),
      );
      return;
    }
    switch (look) {
      case PipelineDotLook.done:
        final sw = room * 0.56, sh = sw * 64 / 56;
        paintReceipt(
          canvas,
          Rect.fromCenter(center: centre, width: sw, height: sh),
          paper,
          ink,
        );
      case PipelineDotLook.waiting:
        final s = room * 0.62;
        _paintDashedRRect(
          canvas,
          RRect.fromRectAndRadius(
            Rect.fromCenter(center: centre, width: s, height: s),
            Radius.circular(s * 0.1),
          ),
          Paint()
            ..color = ConveyorColors.rail.withValues(alpha: 0.7)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5,
          3,
          3,
        );
      case PipelineDotLook.now ||
          PipelineDotLook.timeUp ||
          PipelineDotLook.pick:
        final ringed = look != PipelineDotLook.now;
        final s = ringed ? room - 6 : room;
        if (ringed) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(center: centre, width: room, height: room),
              Radius.circular(room * 0.15),
            ),
            Paint()
              ..color = look == PipelineDotLook.timeUp ? danger : warning
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2.2,
          );
        }
        paintOpenBox(
          canvas,
          Rect.fromCenter(center: centre, width: s, height: s),
          done,
          total,
        );
    }
  }

  @override
  bool shouldRepaint(_StationPainter old) =>
      old.look != look ||
      old.crate != crate ||
      old.across != across ||
      old.done != done ||
      old.total != total ||
      old.paper != paper ||
      old.ink != ink ||
      old.danger != danger ||
      old.warning != warning;
}

/// Where the belt ends: an empty dashed spot after it, for the pieces made
/// (Figma Mumbai, "Mini · on the phone's order card").
class ConveyorEndSpot extends StatelessWidget {
  const ConveyorEndSpot({super.key, this.size = 44});

  final double size;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: _EndSpotPainter(SoftErpTheme.sectionSurface),
    );
  }
}

class _EndSpotPainter extends CustomPainter {
  const _EndSpotPainter(this.fill);

  final Color fill;

  @override
  void paint(Canvas canvas, Size size) {
    final r = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(1),
      Radius.circular(size.width * 0.2),
    );
    canvas.drawRRect(r, Paint()..color = fill);
    _paintDashedRRect(
      canvas,
      r,
      Paint()
        ..color = ConveyorColors.rail.withValues(alpha: 0.8)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
      4,
      3,
    );
  }

  @override
  bool shouldRepaint(_EndSpotPainter old) => old.fill != fill;
}

/// The open box drawn big on its bit of belt: what a node picked on the
/// manager's phone shows above its count.
class OpenBoxView extends StatelessWidget {
  const OpenBoxView({
    super.key,
    required this.done,
    required this.total,
    this.height = 220,
  });

  final int done;
  final int total;
  final double height;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: SizedBox(
        height: height,
        child: CustomPaint(
          painter: _BigBoxPainter(done: done, total: total),
        ),
      ),
    );
  }
}

class _BigBoxPainter extends CustomPainter {
  const _BigBoxPainter({required this.done, required this.total});

  final int done;
  final int total;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    canvas.drawRect(Offset.zero & size, Paint()..color = ConveyorColors.belt);
    final roller = Paint()..color = ConveyorColors.roller;
    for (var x = 10.0; x < w; x += 20) {
      canvas.drawRect(Rect.fromLTWH(x, 0, 3, h), roller);
    }
    final rail = Paint()..color = ConveyorColors.rail;
    canvas.drawRect(Rect.fromLTWH(0, 0, w, 10), rail);
    canvas.drawRect(Rect.fromLTWH(0, h - 10, w, 10), rail);
    final s = math.min(w, h - 20) - 8;
    paintOpenBox(
      canvas,
      Rect.fromCenter(center: Offset(w / 2, h / 2), width: s, height: s),
      done,
      total,
    );
  }

  @override
  bool shouldRepaint(_BigBoxPainter old) =>
      old.done != done || old.total != total;
}
