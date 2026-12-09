import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../../domain/pen_paper_baseline.dart' show SheetCutAxis;
import 'package:core_erp/core/theme/blueprint.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';

/// The sheet the Master Data was measured from, drawn in cabinet oblique and
/// dimensioned the way a shop drawing dimensions one.
///
/// Cabinet oblique rather than isometric, because of what a sheet is: a face
/// with a gauge. The face is drawn **true** — an undistorted width × length
/// rectangle — so the cut plan lands on it as a real grid whose strip
/// proportions can be judged by eye, and a transposed width and length read as
/// the wrong shape rather than as two swapped numbers. The gauge recedes at 45°
/// and half scale, which is what makes the projection cabinet rather than
/// cavalier: a receding axis drawn full length reads far too long.
///
/// The plan is animated rather than swapped, because a cut plan changing is the
/// thing being reasoned about: a strip added slides out of the plan's end and
/// grows into place, one removed shrinks back into it, and every change redraws
/// the cut lines one after another before the pieces and the offcut wash in —
/// the order the shop would score, cut and set aside. [animate] off (or the
/// platform asking for reduced motion) draws the finished state straight away.
class SheetDimensionFigure extends StatefulWidget {
  const SheetDimensionFigure({
    super.key,
    required this.widthInches,
    required this.heightInches,
    required this.thicknessMm,
    this.materialLabel = '',
    this.trimXInches = 0,
    this.trimYInches = 0,
    this.columnBands = const <SheetFigureBand>[],
    this.rowBands = const <SheetFigureBand>[],
    this.columnPlanEndInches = 0,
    this.rowPlanEndInches = 0,
    this.regionCuts = const <SheetRegionCuts>[],
    this.primaryIsColumns = true,
    this.animate = true,
  });

  final double widthInches;
  final double heightInches;
  final double thicknessMm;

  /// The cut plan as positions rather than sizes: where every score line falls,
  /// measured from the sheet's own edge, already carrying the trim offset and
  /// the blade between pieces.
  ///
  /// The drawing does not do this arithmetic. The baseline works out where the
  /// cuts land and the operator's list is printed from the same numbers, so the
  /// picture and the instruction cannot disagree.
  ///
  /// The trim at each end of the width (left and right) and of the height (top
  /// and bottom). Only one of the two is ever set — the trim has a side.
  final double trimXInches;
  final double trimYInches;
  final List<SheetFigureBand> columnBands;
  final List<SheetFigureBand> rowBands;

  /// Where each axis's plan stops. Everything from there to the far trim is
  /// offcut.
  final double columnPlanEndInches;
  final double rowPlanEndInches;

  /// Every region's own cuts, each with the stretch of sheet it belongs to.
  ///
  /// All of them, not just whichever the panel has open: the plan is the whole
  /// plan, and a strip you cut an hour ago is still cut. Each is clipped to its
  /// own region, which is what keeps them from reading as a lattice across the
  /// sheet.
  final List<SheetRegionCuts> regionCuts;

  /// Which way the sheet was sheared. Told rather than guessed: the drawing has
  /// to know which list is the sheet-wide split and which is one region's own,
  /// and inferring it from whether a plan happens to be non-empty would break
  /// the first time one was.
  final bool primaryIsColumns;

  /// What the sheet is, read off the variant's name. Carried on a leader out to
  /// the drawing's margin rather than lettered across the face, which the cut
  /// grid needs kept clear.
  final String materialLabel;

  /// Whether changes move. Off, every change lands in its final state on the
  /// frame it arrives — for a thumbnail, a print, or a test that wants the
  /// finished drawing. The platform's reduced-motion setting does the same
  /// whatever this says.
  final bool animate;

  /// How long a strip takes to slide from where it was to where it now falls.
  static const Duration slideDuration = Duration(milliseconds: 450);

  /// How long one pass of drawing the cut plan in takes, from the first score
  /// line to the offcut.
  static const Duration cutDuration = Duration(milliseconds: 900);

  @override
  State<SheetDimensionFigure> createState() => SheetDimensionFigureState();
}

/// The figure's moving parts: the strips' slide and the cut plan's draw-in.
///
/// Public only so a test can read where the drawing is mid-flight; nothing
/// else should reach in.
class SheetDimensionFigureState extends State<SheetDimensionFigure>
    with TickerProviderStateMixin {
  late final AnimationController _slide;
  late final CurvedAnimation _slideCurve;
  late final AnimationController _cut;

  late _BandListTween _columnTween;
  late _BandListTween _rowTween;

  /// Read from the platform in [didChangeDependencies], because that is where
  /// an inherited value may be read; [didUpdateWidget] then trusts it.
  bool _reduceMotion = false;
  bool _started = false;

  bool get _moves => widget.animate && !_reduceMotion;

  /// Where the column strips are drawn this frame, mid-slide included.
  @visibleForTesting
  List<SheetFigureBand> get debugColumnBands =>
      _columnTween.transform(_slideCurve.value);

  /// Where the row strips are drawn this frame, mid-slide included.
  @visibleForTesting
  List<SheetFigureBand> get debugRowBands =>
      _rowTween.transform(_slideCurve.value);

  /// How far the cut plan has been drawn in, 0 to 1.
  @visibleForTesting
  double get debugCutProgress => _cut.value;

  @override
  void initState() {
    super.initState();
    _slide = AnimationController(
      vsync: this,
      duration: SheetDimensionFigure.slideDuration,
      value: 1,
    );
    _slideCurve = CurvedAnimation(parent: _slide, curve: Curves.easeOutCubic);
    _cut = AnimationController(
      vsync: this,
      duration: SheetDimensionFigure.cutDuration,
      value: 1,
    );
    _columnTween = _BandListTween.at(
      widget.columnBands,
      widget.columnPlanEndInches,
    );
    _rowTween = _BandListTween.at(widget.rowBands, widget.rowPlanEndInches);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (!_started) {
      _started = true;
      // A plan the window opens on draws itself in once, the same way a
      // change does, so the first look already reads in cutting order.
      if (_moves) _cut.forward(from: 0);
    } else if (!_moves) {
      _settle();
    }
  }

  @override
  void didUpdateWidget(covariant SheetDimensionFigure oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget;
    final w = widget;
    final bandsMoved =
        !listEquals(old.columnBands, w.columnBands) ||
        !listEquals(old.rowBands, w.rowBands) ||
        old.columnPlanEndInches != w.columnPlanEndInches ||
        old.rowPlanEndInches != w.rowPlanEndInches;
    final planChanged =
        bandsMoved ||
        !_sameCuts(old.regionCuts, w.regionCuts) ||
        old.trimXInches != w.trimXInches ||
        old.trimYInches != w.trimYInches ||
        old.primaryIsColumns != w.primaryIsColumns;

    if (!_moves) {
      _columnTween = _BandListTween.at(w.columnBands, w.columnPlanEndInches);
      _rowTween = _BandListTween.at(w.rowBands, w.rowPlanEndInches);
      _settle();
      return;
    }

    if (bandsMoved) {
      // From wherever the strips are drawn right now, not from where the last
      // change meant them to end up: a second edit mid-slide carries on from
      // the picture on screen instead of jumping back to finish the first.
      final t = _slideCurve.value;
      _columnTween = _BandListTween(
        begin: _columnTween.transform(t),
        end: w.columnBands,
        beginPlanEnd: _columnTween.planEndAt(t),
        endPlanEnd: w.columnPlanEndInches,
      );
      _rowTween = _BandListTween(
        begin: _rowTween.transform(t),
        end: w.rowBands,
        beginPlanEnd: _rowTween.planEndAt(t),
        endPlanEnd: w.rowPlanEndInches,
      );
      _slide.forward(from: 0);
    }
    if (planChanged) _cut.forward(from: 0);
  }

  /// Whether two sets of region cuts are the same cuts. Which region is
  /// highlighted is left out on purpose: opening a strip in the panel changes
  /// what is emphasised, not what is cut, and redrawing the whole plan every
  /// time someone looks at a different strip would be motion that says nothing.
  static bool _sameCuts(List<SheetRegionCuts> a, List<SheetRegionCuts> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].fromInches != b[i].fromInches ||
          a[i].toInches != b[i].toInches ||
          !listEquals(a[i].bands, b[i].bands)) {
        return false;
      }
    }
    return true;
  }

  /// Both animations straight to their end, for when nothing should move.
  void _settle() {
    _slide.value = 1;
    _cut.value = 1;
  }

  @override
  void dispose() {
    _slideCurve.dispose();
    _slide.dispose();
    _cut.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final target = _SheetShape(
      width: w.widthInches,
      height: w.heightInches,
      thickness: w.thicknessMm,
    );

    Widget paint(_SheetShape shape) => AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[_slide, _cut]),
      builder: (context, _) {
        final t = _slideCurve.value;
        return CustomPaint(
          painter: _SheetPainter(
            shape: shape,
            hasFace: w.widthInches > 0 && w.heightInches > 0,
            materialLabel: w.materialLabel,
            trimXInches: w.trimXInches,
            trimYInches: w.trimYInches,
            columnBands: _columnTween.transform(t),
            rowBands: _rowTween.transform(t),
            columnPlanEndInches: _columnTween.planEndAt(t),
            rowPlanEndInches: _rowTween.planEndAt(t),
            regionCuts: w.regionCuts,
            primaryIsColumns: w.primaryIsColumns,
            cutProgress: _cut.value,
            textDirection: Directionality.of(context),
          ),
          child: const SizedBox.expand(),
        );
      },
    );

    if (!_moves) return paint(target);

    // The measurements travel as one value, so a change to two of them does not
    // run two tweens out of step and skew the solid mid-flight.
    return TweenAnimationBuilder<_SheetShape>(
      tween: _SheetShapeTween(end: target),
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
      builder: (context, shape, _) => paint(shape),
    );
  }
}

/// A band list in motion, paired by position.
///
/// The two lists rarely match in length — a strip was just added or taken
/// away — so the shorter is padded with collapsed bands sitting at its own
/// plan's end. A strip that is new therefore starts as nothing where the old
/// plan stopped and grows out of it; one that is gone shrinks back into where
/// the new plan stops. At either end of the run the real list is returned
/// untouched, so a settled drawing is the plan exactly, with no padding left
/// in it to draw a stray edge line.
class _BandListTween extends Tween<List<SheetFigureBand>> {
  _BandListTween({
    required List<SheetFigureBand> begin,
    required List<SheetFigureBand> end,
    required this.beginPlanEnd,
    required this.endPlanEnd,
  }) : super(begin: begin, end: end);

  /// A tween that is already where it is going.
  _BandListTween.at(List<SheetFigureBand> bands, double planEnd)
    : beginPlanEnd = planEnd,
      endPlanEnd = planEnd,
      super(begin: bands, end: bands);

  final double beginPlanEnd;
  final double endPlanEnd;

  double planEndAt(double t) {
    if (t >= 1) return endPlanEnd;
    if (t <= 0) return beginPlanEnd;
    return beginPlanEnd + (endPlanEnd - beginPlanEnd) * t;
  }

  static SheetFigureBand _collapsed(double at, SheetFigureBand like) =>
      SheetFigureBand(
        startInches: at,
        endInches: at,
        sizeInches: 0,
        count: like.count,
        colourIndex: like.colourIndex,
      );

  @override
  List<SheetFigureBand> lerp(double t) {
    final from = begin!;
    final to = end!;
    if (t >= 1 || identical(from, to)) return to;
    if (t <= 0) return from;
    double mix(double a, double b) => a + (b - a) * t;
    final length = math.max(from.length, to.length);
    return <SheetFigureBand>[
      for (var i = 0; i < length; i++)
        () {
          final b = i < to.length ? to[i] : _collapsed(endPlanEnd, from[i]);
          final a = i < from.length ? from[i] : _collapsed(beginPlanEnd, b);
          return SheetFigureBand(
            startInches: mix(a.startInches, b.startInches),
            endInches: mix(a.endInches, b.endInches),
            sizeInches: mix(a.sizeInches, b.sizeInches),
            count: b.count,
            colourIndex: b.colourIndex,
          );
        }(),
    ];
  }
}

/// One region's cuts, with the stretch of the primary axis they belong to.
@immutable
class SheetRegionCuts {
  const SheetRegionCuts({
    required this.fromInches,
    required this.toInches,
    required this.bands,
    this.highlighted = false,
  });

  final double fromInches;
  final double toInches;
  final List<SheetFigureBand> bands;

  /// Whether this is the region the panel has open. Drawn a shade stronger, so
  /// the one being edited is findable without the others disappearing.
  final bool highlighted;

  @override
  bool operator ==(Object other) =>
      other is SheetRegionCuts &&
      other.fromInches == fromInches &&
      other.toInches == toInches &&
      other.highlighted == highlighted &&
      listEquals(other.bands, bands);

  @override
  int get hashCode =>
      Object.hash(fromInches, toInches, highlighted, Object.hashAll(bands));
}

/// One band as the drawing needs it: where it sits along its axis in the inches
/// the sheet is drawn in, how many pieces, and which colour tells it apart.
@immutable
class SheetFigureBand {
  const SheetFigureBand({
    required this.startInches,
    required this.endInches,
    required this.sizeInches,
    required this.count,
    required this.colourIndex,
  });

  final double startInches;
  final double endInches;
  final double sizeInches;
  final int count;
  final int colourIndex;

  @override
  bool operator ==(Object other) =>
      other is SheetFigureBand &&
      other.startInches == startInches &&
      other.endInches == endInches &&
      other.sizeInches == sizeInches &&
      other.count == count &&
      other.colourIndex == colourIndex;

  @override
  int get hashCode =>
      Object.hash(startInches, endInches, sizeInches, count, colourIndex);
}

/// Colours that tell one band from the next, on the drawing and in the panel
/// alike: slate blue, clay, plum, sea green, iris, olive — coloured pencil on
/// a drawing, all at one lightness so no band shouts over another.
///
/// The order is the colour-blind safety, not taste: it was picked by running
/// every ordering through the data-viz palette validator (OKLab, Machado 2009
/// simulation) and keeping the one whose worst neighbour — counting the wrap
/// from the last back to the first, since bands cycle — clears the
/// normal-vision floor (ΔE 15.9) with deutan ΔE 7.6. The old saturated six
/// failed it: blue and fuchsia were ΔE 5.0 apart for a protanope. Every band
/// also has an ink boundary and a label in the panel, which the 6–8 band
/// requires. Change a hue and re-run the validator.
List<Color> get sheetBandPalette => <Color>[
  for (final hue in _sheetBandHues) SoftErpTheme.adapt(hue),
];

const List<Color> _sheetBandHues = <Color>[
  Color(0xFF4984BF),
  Color(0xFFC7734B),
  Color(0xFFA15E9C),
  Color(0xFF2A9B7C),
  Color(0xFF6863B1),
  Color(0xFF909A45),
];

/// A band's colour on the drawing itself: the palette on white paper, the
/// same hue in coloured pencil on blueprint (dark mode).
Color _drawnBandColour(int index) => Blueprint.on
    ? Blueprint.pencil(_sheetBandHues[index % _sheetBandHues.length])
    : sheetBandColour(index);

/// Waste — the offcut — in warm grey, hatched on the drawing as a drawing
/// office hatches what is not part of the job. Not a band hue and not the
/// app's warning amber: "left over" is neither a part nor a problem.
Color get sheetOffcutColour => SoftErpTheme.adapt(const Color(0xFFA39B8F));

Color sheetBandColour(int index) =>
    sheetBandPalette[index % sheetBandPalette.length];

/// The measurements as one animatable value.
@immutable
class _SheetShape {
  const _SheetShape({
    required this.width,
    required this.height,
    required this.thickness,
  });

  final double width;
  final double height;
  final double thickness;

  static _SheetShape lerp(_SheetShape a, _SheetShape b, double t) {
    return _SheetShape(
      width: a.width + (b.width - a.width) * t,
      height: a.height + (b.height - a.height) * t,
      thickness: a.thickness + (b.thickness - a.thickness) * t,
    );
  }
}

class _SheetShapeTween extends Tween<_SheetShape> {
  _SheetShapeTween({required _SheetShape end})
    : super(
        begin: const _SheetShape(width: 0, height: 0, thickness: 0),
        end: end,
      );

  @override
  _SheetShape lerp(double t) => _SheetShape.lerp(begin!, end!, t);
}

class _SheetPainter extends CustomPainter {
  _SheetPainter({
    required this.shape,
    required this.hasFace,
    required this.materialLabel,
    required this.textDirection,
    this.trimXInches = 0,
    this.trimYInches = 0,
    this.columnBands = const <SheetFigureBand>[],
    this.rowBands = const <SheetFigureBand>[],
    this.columnPlanEndInches = 0,
    this.rowPlanEndInches = 0,
    this.regionCuts = const <SheetRegionCuts>[],
    this.primaryIsColumns = true,
    this.cutProgress = 1,
  });

  /// Drawn as a blueprint (dark mode): white lines on blue, faces and bands
  /// see-through so the grid stays under them. Kept so a switch repaints.
  final bool blueprint = Blueprint.on;

  final _SheetShape shape;
  final bool hasFace;
  final String materialLabel;
  final TextDirection textDirection;
  final double trimXInches;
  final double trimYInches;
  final List<SheetFigureBand> columnBands;
  final List<SheetFigureBand> rowBands;
  final double columnPlanEndInches;
  final double rowPlanEndInches;
  final List<SheetRegionCuts> regionCuts;
  final bool primaryIsColumns;

  /// How far the cut plan has been drawn in, 0 to 1.
  ///
  /// The score lines come first, one after another along their length, over
  /// the first [_linesShare] of the run; the pieces wash in over the rest; the
  /// offcut greys in last of all, because it is what is left once everything
  /// else has been taken. At 1 the drawing is exactly the finished plan.
  final double cutProgress;

  /// The share of the run spent drawing score lines.
  static const double _linesShare = 0.7;

  /// Where in the run the offcut starts to grey in.
  static const double _offcutFrom = 0.85;

  /// The pieces' wash, 0 to 1 — nothing while the lines are still going in.
  double get _fillProgress => cutProgress >= 1
      ? 1
      : ((cutProgress - _linesShare) / (1 - _linesShare)).clamp(0.0, 1.0);

  double get _offcutProgress => cutProgress >= 1
      ? 1
      : ((cutProgress - _offcutFrom) / (1 - _offcutFrom)).clamp(0.0, 1.0);

  /// The score lines walked so far this paint, and how many there are in all.
  /// Counted in a dry pass first, because a line's turn depends on how many
  /// come after it, and drawn in the same order the finished plan is drawn so
  /// nothing is stacked differently once it settles.
  int _lineIndex = 0;
  int _lineCount = 0;
  bool _counting = false;

  /// A cut line every pixel would be a solid block of ink, so past this the
  /// drawing shows the first lines and the panel's readout carries the count.
  static const int _maxDrawnCuts = 48;

  /// The cabinet factor: the receding axis is drawn at 45° and **half** its
  /// length. Halving is the whole point of cabinet over cavalier — an oblique
  /// depth drawn full length looks longer than the object is.
  static const double _cabinet = 0.35355339059327373; // 0.5 × cos 45°

  static const double _dimOffset = 18;
  static const double _extensionGap = 4;
  static const double _extensionOver = 5;

  /// The proportions a sheet is drawn at before anything is measured: square,
  /// because a placeholder that guessed at a proportion would be inventing one.
  static const double _placeholderFace = 100;

  // Drawing-office palette: hairline ink on white, the solid told apart by
  // three values of near-white rather than by colour. Colour on a drawing means
  // material, so spending it on the object itself leaves nothing to say with.
  // On blueprint (dark mode) the same roles are one white at several
  // strengths, and the faces are thin white washes the grid shows through.
  static Color get _ink => Blueprint.on
      ? Blueprint.line
      : SoftErpTheme.adaptInk(const Color(0xFF1F2328));
  static Color get _dimLine => Blueprint.on
      ? Blueprint.white(0.85)
      : SoftErpTheme.adapt(const Color(0xFF6B7280));
  static Color get _thinLine => Blueprint.on
      ? Blueprint.white(0.6)
      : SoftErpTheme.adapt(const Color(0xFFAAB2BD));
  static Color get _ghost => Blueprint.on
      ? Blueprint.white(0.32)
      : SoftErpTheme.adapt(const Color(0xFFC8CFD8));
  static Color get _faceFront => Blueprint.on
      ? Blueprint.white(0.06)
      : SoftErpTheme.adaptFill(const Color(0xFFFCFCFD));
  static Color get _faceTopBand => Blueprint.on
      ? Blueprint.white(0.14)
      : SoftErpTheme.adaptFill(const Color(0xFFEFF1F4));
  static Color get _faceSideBand => Blueprint.on
      ? Blueprint.white(0.22)
      : SoftErpTheme.adaptFill(const Color(0xFFE2E6EB));
  static Color get _trimHatch => Blueprint.on
      ? Blueprint.white(0.4)
      : SoftErpTheme.adapt(const Color(0xFFC9C5BD));
  static Color get _offcut =>
      Blueprint.on ? Blueprint.white(0.5) : sheetOffcutColour;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 60 || size.height < 60) return;

    final width = shape.width > 0 ? shape.width : _placeholderFace;
    final height = shape.height > 0 ? shape.height : _placeholderFace;
    final gauge = _modelThickness(shape.thickness, math.max(width, height));

    // How far the receding axis carries in model units, both across and up.
    final recede = gauge * _cabinet;

    // Margins: the annotation and the gauge share the top, the height stands on
    // the left and the width underneath.
    final usable = Rect.fromLTRB(46, 46, size.width - 34, size.height - 36);
    if (usable.width < 40 || usable.height < 40) return;

    final spanX = width + recede;
    final spanY = height + recede;
    if (spanX <= 0 || spanY <= 0) return;
    final scale = math.min(usable.width / spanX, usable.height / spanY);

    final left = usable.left + (usable.width - spanX * scale) / 2;
    final top = usable.top + (usable.height - spanY * scale) / 2;

    // x runs right, y runs down, z recedes up and to the right.
    Offset at(double x, double y, double z) => Offset(
      left + (x + z * _cabinet) * scale,
      top + (y - z * _cabinet + recede) * scale,
    );

    final frontTL = at(0, 0, 0);
    final frontTR = at(width, 0, 0);
    final frontBR = at(width, height, 0);
    final frontBL = at(0, height, 0);
    final backTL = at(0, 0, gauge);
    final backTR = at(width, 0, gauge);
    final backBR = at(width, height, gauge);

    final known = hasFace;
    final edge = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9
      ..color = known ? _ink : _ghost;

    // The two receding bands first; the face is nearest, so it goes over them.
    if (gauge > 0) {
      _face(
        canvas,
        <Offset>[frontTL, frontTR, backTR, backTL],
        known
            ? _faceTopBand
            : (Blueprint.on ? Blueprint.white(0.05) : SoftErpTheme.adaptFill(const Color(0xFFF8F9FB))),
        edge,
      );
      _face(
        canvas,
        <Offset>[frontTR, backTR, backBR, frontBR],
        known
            ? _faceSideBand
            : (Blueprint.on ? Blueprint.white(0.08) : SoftErpTheme.adaptFill(const Color(0xFFF3F5F7))),
        edge,
      );
    }
    _face(
      canvas,
      <Offset>[frontTL, frontTR, frontBR, frontBL],
      known
          ? _faceFront
          : (Blueprint.on ? Blueprint.white(0.03) : SoftErpTheme.adaptFill(const Color(0xFFFDFDFE))),
      edge,
    );

    _cutLines(canvas, at, width, height, scale, known);

    // Width, underneath the true face — a plain horizontal dimension, because
    // in this projection the face's own edges are true horizontals.
    _straightDimension(
      canvas,
      from: frontBL,
      to: frontBR,
      outward: const Offset(0, 1),
      label: shape.width > 0 ? 'x  ${_fmt(shape.width)} in' : 'x  width',
      known: shape.width > 0,
      vertical: false,
    );

    // Length, standing on the left.
    _straightDimension(
      canvas,
      from: frontTL,
      to: frontBL,
      outward: const Offset(-1, 0),
      label: shape.height > 0 ? 'y  ${_fmt(shape.height)} in' : 'y  length',
      known: shape.height > 0,
      vertical: true,
    );

    // The gauge, on the receding edge at the top right. Its extension lines run
    // straight up, which leaves the dimension line parallel to the edge it
    // measures — the measurement the flat drawing had nowhere to put.
    _gaugeDimension(canvas, frontTR, backTR, size);

    // The annotation last, into the clear upper left the dimensions left it.
    _annotation(canvas, frontTL, size, known);
  }

  void _face(Canvas canvas, List<Offset> points, Color fill, Paint edge) {
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final point in points.skip(1)) {
      path.lineTo(point.dx, point.dy);
    }
    path.close();
    canvas.drawPath(path, Paint()..color = fill);
    canvas.drawPath(path, edge);
  }

  /// The cut plan on the true face: the trim boundary, each band as its own
  /// coloured region, and whatever the plan does not claim shaded as offcut.
  ///
  /// Regions rather than a line per piece. Three hundred score lines on a sheet
  /// this size do not read as three hundred pieces — they collapse into a grey
  /// smear whose dashes stack into stripes running the wrong way. So a band is
  /// drawn as the stretch of sheet it occupies, in its own colour, and the
  /// individual cuts are only drawn when there is room for them to be seen.
  void _cutLines(
    Canvas canvas,
    Offset Function(double, double, double) at,
    double width,
    double height,
    double scale,
    bool known,
  ) {
    if (!known) return;
    final trimX = trimXInches
        .clamp(0.0, math.max(0.0, width / 2 - 0.001))
        .toDouble();
    final trimY = trimYInches
        .clamp(0.0, math.max(0.0, height / 2 - 0.001))
        .toDouble();
    final usableRight = width - trimX;
    final usableBottom = height - trimY;

    // The trim, hatched off — on the two sides it was taken from, not all
    // four. The operator will not cut into it, so it is not part of the plan
    // and must not read as material the plan could have used.
    if (trimX > 0 || trimY > 0) {
      void trim(double x0, double y0, double x1, double y1) =>
          _hatchQuad(canvas, at, x0, y0, x1, y1, _trimHatch, gap: 4, width: 0.8);
      if (trimY > 0) {
        trim(0, 0, width, trimY);
        trim(0, usableBottom, width, height);
      }
      if (trimX > 0) {
        trim(0, trimY, trimX, usableBottom);
        trim(usableRight, trimY, width, usableBottom);
      }

      final boundary = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.7
        ..color = _thinLine;
      _dashedRect(
        canvas,
        at,
        trimX,
        trimY,
        usableRight,
        usableBottom,
        boundary,
      );
    }

    if (columnBands.isEmpty && rowBands.isEmpty) return;

    if (cutProgress < 1) {
      // The dry pass: walk the plan without touching the canvas, to learn how
      // many score lines there are before handing each one its turn.
      _counting = true;
      _lineIndex = 0;
      _planBands(canvas, at, scale, trimX, trimY, usableRight, usableBottom);
      _lineCount = _lineIndex;
      _counting = false;
    }
    _lineIndex = 0;

    // Each axis leaves its own offcut beyond where its plan stops.
    final takenX = columnBands.isEmpty ? usableRight : columnPlanEndInches;
    final takenY = rowBands.isEmpty ? usableBottom : rowPlanEndInches;
    final offcut = _offcutProgress;
    if (offcut > 0) {
      final hatch = _offcut.withValues(alpha: _offcut.a * offcut);
      final outline = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8
        ..color = _ink.withValues(alpha: 0.45 * offcut);
      void waste(double x0, double y0, double x1, double y1) {
        _hatchQuad(canvas, at, x0, y0, x1, y1, hatch, gap: 6, width: 1.1);
        _quad(canvas, at, x0, y0, x1, y1, outline);
      }

      if (takenX < usableRight - 0.0001) {
        waste(takenX, trimY, usableRight, usableBottom);
      }
      if (takenY < usableBottom - 0.0001) {
        waste(trimX, takenY, takenX, usableBottom);
      }
    }

    _planBands(canvas, at, scale, trimX, trimY, usableRight, usableBottom);
  }

  /// Every band of the plan, in drawing order: the sheet-wide split, then each
  /// region's own cuts.
  void _planBands(
    Canvas canvas,
    Offset Function(double, double, double) at,
    double scale,
    double trimX,
    double trimY,
    double usableRight,
    double usableBottom,
  ) {
    // The shear first: it runs the full sheet.
    for (final band in columnBands) {
      _band(
        canvas,
        at,
        band,
        scale,
        acrossFrom: trimY,
        acrossTo: usableBottom,
        vertical: true,
      );
    }
    for (final band in rowBands) {
      _band(
        canvas,
        at,
        band,
        scale,
        acrossFrom: trimX,
        acrossTo: usableRight,
        vertical: false,
      );
    }

    // Then every region's own cuts, each confined to the region it belongs to.
    for (final region in regionCuts) {
      for (final band in region.bands) {
        _band(
          canvas,
          at,
          band,
          scale,
          acrossFrom: region.fromInches,
          acrossTo: region.toInches,
          vertical: !primaryIsColumns,
          emphasis: region.highlighted ? 1.0 : 0.6,
          nested: true,
        );
      }
    }
  }

  /// One band: a solid tint of its colour, one ink hairline where it meets the
  /// next, and its own cuts — dashed in a darker shade of it — drawn only if
  /// they would be legible.
  ///
  /// The tint is solid, not see-through: a strip re-cut inside a band is laid
  /// over it, and two washes stacked mixed into mud. The boundary is ink, not
  /// the band's own colour: a strip of five bands drew five bright lines.
  void _band(
    Canvas canvas,
    Offset Function(double, double, double) at,
    SheetFigureBand band,
    double scale, {
    required double acrossFrom,
    required double acrossTo,
    required bool vertical,
    double emphasis = 1.0,
    bool nested = false,
  }) {
    if (acrossTo <= acrossFrom) return;
    final colour = _drawnBandColour(band.colourIndex);
    final fillProgress = _fillProgress;
    if (!_counting && fillProgress > 0) {
      // A nested strip a step stronger than the band it is cut from, so it
      // reads as on top of it; a dimmed region a step weaker.
      final strength = (nested ? 0.30 : 0.22) * (0.7 + 0.3 * emphasis);
      if (!blueprint) {
        final tint = Color.lerp(SoftErpTheme.cardSurface, colour, strength)!;
        final fill = Paint()..color = tint.withValues(alpha: fillProgress);
        _bandFill(canvas, at, band, acrossFrom, acrossTo, vertical, fill);
      } else {
        // Blueprint: a colour washed over blue mixes to grey (clay over blue
        // reads as slate), so the wash is white — neighbours a step apart —
        // and the band's own hue is a solid tab along its leading edge and
        // its cut lines, which is what the panel's legend matches.
        final wash = (band.colourIndex.isEven ? 0.09 : 0.17) *
            (nested ? 1.4 : 1.0) *
            (0.7 + 0.3 * emphasis);
        final fill = Paint()
          ..color = Blueprint.white(wash * fillProgress);
        _bandFill(canvas, at, band, acrossFrom, acrossTo, vertical, fill);
        final tab = Paint()
          ..color = colour.withValues(alpha: fillProgress * emphasis)
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.butt;
        final from = vertical
            ? at(band.startInches, acrossFrom, 0)
            : at(acrossFrom, band.startInches, 0);
        final to = vertical
            ? at(band.endInches, acrossFrom, 0)
            : at(acrossFrom, band.endInches, 0);
        // Inside the band, off the sheet's edge line.
        final inward = vertical ? const Offset(0, 3) : const Offset(3, 0);
        canvas.drawLine(from + inward, to + inward, tab);
      }
    }

    // Where this band ends and the next begins: always drawn, because it is the
    // boundary between one part and a different part.
    final edge = Paint()
      ..strokeWidth = 0.9
      ..color = _ink.withValues(alpha: 0.8 * emphasis);
    for (final offset in <double>[band.startInches, band.endInches]) {
      final a = vertical
          ? at(offset, acrossFrom, 0)
          : at(acrossFrom, offset, 0);
      final b = vertical ? at(offset, acrossTo, 0) : at(acrossTo, offset, 0);
      _scoreLine(canvas, a, b, edge, dashed: false);
    }

    // The pieces inside it, only while they are far enough apart to be counted
    // by eye. Below that the wash already says where the band is, and drawing
    // the cuts would only turn it into a texture.
    final pitchPx = band.sizeInches * scale;
    if (pitchPx < 6 || band.count < 2) return;
    final dash = Paint()
      ..strokeWidth = 0.8
      ..color = Color.lerp(colour, _ink, 0.35)!.withValues(alpha: 0.8 * emphasis);
    for (var i = 1; i < band.count; i++) {
      final offset = band.startInches + band.sizeInches * i;
      if (offset >= band.endInches - 0.0001) break;
      final a = vertical
          ? at(offset, acrossFrom, 0)
          : at(acrossFrom, offset, 0);
      final b = vertical ? at(offset, acrossTo, 0) : at(acrossTo, offset, 0);
      _scoreLine(canvas, a, b, dash, dashed: true);
    }
  }

  /// One score line, drawn as far along its length as its turn has reached.
  ///
  /// The lines take turns in plan order across the first part of the run, so
  /// the plan reads in the order it would be cut rather than all at once. A
  /// line whose turn is over is drawn whole, to the exact end point the
  /// finished drawing uses.
  void _scoreLine(
    Canvas canvas,
    Offset a,
    Offset b,
    Paint paint, {
    required bool dashed,
  }) {
    final index = _lineIndex++;
    if (_counting) return;
    var to = b;
    if (cutProgress < 1 && _lineCount > 0) {
      final phase = (cutProgress / _linesShare).clamp(0.0, 1.0) * _lineCount;
      final local = (phase - index).clamp(0.0, 1.0);
      if (local <= 0) return;
      if (local < 1) to = Offset.lerp(a, b, local)!;
    }
    if (dashed) {
      _dashedLine(canvas, a, to, paint);
    } else {
      canvas.drawLine(a, to, paint);
    }
  }

  void _bandFill(
    Canvas canvas,
    Offset Function(double, double, double) at,
    SheetFigureBand band,
    double acrossFrom,
    double acrossTo,
    bool vertical,
    Paint fill,
  ) {
    if (vertical) {
      _quad(
        canvas,
        at,
        band.startInches,
        acrossFrom,
        band.endInches,
        acrossTo,
        fill,
      );
    } else {
      _quad(
        canvas,
        at,
        acrossFrom,
        band.startInches,
        acrossTo,
        band.endInches,
        fill,
      );
    }
  }

  void _quad(
    Canvas canvas,
    Offset Function(double, double, double) at,
    double x0,
    double y0,
    double x1,
    double y1,
    Paint paint,
  ) {
    if (x1 <= x0 || y1 <= y0) return;
    final path = Path()
      ..moveTo(at(x0, y0, 0).dx, at(x0, y0, 0).dy)
      ..lineTo(at(x1, y0, 0).dx, at(x1, y0, 0).dy)
      ..lineTo(at(x1, y1, 0).dx, at(x1, y1, 0).dy)
      ..lineTo(at(x0, y1, 0).dx, at(x0, y1, 0).dy)
      ..close();
    canvas.drawPath(path, paint);
  }

  /// [x0,y0]–[x1,y1] hatched at 45°, [gap] pixels apart on screen whatever
  /// the drawing's scale — the drawing-office sign for "not part of the job".
  void _hatchQuad(
    Canvas canvas,
    Offset Function(double, double, double) at,
    double x0,
    double y0,
    double x1,
    double y1,
    Color colour, {
    required double gap,
    required double width,
  }) {
    if (x1 <= x0 || y1 <= y0 || colour.a == 0) return;
    final path = Path()
      ..moveTo(at(x0, y0, 0).dx, at(x0, y0, 0).dy)
      ..lineTo(at(x1, y0, 0).dx, at(x1, y0, 0).dy)
      ..lineTo(at(x1, y1, 0).dx, at(x1, y1, 0).dy)
      ..lineTo(at(x0, y1, 0).dx, at(x0, y1, 0).dy)
      ..close();
    final bounds = path.getBounds();
    final line = Paint()
      ..color = colour
      ..strokeWidth = width;
    canvas.save();
    canvas.clipPath(path);
    // Lines x − y = c, stepping c across the box's whole diagonal span.
    for (var c = bounds.left - bounds.height; c <= bounds.right; c += gap) {
      canvas.drawLine(
        Offset(c, bounds.bottom),
        Offset(c + bounds.height, bounds.top),
        line,
      );
    }
    canvas.restore();
  }

  void _dashedRect(
    Canvas canvas,
    Offset Function(double, double, double) at,
    double x0,
    double y0,
    double x1,
    double y1,
    Paint paint,
  ) {
    final a = at(x0, y0, 0);
    final b = at(x1, y0, 0);
    final c = at(x1, y1, 0);
    final d = at(x0, y1, 0);
    _dashedLine(canvas, a, b, paint);
    _dashedLine(canvas, b, c, paint);
    _dashedLine(canvas, c, d, paint);
    _dashedLine(canvas, d, a, paint);
  }

  void _dashedLine(Canvas canvas, Offset a, Offset b, Paint paint) {
    const dash = 5.0;
    const gap = 3.5;
    final total = (b - a).distance;
    if (total <= 0) return;
    final unit = (b - a) / total;
    var travelled = 0.0;
    while (travelled < total) {
      final end = math.min(travelled + dash, total);
      canvas.drawLine(a + unit * travelled, a + unit * end, paint);
      travelled = end + gap;
    }
  }

  /// The part marking, on a leader out to the clear upper left: a dot on the
  /// face it names, a diagonal out, a horizontal shoulder, then the text.
  void _annotation(Canvas canvas, Offset frontTL, Size size, bool known) {
    final label = materialLabel.trim();
    if (label.isEmpty || size.width < 190) return;

    final dot = frontTL + const Offset(26, 20);
    final elbow = Offset(frontTL.dx - 12, frontTL.dy - 16);
    final shoulder = Offset(math.max(6, elbow.dx - 26), elbow.dy);

    final leader = Paint()
      ..strokeWidth = 0.7
      ..color = known ? _dimLine : _thinLine;
    canvas.drawLine(dot, elbow, leader);
    canvas.drawLine(elbow, shoulder, leader);
    canvas.drawCircle(dot, 2.2, Paint()..color = known ? _ink : _thinLine);

    _text(
      canvas,
      label.toUpperCase(),
      shoulder + const Offset(0, -12),
      align: _Align.left,
      size: 8.5,
      weight: FontWeight.w700,
      color: known ? _dimLine : _thinLine,
      letterSpacing: 0.9,
    );
  }

  /// A dimension on one of the face's true edges: extension lines off each end,
  /// an arrowed dimension line between them, and the measurement floating just
  /// clear of it. No knock-out behind the number and no heavy strokes — on a
  /// drawing the dimension is a hairline annotation sitting off the part.
  void _straightDimension(
    Canvas canvas, {
    required Offset from,
    required Offset to,
    required Offset outward,
    required String label,
    required bool known,
    required bool vertical,
  }) {
    final extension = Paint()
      ..strokeWidth = 0.6
      ..color = known ? _thinLine : _ghost;
    final line = Paint()
      ..strokeWidth = 0.7
      ..color = known ? _dimLine : _ghost;

    final gap = outward * _extensionGap;
    final over = outward * (_dimOffset + _extensionOver);
    canvas.drawLine(from + gap, from + over, extension);
    canvas.drawLine(to + gap, to + over, extension);

    final a = from + outward * _dimOffset;
    final b = to + outward * _dimOffset;
    canvas.drawLine(a, b, line);

    final along = b - a;
    final length = along.distance;
    if (length < 1) return;
    final unit = along / length;
    if (length > 24) {
      _arrow(canvas, a, unit, line.color);
      _arrow(canvas, b, -unit, line.color);
    } else {
      // Too short to hold its own arrows, so they go outside pointing in.
      _arrow(canvas, a, -unit, line.color);
      _arrow(canvas, b, unit, line.color);
    }

    final mid = Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2);
    canvas.save();
    canvas.translate(mid.dx, mid.dy);
    if (vertical) {
      // Turned to read up the line, as a height is dimensioned on a drawing.
      canvas.rotate(-math.pi / 2);
      _text(
        canvas,
        label,
        const Offset(0, -8),
        align: _Align.centre,
        size: 9.5,
        weight: FontWeight.w700,
        color: known ? _ink : _thinLine,
      );
    } else {
      _text(
        canvas,
        label,
        const Offset(0, 8),
        align: _Align.centre,
        size: 9.5,
        weight: FontWeight.w700,
        color: known ? _ink : _thinLine,
      );
    }
    canvas.restore();
  }

  /// The gauge, dimensioned along the receding edge at the top right. Extension
  /// lines run straight up from each end, which leaves the dimension line
  /// parallel to the edge it measures. It is always the shortest measurement on
  /// the drawing, so the arrows sit outside pointing in.
  void _gaugeDimension(Canvas canvas, Offset front, Offset back, Size size) {
    final known = shape.thickness > 0;
    final extension = Paint()
      ..strokeWidth = 0.6
      ..color = known ? _thinLine : _ghost;
    final line = Paint()
      ..strokeWidth = 0.7
      ..color = known ? _dimLine : _ghost;

    const rise = 16.0;
    final a = front + const Offset(0, -rise);
    final b = back + const Offset(0, -rise);
    final span = (b - a).distance;

    if (span < 2) {
      // No gauge recorded, so there is no edge to dimension. A witness line up
      // from the corner still says where the measurement belongs, which is what
      // makes the placeholder read as missing rather than as floating text.
      canvas.drawLine(
        front + const Offset(0, -4),
        front + const Offset(0, -rise - 5),
        extension,
      );
    } else {
      canvas.drawLine(
        front + const Offset(0, -4),
        a + const Offset(0, -5),
        extension,
      );
      canvas.drawLine(
        back + const Offset(0, -4),
        b + const Offset(0, -5),
        extension,
      );
      canvas.drawLine(a, b, line);
      final unit = (b - a) / span;
      if (span > 22) {
        _arrow(canvas, a, unit, line.color);
        _arrow(canvas, b, -unit, line.color);
      } else {
        _arrow(canvas, a, -unit, line.color);
        _arrow(canvas, b, unit, line.color);
      }
    }

    // Centred over the dimension line rather than trailing off its right end:
    // on a wide sheet that corner is already against the margin, and the
    // measurement is the one thing on the drawing that must not be clipped.
    final label = known ? 'z  ${_fmt(shape.thickness)} mm' : 'z  thickness';
    final mid = span < 2
        ? front + const Offset(0, -rise)
        : Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2);
    final labelWidth = _measure(label, 9.5, FontWeight.w700);
    final cx = mid.dx
        .clamp(
          labelWidth / 2 + 4,
          math.max(labelWidth / 2 + 4, size.width - labelWidth / 2 - 4),
        )
        .toDouble();
    _text(
      canvas,
      label,
      Offset(cx, mid.dy - 14),
      align: _Align.centre,
      size: 9.5,
      weight: FontWeight.w700,
      color: known ? _ink : _thinLine,
    );
    if (known) {
      // Said plainly, in the drawing's own abbreviation: a 1 mm skin drawn true
      // against a 48 in face would be a hairline, so the gauge is exaggerated.
      // That is ordinary practice for thin material; letting the reader think
      // it is to scale would not be.
      _text(
        canvas,
        'n.t.s.',
        Offset(cx, mid.dy - 5),
        align: _Align.centre,
        size: 7.5,
        weight: FontWeight.w600,
        color: _thinLine,
      );
    }
  }

  double _measure(String value, double size, FontWeight weight) {
    final painter = TextPainter(
      text: TextSpan(
        text: value,
        style: TextStyle(fontSize: size, fontWeight: weight),
      ),
      textDirection: textDirection,
    )..layout();
    return painter.width;
  }

  /// Depth the gauge is drawn at, in the same units as the face.
  ///
  /// Not to scale, and cannot be: a 1 mm sheet is a thousandth of a 48 in face
  /// and would vanish into the edge line. Compressed through a square root so
  /// the drawing stays monotonic — 4 mm still reads thicker than 1 mm, and
  /// visibly so — while a 12 mm plate does not swallow the solid.
  static double _modelThickness(double thicknessMm, double face) {
    if (thicknessMm <= 0) return 0;
    final compressed = math.sqrt(thicknessMm.clamp(0.05, 40.0));
    return (face * 0.038 * compressed).clamp(face * 0.016, face * 0.34);
  }

  void _arrow(Canvas canvas, Offset tip, Offset direction, Color colour) {
    const length = 5.5;
    const spread = 1.7;
    final base = tip + direction * length;
    final normal = Offset(-direction.dy, direction.dx) * spread;
    final path = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo(base.dx + normal.dx, base.dy + normal.dy)
      ..lineTo(base.dx - normal.dx, base.dy - normal.dy)
      ..close();
    canvas.drawPath(path, Paint()..color = colour);
  }

  void _text(
    Canvas canvas,
    String value,
    Offset at, {
    required _Align align,
    required double size,
    required FontWeight weight,
    required Color color,
    double letterSpacing = 0,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: value,
        style: TextStyle(
          fontSize: size,
          fontWeight: weight,
          color: color,
          letterSpacing: letterSpacing,
        ),
      ),
      textDirection: textDirection,
    )..layout();
    final origin = switch (align) {
      _Align.centre => at - Offset(painter.width / 2, painter.height / 2),
      _Align.left => at,
    };
    painter.paint(canvas, origin);
  }

  /// Trims what a typed decimal leaves behind: 12 rather than 12.0, 12.5 whole.
  static String _fmt(double value) {
    if (value == value.roundToDouble()) return value.toStringAsFixed(0);
    return value
        .toStringAsFixed(2)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  @override
  bool shouldRepaint(_SheetPainter old) =>
      old.shape.width != shape.width ||
      old.shape.height != shape.height ||
      old.shape.thickness != shape.thickness ||
      old.trimXInches != trimXInches ||
      old.trimYInches != trimYInches ||
      old.columnPlanEndInches != columnPlanEndInches ||
      old.rowPlanEndInches != rowPlanEndInches ||
      !listEquals(old.regionCuts, regionCuts) ||
      old.primaryIsColumns != primaryIsColumns ||
      !listEquals(old.columnBands, columnBands) ||
      !listEquals(old.rowBands, rowBands) ||
      old.hasFace != hasFace ||
      old.materialLabel != materialLabel ||
      old.blueprint != blueprint ||
      old.cutProgress != cutProgress;
}

enum _Align { left, centre }
