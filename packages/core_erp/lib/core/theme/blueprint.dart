import 'package:flutter/material.dart';

import 'soft_erp_theme.dart';

/// A drafting-office blueprint for technical drawings in dark mode: white
/// lines on Prussian blue over a fine grid (owner, 2026-12-09: "in dark mode,
/// can we have this blue thing?" — the raw material planning drawings).
///
/// Light mode keeps ink on white paper, unchanged; everything here answers
/// for the light look when [on] is false, so a caller reads one value either
/// way.
abstract final class Blueprint {
  /// Blueprint is the dark-mode look of a drawing.
  static bool get on => SoftErpTheme.isDark;

  /// The paper: lighter where the light falls, deeper at the edges.
  static const Color paper = Color(0xFF1F62AE);
  static const Color paperEdge = Color(0xFF164C8C);

  /// Every line, figure and word on it.
  static const Color line = Color(0xFFFFFFFF);

  /// [line] at [alpha]: a drawing on blueprint is one white at several
  /// strengths, not several greys.
  static Color white(double alpha) => line.withValues(alpha: alpha);

  /// A grid square, in logical pixels, and a heavier line every [majorEvery].
  static const double cell = 10;
  static const int majorEvery = 5;

  /// A band's pencil colour lifted toward white, so each band keeps its own
  /// hue (the panel's legend matches it) and still reads on the blue. For
  /// solid marks only: washed over blue, any warm hue turns grey.
  static Color pencil(Color hue) => Color.lerp(hue, line, 0.45)!;

  /// The panel a drawing sits in. Light: [light], as before.
  static BoxDecoration panel(BoxDecoration light) {
    if (!on) return light;
    return BoxDecoration(
      gradient: const RadialGradient(
        radius: 1.15,
        colors: <Color>[paper, paperEdge],
      ),
      borderRadius: light.borderRadius,
      border: Border.all(color: white(0.38), width: 1.2),
    );
  }

  /// Words on the panel, outside the drawing (its heading, its summary).
  static Color text(Color light) => on ? white(0.86) : light;

  /// The grid and the drawing frame, painted under [child] on blueprint.
  /// Light: [child] alone.
  static Widget grid({required Widget child}) {
    if (!on) return child;
    return CustomPaint(painter: const _GridPainter(), child: child);
  }

  /// A drawing's panel: [light] around [child], inset by [padding] — on
  /// blueprint, blue paper with the grid reaching its edge (the padding goes
  /// inside the grid, not around it).
  static Widget sheet({
    required BoxDecoration light,
    required EdgeInsetsGeometry padding,
    required Widget child,
  }) {
    final decoration = panel(light);
    // As a Container would: its border's width inside the padding, so the
    // light panel lays out exactly as it did.
    final inset = Padding(
      padding: padding.add(decoration.padding),
      child: child,
    );
    if (!on) return DecoratedBox(decoration: light, child: inset);
    return DecoratedBox(
      decoration: decoration,
      child: ClipRRect(
        borderRadius: light.borderRadius ?? BorderRadius.zero,
        child: grid(child: inset),
      ),
    );
  }
}

class _GridPainter extends CustomPainter {
  const _GridPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final minor = Paint()
      ..color = Blueprint.white(0.07)
      ..strokeWidth = 0.6;
    final major = Paint()
      ..color = Blueprint.white(0.16)
      ..strokeWidth = 0.8;
    var i = 0;
    for (var x = 0.0; x <= size.width; x += Blueprint.cell, i++) {
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, size.height),
        i % Blueprint.majorEvery == 0 ? major : minor,
      );
    }
    i = 0;
    for (var y = 0.0; y <= size.height; y += Blueprint.cell, i++) {
      canvas.drawLine(
        Offset(0, y),
        Offset(size.width, y),
        i % Blueprint.majorEvery == 0 ? major : minor,
      );
    }
    // The drawing frame a sheet of blueprint carries, inside its edge.
    canvas.drawRect(
      (Offset.zero & size).deflate(5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = Blueprint.white(0.55),
    );
  }

  @override
  bool shouldRepaint(_GridPainter oldDelegate) => false;
}
