import 'dart:math' as math;

import 'package:core_erp/core/widgets/erp_form_dialog.dart';
import 'package:flutter/material.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';

/// The machine form as a sheet of paper in a folder (owner, 2026-11-30).
///
/// The folder has two parts: the back, with the tab cut out of its top (XL),
/// and the smaller front that wraps the papers (L).
///
///   open   the folder grows out of [origin] (the Add Machine button), then
///          L flips down and the paper — the form — is there
///   close  L flips up, and the folder shrinks back onto [origin]
///
/// Closing is the opening run backwards, so one animation says both. With
/// animations turned off in the system it simply appears.
Future<T?> showMachineFolder<T>(
  BuildContext context, {
  required Widget child,
  Rect? origin,
  double maxWidth = 1380,
  double maxHeight = 900,
}) {
  return Navigator.of(context, rootNavigator: true).push<T>(
    _FolderRoute<T>(
      origin: origin,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      still: MediaQuery.maybeOf(context)?.disableAnimations ?? false,
      child: SubmitFormShortcuts(child: child),
    ),
  );
}

/// What sits in the folder's tab — its title and buttons — set by the form
/// inside it (owner, 2026-11-30: "shift machine title, drag icon, close icon
/// in that lil cutout"). The form calls [show] once and [refresh] whenever
/// what it shows there changes.
class MachineFolderTab extends ChangeNotifier {
  WidgetBuilder? _builder;

  void show(WidgetBuilder builder) {
    _builder = builder;
    notifyListeners();
  }

  void refresh() => notifyListeners();

  /// The folder this form is in, or null when it is not in one (the narrow
  /// sheet, or embedded) and draws its own header.
  static MachineFolderTab? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_TabScope>()?.tab;
}

class _TabScope extends InheritedWidget {
  const _TabScope({required this.tab, required super.child});

  final MachineFolderTab tab;

  @override
  bool updateShouldNotify(_TabScope oldWidget) => false;
}

class _FolderRoute<T> extends PopupRoute<T> {
  _FolderRoute({
    required this.child,
    required this.origin,
    required this.maxWidth,
    required this.maxHeight,
    required this.still,
  });

  final Widget child;
  final Rect? origin;
  final double maxWidth;
  final double maxHeight;
  final bool still;

  @override
  Color? get barrierColor => Colors.black54;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Close';

  @override
  Duration get transitionDuration =>
      still ? Duration.zero : const Duration(milliseconds: 980);

  @override
  Duration get reverseTransitionDuration =>
      still ? Duration.zero : const Duration(milliseconds: 560);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return _Folder(
      animation: animation,
      origin: origin,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      child: child,
    );
  }
}

/// Folder colours, back and front, from the owner's picture.
Color get _back => SoftErpTheme.adapt(const Color(0xFFE9A236));
Color get _backDeep => SoftErpTheme.adapt(const Color(0xFFDD9428));
Color get _front => SoftErpTheme.adapt(const Color(0xFFF6B93F));
Color get _frontLight => SoftErpTheme.adapt(const Color(0xFFFBC85A));

class _Folder extends StatefulWidget {
  const _Folder({
    required this.animation,
    required this.origin,
    required this.maxWidth,
    required this.maxHeight,
    required this.child,
  });

  final Animation<double> animation;
  final Rect? origin;
  final double maxWidth;
  final double maxHeight;
  final Widget child;

  @override
  State<_Folder> createState() => _FolderState();
}

class _FolderState extends State<_Folder> {
  /// On the folder at rest, outside its own transform: where it ends up.
  final GlobalKey _restKey = GlobalKey(debugLabel: 'machine-folder-rest');

  final MachineFolderTab _tabSlot = MachineFolderTab();

  @override
  void dispose() {
    _tabSlot.dispose();
    super.dispose();
  }

  /// The tab's height above the papers — room for a title and two buttons —
  /// and the back showing round them.
  static const double _tab = 44;
  static const double _rim = 8;

  /// How much of the open front hangs below the folder.
  static const double _flap = 34;

  late final Animation<double> _grow = CurvedAnimation(
    parent: widget.animation,
    curve: const Interval(0, 0.5, curve: Curves.easeOutCubic),
    reverseCurve: const Interval(0, 0.5, curve: Curves.easeInCubic),
  );
  late final Animation<double> _flip = CurvedAnimation(
    parent: widget.animation,
    // Let go, it falls: slow off the top, faster as it comes down, then a
    // small swing as it settles (owner, 2026-11-30: "let it flow down").
    // Closing, it is lifted back smoothly.
    curve: const Interval(0.36, 1, curve: _FallCurve()),
    reverseCurve: const Interval(0.36, 1, curve: Curves.easeInOutCubic),
  );

  Rect? get _rest {
    final box = _restKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// The folder drawn at [from] instead of where it rests, [grow] of the way.
  Matrix4 _growMatrix(double grow) {
    final rest = _rest;
    if (rest == null || grow >= 1) return Matrix4.identity();
    final from =
        widget.origin ??
        Rect.fromCenter(center: rest.center, width: 120, height: 96);
    final now = Rect.lerp(from, rest, grow)!;
    return Matrix4.identity()
      ..translateByDouble(now.left - rest.left, now.top - rest.top, 0, 1)
      ..scaleByDouble(now.width / rest.width, now.height / rest.height, 1, 1);
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: math.min(widget.maxWidth, screen.width - 32),
            // Room kept under the folder for its open front.
            maxHeight: math.min(widget.maxHeight, screen.height - 24 - _flap),
          ),
          child: AnimatedBuilder(
            animation: widget.animation,
            builder: (context, _) {
              final grow = _grow.value;
              final flip = _flip.value;
              return Opacity(
                // Unmeasured on its first frame, so not shown on it.
                opacity: _rest == null && widget.animation.value < 1
                    ? 0
                    : (grow * 4).clamp(0.0, 1.0),
                child: Transform(
                  key: _restKey,
                  transform: _growMatrix(grow),
                  child: Stack(
                    children: [
                      // XL: the back, its tab cut out of the top.
                      const Positioned.fill(
                        child: CustomPaint(painter: _BackPainter(tab: _tab)),
                      ),
                      // The paper: the form. It sizes the folder.
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          _rim,
                          _tab + _rim,
                          _rim,
                          _rim,
                        ),
                        child: _TabScope(
                          tab: _tabSlot,
                          child: _Paper(child: widget.child),
                        ),
                      ),
                      // In the tab: the title, and the form's buttons.
                      Positioned(
                        left: 0,
                        top: 0,
                        width: _BackPainter.tabWidth - 6,
                        height: _tab,
                        // A Material under the title: without one, text on a
                        // route draws with the debug yellow underline.
                        child: Material(
                          type: MaterialType.transparency,
                          child: ListenableBuilder(
                            listenable: _tabSlot,
                            builder: (context, _) =>
                                _tabSlot._builder?.call(context) ??
                                const SizedBox.shrink(),
                          ),
                        ),
                      ),
                      // L: the front, a plain rectangle the whole way
                      // (owner, 2026-11-30: "a flowing rectangle", not a
                      // tilted one). Its top edge flows down the form,
                      // uncovering it, and it comes to rest as a strip
                      // hanging below the folder.
                      Positioned.fill(
                        top: _tab + 2,
                        child: IgnorePointer(
                          child: LayoutBuilder(
                            builder: (context, box) {
                              final height = box.maxHeight;
                              final top = flip * height;
                              return Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  Positioned(
                                    left: 0,
                                    right: 0,
                                    top: top,
                                    height: math.max(
                                      0,
                                      height - top + flip * _flap,
                                    ),
                                    child: const _Front(),
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// The back of the folder: a rounded card with a tab on its top-left.
class _BackPainter extends CustomPainter {
  const _BackPainter({required this.tab});

  final double tab;

  /// The tab's width: its title and two buttons.
  static const double tabWidth = 300;

  @override
  void paint(Canvas canvas, Size size) {
    const r = 18.0;
    final tabWidth = math.min(_BackPainter.tabWidth, size.width * 0.6);
    final path = Path()
      ..moveTo(0, r)
      ..quadraticBezierTo(0, 0, r, 0)
      ..lineTo(tabWidth - 14, 0)
      // The cutout: the tab slopes down to the body's top edge.
      ..cubicTo(tabWidth, 0, tabWidth + 4, tab, tabWidth + 26, tab)
      ..lineTo(size.width - r, tab)
      ..quadraticBezierTo(size.width, tab, size.width, tab + r)
      ..lineTo(size.width, size.height - r)
      ..quadraticBezierTo(size.width, size.height, size.width - r, size.height)
      ..lineTo(r, size.height)
      ..quadraticBezierTo(0, size.height, 0, size.height - r)
      ..close();
    canvas.drawShadow(path, const Color(0x66000000), 18, false);
    canvas.drawPath(
      path,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [_back, _backDeep],
        ).createShader(Offset.zero & size),
    );
  }

  @override
  bool shouldRepaint(_BackPainter oldDelegate) => oldDelegate.tab != tab;
}

/// The front of the folder: plain, a lighter edge along its top.
class _Front extends StatelessWidget {
  const _Front();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [_frontLight, _front],
          stops: [0, 0.08],
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x33000000),
            blurRadius: 10,
            offset: Offset(0, -2),
          ),
        ],
      ),
    );
  }
}

/// The form as paper: a cream cast and a faint grain over it, which take no
/// clicks.
class _Paper extends StatelessWidget {
  const _Paper({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Stack(
        children: [
          child,
          const Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  key: ValueKey<String>('machine-folder-paper'),
                  painter: _GrainPainter(),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GrainPainter extends CustomPainter {
  const _GrainPainter();

  @override
  void paint(Canvas canvas, Size size) {
    // White turns cream; ink stays ink.
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..color = SoftErpTheme.adapt(const Color(0xFFFFF8E8))
        ..blendMode = BlendMode.multiply,
    );
    // Fibres: the same every time, so the paper does not shimmer.
    final random = math.Random(7);
    final fibre = Paint()
      ..color = const Color(0x0A6B4E16)
      ..strokeWidth = 1;
    final count = (size.width * size.height / 900).clamp(200, 1600).toInt();
    for (var i = 0; i < count; i += 1) {
      final at = Offset(
        random.nextDouble() * size.width,
        random.nextDouble() * size.height,
      );
      final length = 2 + random.nextDouble() * 5;
      final angle = random.nextDouble() * math.pi;
      canvas.drawLine(
        at,
        at + Offset(math.cos(angle), math.sin(angle)) * length,
        fibre,
      );
    }
  }

  @override
  bool shouldRepaint(_GrainPainter oldDelegate) => false;
}

/// A hinged flap let go: it gathers speed on the way down, reaches its rest
/// at [_land], and swings a little past and back before it is still.
class _FallCurve extends Curve {
  const _FallCurve();

  static const double _land = 0.62;

  @override
  double transformInternal(double t) {
    if (t < _land) {
      final x = t / _land;
      // Gravity on a hinge: barely moving at first, quickest at the foot.
      return x * x * (0.35 + 0.65 * x);
    }
    final x = (t - _land) / (1 - _land);
    return 1 + 0.07 * math.sin(x * math.pi * 2) * (1 - x) * (1 - x);
  }
}
