import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/blueprint.dart';
import '../theme/soft_erp_theme.dart';
import 'cad_model.dart';

/// Where a viewer looks from and how it draws. A viewer and the full-screen
/// view opened from it share one, so the part comes back turned, moved and
/// zoomed the way it was left.
class _CadView {
  double yaw = _isoYaw;
  double pitch = _isoPitch;
  double zoom = 1.0;

  /// How far the part is moved off the middle of the canvas, as a share of
  /// the canvas's shorter side at zoom 1: the same on a small canvas and on
  /// the whole window.
  double panX = 0;
  double panY = 0;
  bool wireframe = false;

  static const double _isoYaw = -0.68;
  static const double _isoPitch = 0.52;
  static const double minZoom = 0.45;
  static const double maxZoom = 12;
}

/// Interactive CAD / 3D part inspector rendered directly on Flutter Canvas, with
/// blueprint styling in dark mode and drawing-office ink on white paper in
/// light mode. Works offline on macOS, Windows, and headless widget tests.
///
/// The header's last button opens the same part over the whole window, for a
/// close look; Esc or "Exit full screen" comes back, with the part as it was
/// turned there. Under a [Cad3dExpandHost] it fills that instead.
class Cad3dViewer extends StatefulWidget {
  const Cad3dViewer({
    super.key,
    required this.model,
    this.height = 260,
    this.showHeader = true,
    this.showFooter = true,
    this.allowFullScreen = true,
    this.corner,
  }) : _view = null,
       _filling = false,
       _onExit = null;

  /// The viewer as the whole window, looking where [view] looks; [onExit]
  /// leaves it, the window's own route being left when null.
  const Cad3dViewer._window({
    super.key,
    required this.model,
    required _CadView view,
    VoidCallback? onExit,
  }) : height = 0,
       showHeader = true,
       showFooter = true,
       allowFullScreen = false,
       corner = null,
       _view = view,
       _filling = true,
       _onExit = onExit;

  /// Shows [model] over the whole window until it is closed.
  static Future<void> open(BuildContext context, CadModel model) =>
      _openWindow(context, model, _CadView());

  static Future<void> _openWindow(
    BuildContext context,
    CadModel model,
    _CadView view,
  ) => showGeneralDialog<void>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: false,
    barrierColor: const Color(0x00000000),
    transitionDuration: const Duration(milliseconds: 120),
    pageBuilder: (context, animation, secondaryAnimation) =>
        Cad3dViewer._window(model: model, view: view),
    transitionBuilder: (context, animation, secondaryAnimation, child) =>
        FadeTransition(opacity: animation, child: child),
  );

  final CadModel model;

  /// Height of the drawing itself; the header and the summary add to it.
  final double height;
  final bool showHeader;

  /// The size and hint line under the drawing; off for a thumbnail.
  final bool showFooter;

  /// Whether the header offers to open the part over the whole window.
  final bool allowFullScreen;

  /// For a small viewer with no header: drawn in the top right corner of the
  /// drawing, with zooming, turning back and lines only before it.
  final Widget? corner;

  final _CadView? _view;
  final bool _filling;
  final VoidCallback? _onExit;

  @override
  State<Cad3dViewer> createState() => _Cad3dViewerState();
}

/// Where a viewer's full screen opens instead of over the whole window
/// (owner, 2026-12-16: "the size of the dialog box … it will just fill the
/// whole dialog box, nothing more"): the part grows out of its viewer until
/// it fills this, and shrinks back into it.
class Cad3dExpandHost extends StatefulWidget {
  const Cad3dExpandHost({super.key, required this.child, this.radius = 0});

  final Widget child;

  /// The corners of what it fills.
  final double radius;

  static const Duration duration = Duration(milliseconds: 360);

  @override
  State<Cad3dExpandHost> createState() => _Cad3dExpandHostState();
}

class _Cad3dExpandHostState extends State<Cad3dExpandHost>
    with SingleTickerProviderStateMixin {
  late final AnimationController _grow;
  late final CurvedAnimation _eased;

  /// Holds the keys while the part is big: Esc shrinks it back. The window
  /// already has a field focused, so nothing would come here by itself.
  final FocusNode _keys = FocusNode(debugLabel: 'cad_3d_expanded');

  /// The part shown big, and where its viewer is in here.
  ({CadModel model, _CadView view, Rect from})? _open;
  Completer<void>? _closed;

  /// Where the keys were before: they go back there.
  FocusNode? _before;

  @override
  void initState() {
    super.initState();
    _grow = AnimationController(
      vsync: this,
      duration: Cad3dExpandHost.duration,
    );
    _eased = CurvedAnimation(
      parent: _grow,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
  }

  @override
  void dispose() {
    _closed?.complete();
    _eased.dispose();
    _grow.dispose();
    _keys.dispose();
    super.dispose();
  }

  /// Grows [model] out of [from] until it fills this; done once it has
  /// shrunk back.
  Future<void> _expand(CadModel model, _CadView view, RenderBox from) {
    final host = context.findRenderObject();
    if (_open != null || host is! RenderBox || !host.hasSize) {
      return Future<void>.value();
    }
    final at = host.globalToLocal(from.localToGlobal(Offset.zero));
    _before = FocusManager.instance.primaryFocus;
    final closed = _closed = Completer<void>();
    setState(() => _open = (model: model, view: view, from: at & from.size));
    unawaited(_grow.forward(from: 0));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _open != null) _keys.requestFocus();
    });
    return closed.future;
  }

  Future<void> _collapse() async {
    if (_open == null || _grow.status == AnimationStatus.reverse) return;
    await _grow.reverse().orCancel.catchError((_) {});
    if (!mounted) return;
    setState(() => _open = null);
    final before = _before;
    _before = null;
    if (before != null && before.context != null) before.requestFocus();
    _closed?.complete();
    _closed = null;
  }

  @override
  Widget build(BuildContext context) {
    final open = _open;
    return _Cad3dExpandScope(
      host: this,
      child: Stack(
        children: [
          widget.child,
          if (open != null)
            Positioned.fill(
              child: LayoutBuilder(
                builder: (context, box) {
                  final full = Offset.zero & box.biggest;
                  return AnimatedBuilder(
                    animation: _eased,
                    // Laid out at its full size all the way: it is only
                    // uncovered as the panel grows.
                    child: OverflowBox(
                      minWidth: full.width,
                      maxWidth: full.width,
                      minHeight: full.height,
                      maxHeight: full.height,
                      child: CallbackShortcuts(
                        bindings: <ShortcutActivator, VoidCallback>{
                          const SingleActivator(LogicalKeyboardKey.escape):
                              _collapse,
                        },
                        child: Focus(
                          focusNode: _keys,
                          child: Cad3dViewer._window(
                            key: const ValueKey<String>('cad-3d-expanded'),
                            model: open.model,
                            view: open.view,
                            onExit: _collapse,
                          ),
                        ),
                      ),
                    ),
                    builder: (context, child) {
                      final t = _eased.value;
                      final radius = BorderRadius.circular(
                        ui.lerpDouble(SoftErpTheme.radiusMd, widget.radius, t)!,
                      );
                      return Stack(
                        children: [
                          Positioned.fromRect(
                            rect: Rect.lerp(open.from, full, t)!,
                            child: IgnorePointer(
                              ignoring: _grow.isAnimating,
                              child: ClipRRect(
                                key: const ValueKey<String>('cad-3d-expanding'),
                                borderRadius: radius,
                                child: DecoratedBox(
                                  decoration: Blueprint.panel(
                                    BoxDecoration(
                                      color: SoftErpTheme.cardSurface,
                                      borderRadius: radius,
                                    ),
                                  ),
                                  child: Opacity(
                                    opacity: ((t - 0.35) / 0.65).clamp(
                                      0.0,
                                      1.0,
                                    ),
                                    child: child,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _Cad3dExpandScope extends InheritedWidget {
  const _Cad3dExpandScope({required this.host, required super.child});

  final _Cad3dExpandHostState host;

  @override
  bool updateShouldNotify(_Cad3dExpandScope oldWidget) =>
      !identical(oldWidget.host, host);
}

class _Cad3dViewerState extends State<Cad3dViewer> {
  late final _CadView _view = widget._view ?? _CadView();
  late _Scene _scene = _Scene(widget.model);

  // While the part is being turned the picture is drawn a little coarser, so
  // that it keeps up with the hand; a moment after it is let go, it is drawn
  // again as fine as the screen is.
  bool _moving = false;
  Timer? _settle;
  Size _canvasSize = Size.zero;

  @override
  void didUpdateWidget(Cad3dViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.model, widget.model)) {
      _scene = _Scene(widget.model);
    }
  }

  @override
  void dispose() {
    _settle?.cancel();
    super.dispose();
  }

  void _touched() {
    _moving = true;
    _settle?.cancel();
    _settle = Timer(const Duration(milliseconds: 180), () {
      if (mounted) setState(() => _moving = false);
    });
  }

  void _setView(double yaw, double pitch) {
    setState(() {
      _view
        ..yaw = yaw
        ..pitch = pitch
        ..zoom = 1.0
        ..panX = 0
        ..panY = 0;
    });
  }

  void _adjustZoom(double factor) {
    setState(() {
      _touched();
      _view.zoom = (_view.zoom * factor).clamp(
        _CadView.minZoom,
        _CadView.maxZoom,
      );
    });
  }

  void _turn(Offset delta) {
    setState(() {
      _touched();
      _view.yaw += delta.dx * 0.011;
      _view.pitch = (_view.pitch + delta.dy * 0.011).clamp(-1.55, 1.55);
    });
  }

  /// Moves the part across the canvas, so that a corner of it can be brought
  /// to the middle and looked at closely.
  void _move(Offset delta) {
    final side = _canvasSize.shortestSide;
    if (side <= 0) return;
    setState(() {
      _touched();
      // No further than brings the part's middle to the canvas's edge.
      _view.panX = (_view.panX + delta.dx / (side * _view.zoom)).clamp(-4, 4);
      _view.panY = (_view.panY + delta.dy / (side * _view.zoom)).clamp(-4, 4);
    });
  }

  Future<void> _openFullScreen() async {
    final host = context
        .getInheritedWidgetOfExactType<_Cad3dExpandScope>()
        ?.host;
    final box = context.findRenderObject();
    if (host != null && box is RenderBox && box.hasSize) {
      await host._expand(widget.model, _view, box);
    } else {
      await Cad3dViewer._openWindow(context, widget.model, _view);
    }
    // The part was turned over there: this viewer looks the same way now.
    if (mounted) setState(() {});
  }

  void _closeFullScreen() {
    if (widget._onExit case final exit?) return exit();
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    final filling = widget._filling;
    final radius = filling
        ? BorderRadius.zero
        : BorderRadius.circular(SoftErpTheme.radiusMd);
    final drawing = model.hasGeometry ? _drawing(context) : _nothing(model);

    final panel = DecoratedBox(
      decoration: Blueprint.panel(
        BoxDecoration(
          color: SoftErpTheme.cardSurface,
          borderRadius: radius,
          border: filling ? null : Border.all(color: SoftErpTheme.border),
        ),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Blueprint.grid(
          child: Padding(
            padding: filling
                ? const EdgeInsets.fromLTRB(20, 14, 20, 14)
                : const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: filling ? MainAxisSize.max : MainAxisSize.min,
              children: [
                if (widget.showHeader) _header(model),
                if (filling)
                  Expanded(child: drawing)
                else
                  SizedBox(height: widget.height, child: drawing),
                if (widget.showFooter) ...[
                  const SizedBox(height: 8),
                  _footer(model, model.bounds),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    if (widget.corner case final corner?) {
      return Stack(
        children: [
          panel,
          Positioned(top: 6, right: 6, child: _cornerTools(corner)),
        ],
      );
    }
    if (!filling) return panel;
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): _closeFullScreen,
      },
      child: Focus(
        autofocus: true,
        child: Material(
          color: SoftErpTheme.cardSurface,
          child: SafeArea(child: panel),
        ),
      ),
    );
  }

  Widget _cornerTools(Widget last) {
    Widget tool(
      String name,
      IconData icon,
      String tip,
      VoidCallback onTap, {
      bool active = false,
    }) => Padding(
      padding: const EdgeInsets.only(right: 4),
      child: ExcludeFocus(
        child: IconButton(
          key: ValueKey<String>('cad-3d-$name'),
          tooltip: tip,
          onPressed: onTap,
          constraints: const BoxConstraints.tightFor(width: 28, height: 28),
          padding: EdgeInsets.zero,
          style: IconButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            backgroundColor: active
                ? SoftErpTheme.accentSurface
                : SoftErpTheme.cardSurface,
            foregroundColor: active
                ? SoftErpTheme.accentInk
                : SoftErpTheme.textPrimary,
            side: BorderSide(color: SoftErpTheme.border),
          ),
          icon: Icon(icon, size: 18),
        ),
      ),
    );

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        tool('zoom-in', Icons.add_rounded, 'Zoom in', () => _adjustZoom(1.2)),
        tool(
          'zoom-out',
          Icons.remove_rounded,
          'Zoom out',
          () => _adjustZoom(0.83),
        ),
        tool(
          'turn-back',
          Icons.refresh_rounded,
          'As it was',
          () => _setView(_CadView._isoYaw, _CadView._isoPitch),
        ),
        tool(
          'lines',
          Icons.grid_4x4_rounded,
          'Lines only',
          () => setState(() => _view.wireframe = !_view.wireframe),
          active: _view.wireframe,
        ),
        if (widget.allowFullScreen && widget.model.hasGeometry)
          tool(
            'fullscreen',
            Icons.open_in_full_rounded,
            'Full screen',
            _openFullScreen,
          ),
        last,
      ],
    );
  }

  Widget _nothing(CadModel model) => Center(
    child: Text(
      model.summaryNote.isNotEmpty
          ? model.summaryNote
          : 'Drop or select a STEP, Parasolid, STL, OBJ, 3MF or DXF file to '
                'inspect.',
      textAlign: TextAlign.center,
      style: TextStyle(
        color: Blueprint.text(SoftErpTheme.textSecondary),
        fontSize: 14,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  Widget _drawing(BuildContext context) {
    final pixelRatio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        _canvasSize = constraints.biggest;
        return Listener(
          onPointerSignal: (event) {
            if (event is PointerScrollEvent) {
              _adjustZoom(event.scrollDelta.dy > 0 ? 0.92 : 1.09);
            }
          },
          // The right or the middle button moves the part; so does the left
          // with Shift held (below), for a mouse or a trackpad with neither.
          onPointerMove: (event) {
            if (event.buttons & (kSecondaryMouseButton | kMiddleMouseButton) !=
                0) {
              _move(event.delta);
            }
          },
          child: GestureDetector(
            onPanUpdate: (details) {
              if (HardwareKeyboard.instance.isShiftPressed) {
                _move(details.delta);
              } else {
                _turn(details.delta);
              }
            },
            child: CustomPaint(
              key: const ValueKey<String>('cad-3d-canvas'),
              size: Size.infinite,
              painter: _CadMeshPainter(
                scene: _scene,
                yaw: _view.yaw,
                pitch: _view.pitch,
                zoom: _view.zoom,
                panX: _view.panX,
                panY: _view.panY,
                wireframe: _view.wireframe,
                settled: !_moving,
                pixelRatio: pixelRatio,
              ),
            ),
          ),
        );
      },
    );
  }

  // Text sizes: nothing a person has to read is under 13, and what names the
  // part or measures it is larger.
  static const double _pillText = 13;
  static const double _bodyText = 14;

  Widget _header(CadModel model) {
    final filling = widget._filling;
    final ink = Blueprint.text(SoftErpTheme.textSecondary);

    Widget chip(String label, VoidCallback onTap, {bool active = false}) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: active
                ? (Blueprint.on
                      ? Blueprint.white(0.22)
                      : SoftErpTheme.accentSurface)
                : (Blueprint.on
                      ? Blueprint.white(0.08)
                      : SoftErpTheme.sectionSurface),
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: Blueprint.on ? Blueprint.white(0.26) : SoftErpTheme.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: _pillText,
              fontWeight: FontWeight.w700,
              color: Blueprint.on
                  ? Blueprint.line
                  : (active
                        ? SoftErpTheme.accentInk
                        : SoftErpTheme.textSecondary),
            ),
          ),
        ),
      );
    }

    Widget iconButton(
      IconData icon,
      String tip,
      VoidCallback onTap, {
      Key? key,
    }) {
      return Tooltip(
        message: tip,
        child: InkWell(
          key: key,
          onTap: onTap,
          borderRadius: BorderRadius.circular(7),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Icon(icon, size: 22, color: ink),
          ),
        ),
      );
    }

    final name = Row(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: Blueprint.on
                ? Blueprint.white(0.16)
                : SoftErpTheme.accentSurface,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            model.format,
            style: TextStyle(
              fontSize: _pillText,
              fontWeight: FontWeight.w800,
              color: Blueprint.on ? Blueprint.line : SoftErpTheme.accentInk,
            ),
          ),
        ),
        const SizedBox(width: 10),
        // The part's name is what says which part this is: the largest text
        // on the viewer.
        Expanded(
          child: Text(
            model.fileName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: filling ? 20 : 16,
              fontWeight: FontWeight.w800,
              color: Blueprint.on ? Blueprint.line : SoftErpTheme.textPrimary,
            ),
          ),
        ),
      ],
    );

    final controls = Wrap(
      spacing: 6,
      runSpacing: 6,
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        chip('Iso', () => _setView(_CadView._isoYaw, _CadView._isoPitch)),
        chip('Top', () => _setView(0, 1.56)),
        chip('Front', () => _setView(0, 0)),
        chip(
          'Wire',
          () => setState(() => _view.wireframe = !_view.wireframe),
          active: _view.wireframe,
        ),
        iconButton(Icons.add_rounded, 'Zoom in', () => _adjustZoom(1.2)),
        iconButton(Icons.remove_rounded, 'Zoom out', () => _adjustZoom(0.83)),
        if (filling)
          InkWell(
            key: const ValueKey<String>('cad-3d-exit-fullscreen'),
            onTap: _closeFullScreen,
            borderRadius: BorderRadius.circular(7),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                color: Blueprint.on
                    ? Blueprint.white(0.22)
                    : SoftErpTheme.accentSurface,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(
                  color: Blueprint.on
                      ? Blueprint.white(0.4)
                      : SoftErpTheme.border,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.close_fullscreen_rounded,
                    size: 18,
                    color: Blueprint.on
                        ? Blueprint.line
                        : SoftErpTheme.accentInk,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'Exit full screen',
                    style: TextStyle(
                      fontSize: _bodyText,
                      fontWeight: FontWeight.w700,
                      color: Blueprint.on
                          ? Blueprint.line
                          : SoftErpTheme.accentInk,
                    ),
                  ),
                ],
              ),
            ),
          )
        else if (widget.allowFullScreen && model.hasGeometry)
          iconButton(
            Icons.open_in_full_rounded,
            'Full screen',
            _openFullScreen,
            key: const ValueKey<String>('cad-3d-fullscreen'),
          ),
      ],
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Room for the name beside the buttons, or the buttons go under it.
          if (constraints.maxWidth >= 620) {
            return Row(
              children: [
                Expanded(child: name),
                const SizedBox(width: 10),
                controls,
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [name, const SizedBox(height: 8), controls],
          );
        },
      ),
    );
  }

  Widget _footer(CadModel model, CadBounds? bounds) {
    final ink = Blueprint.text(SoftErpTheme.textSecondary);
    final strong = Blueprint.on ? Blueprint.line : SoftErpTheme.textPrimary;
    final body = TextStyle(
      fontSize: _bodyText,
      fontWeight: FontWeight.w600,
      color: ink,
    );
    // What the part is made of. For a STEP part the reader's own note, which
    // also says what it could not draw in full (faces shown by their edges,
    // holes by their outlines).
    final String? makeup;
    if (model.faceCount > 0) {
      makeup = model.summaryNote.isNotEmpty
          ? model.summaryNote
          : '${model.faceCount == 1 ? '1 face' : '${model.faceCount} faces'} · '
                '${model.edgeCount == 1 ? '1 edge' : '${model.edgeCount} edges'}';
    } else if (model.triangleCount > 0) {
      makeup = model.triangleCount == 1
          ? '1 triangle'
          : '${model.triangleCount} triangles';
    } else if (model.pointCount > 0) {
      makeup = '${model.pointCount} points';
    } else {
      makeup = null;
    }
    final volume = model.volumeCm3;
    final parts = <Widget>[
      if (bounds != null)
        Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text('Envelope', style: body),
            const SizedBox(width: 8),
            // The size of the part: what a quote starts from.
            Flexible(
              child: Text(
                bounds.summary(),
                style: TextStyle(
                  fontSize: widget._filling ? 18 : 16,
                  fontWeight: FontWeight.w800,
                  color: strong,
                ),
              ),
            ),
          ],
        ),
      // A file drawn in inches or metres: the envelope is in mm all the same.
      if (model.unitLabel != 'mm') Text(model.unitLabel, style: body),
      if (makeup != null) Text(makeup, style: body),
      if (volume != null && volume > 0.001)
        Text('${volume.toStringAsFixed(2)} cm³', style: body),
      if (bounds == null && makeup == null && model.summaryNote.isNotEmpty)
        Text(model.summaryNote, style: body),
      if (model.hasGeometry)
        Text(
          widget._filling
              ? 'Drag to rotate · Scroll to zoom · Shift-drag or right-drag '
                    'to move · Esc to go back'
              : 'Drag to rotate · Scroll to zoom',
          style: TextStyle(
            fontSize: _pillText,
            fontWeight: FontWeight.w600,
            color: Blueprint.on
                ? Blueprint.white(0.65)
                : SoftErpTheme.textMuted,
          ),
        ),
    ];
    return Wrap(
      spacing: 18,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: parts,
    );
  }
}

/// A model's geometry in flat lists, made once for a model: a drag redraws
/// the picture many times a second, and should not be making an object for
/// every corner each time. Coordinates are measured from the middle of the
/// envelope, which is what the view turns about.
class _Scene {
  _Scene(this.model)
    : triCount = model.triangles.length,
      segCount = model.segments.length {
    final c = model.bounds?.center ?? const CadPoint3(0, 0, 0);
    final n = triCount;
    tri = Float32List(n * 9);
    var anySmooth = false;
    for (final t in model.triangles) {
      if (t.na != null && t.nb != null && t.nc != null) {
        anySmooth = true;
        break;
      }
    }
    final normals = anySmooth ? Float32List(n * 9) : null;
    final smooth = anySmooth ? Uint8List(n) : null;
    var o = 0;
    for (var i = 0; i < n; i++) {
      final t = model.triangles[i];
      for (final p in <CadPoint3>[t.a, t.b, t.c]) {
        tri[o++] = p.x - c.x;
        tri[o++] = p.y - c.y;
        tri[o++] = p.z - c.z;
      }
      final na = t.na;
      final nb = t.nb;
      final nc = t.nc;
      if (normals != null && na != null && nb != null && nc != null) {
        smooth![i] = 1;
        var k = i * 9;
        for (final q in <CadPoint3>[na, nb, nc]) {
          normals[k++] = q.x;
          normals[k++] = q.y;
          normals[k++] = q.z;
        }
      }
    }
    this.normals = normals;
    this.smooth = smooth;
    seg = Float32List(segCount * 6);
    o = 0;
    for (final sgm in model.segments) {
      seg[o++] = sgm.a.x - c.x;
      seg[o++] = sgm.a.y - c.y;
      seg[o++] = sgm.a.z - c.z;
      seg[o++] = sgm.b.x - c.x;
      seg[o++] = sgm.b.y - c.y;
      seg[o++] = sgm.b.z - c.z;
    }
    // How big the edge each segment is a piece of is: pieces that follow on
    // from one another are one edge, and its size is the box it fills.
    segReach = Float32List(segCount);
    for (var from = 0; from < segCount;) {
      var to = from;
      var x0 = double.infinity, x1 = double.negativeInfinity;
      var y0 = double.infinity, y1 = double.negativeInfinity;
      var z0 = double.infinity, z1 = double.negativeInfinity;
      while (true) {
        for (var k = to * 6; k < to * 6 + 6; k += 3) {
          x0 = math.min(x0, seg[k]);
          x1 = math.max(x1, seg[k]);
          y0 = math.min(y0, seg[k + 1]);
          y1 = math.max(y1, seg[k + 1]);
          z0 = math.min(z0, seg[k + 2]);
          z1 = math.max(z1, seg[k + 2]);
        }
        final next = (to + 1) * 6;
        if (to + 1 >= segCount ||
            seg[next] != seg[next - 3] ||
            seg[next + 1] != seg[next - 2] ||
            seg[next + 2] != seg[next - 1]) {
          break;
        }
        to++;
      }
      final reach = math.sqrt(
        (x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0) + (z1 - z0) * (z1 - z0),
      );
      for (var k = from; k <= to; k++) {
        segReach[k] = reach;
      }
      from = to + 1;
    }
    // Where each corner falls on the screen, and how deep.
    sx = Float32List(n * 3);
    sy = Float32List(n * 3);
    sd = Float32List(n * 3);
    // The plane each triangle lies in, as depth = a·x + b·y + c on screen.
    pa = Float32List(n);
    pb = Float32List(n);
    pc = Float32List(n);
    far = Float32List(n);
    state = Uint8List(n);
    tint = Int32List(n * 3);
  }

  final CadModel model;
  final int triCount;
  final int segCount;

  /// Nine numbers to a triangle; six to a segment.
  late final Float32List tri;
  late final Float32List seg;

  /// For each segment, the size of the whole edge it is a piece of.
  late final Float32List segReach;

  /// The normal at each corner of a facet of a round face, nine numbers to a
  /// triangle, and which triangles have them. Null when none does.
  late final Float32List? normals;
  late final Uint8List? smooth;

  late final Float32List sx;
  late final Float32List sy;
  late final Float32List sd;
  late final Float32List pa;
  late final Float32List pb;
  late final Float32List pc;
  late final Float32List far;
  late final Uint8List state;

  /// The colour at each corner of each triangle, three to a triangle.
  late final Int32List tint;

  // The depth picture: for each cell, how near the nearest surface is and
  // which triangle it belongs to.
  Float32List depth = Float32List(0);
  Int32List owner = Int32List(0);
}

/// Turns a point of the model to face the viewer and puts it on the screen.
///
/// The view looks along the model's +Y with Z up (a drawing's front view)
/// before [yaw] and [pitch] turn it. Depth grows away from the viewer.
class _View {
  _View(
    Size size,
    double span,
    double yaw,
    double pitch,
    double zoom, {
    double panX = 0,
    double panY = 0,
  }) : cx = size.width / 2 + panX * size.shortestSide * zoom,
       cy = size.height / 2 + panY * size.shortestSide * zoom,
       scale = size.shortestSide * 0.72 / span * zoom {
    final cosY = math.cos(yaw);
    final sinY = math.sin(yaw);
    final cosP = math.cos(pitch);
    final sinP = math.sin(pitch);
    rx = cosY;
    ry = -sinY;
    ux = sinY * sinP;
    uy = cosY * sinP;
    uz = cosP;
    dx = sinY * cosP;
    dy = cosY * cosP;
    dz = -sinP;
  }

  final double cx;
  final double cy;
  final double scale;

  // Screen right, screen up and depth, each as a direction of the model.
  late final double rx;
  late final double ry;
  late final double ux;
  late final double uy;
  late final double uz;
  late final double dx;
  late final double dy;
  late final double dz;

  double screenX(double x, double y, double z) =>
      cx + (rx * x + ry * y) * scale;

  double screenY(double x, double y, double z) =>
      cy - (ux * x + uy * y + uz * z) * scale;

  double depth(double x, double y, double z) =>
      (dx * x + dy * y + dz * z) * scale;
}

/// Draws a part the way a drawing office shades one: every face filled and
/// lit, every edge of the design a crisp line, and nothing shown that the
/// part itself hides.
///
/// A canvas has no depth test, so the painter keeps its own: a depth picture
/// of the part, which says for each cell of the canvas which triangle is
/// nearest there. Filling triangles far to near instead cannot be made right:
/// a rod through a hole is in front of the face round the hole in one place
/// and behind it in another, and no order suits both.
///
/// 1. The faces are filled from the depth picture, a strip for each run of
///    cells along a row: right everywhere, to the size of a cell.
/// 2. Each triangle nothing stands in front of is then drawn over that as
///    itself, so its outline is as sharp as the screen.
/// 3. Each stretch of an edge is drawn where the depth picture says no face
///    stands in front of it.
class _CadMeshPainter extends CustomPainter {
  _CadMeshPainter({
    required this.scene,
    required this.yaw,
    required this.pitch,
    required this.zoom,
    required this.wireframe,
    this.panX = 0,
    this.panY = 0,
    this.settled = true,
    this.pixelRatio = 1,
  });

  final _Scene scene;
  final double yaw;
  final double pitch;
  final double zoom;
  final double panX;
  final double panY;
  final bool wireframe;

  /// Whether the part is at rest (drawn as fine as the screen) or being
  /// turned (drawn to keep up).
  final bool settled;

  /// Screen pixels to a logical pixel.
  final double pixelRatio;
  final bool blueprint = Blueprint.on;

  CadModel get model => scene.model;

  // What the depth picture has found out about a triangle.
  static const int _facing = 1; // it can be drawn (not seen edge-on)
  static const int _front = 2; // it shows its outer side
  static const int _seen = 4; // it is the nearest surface somewhere
  static const int _fine = 8; // too small to cover the middle of any cell
  static const int _hidden = 16; // something stands in front of part of it
  static const int _shaded = 32; // its colours have been worked out
  static const int _graded = 64; // its three corners differ in colour

  // Toward the light: from the upper left, on the viewer's side.
  static const double _lightX = -0.39;
  static const double _lightU = 0.56;
  static const double _lightD = -0.73;
  static const double _ambient = 0.24;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = model.bounds;
    if (bounds == null || size.width < 20 || size.height < 20) return;
    final span = math.max(bounds.maxSpan, 1e-3);
    if (!span.isFinite) return;
    final view = _View(size, span, yaw, pitch, zoom, panX: panX, panY: panY);

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    // A faint cage round the envelope, so X × Y × Z proportions read.
    _paintBoundingBox(canvas, bounds, view);
    if (scene.triCount > 0) {
      if (wireframe) {
        _paintWire(canvas, view);
      } else {
        _paintSolid(canvas, size, view);
      }
    } else if (scene.segCount > 0) {
      _paintSegments(canvas, view);
    } else if (model.points.isNotEmpty) {
      _paintPoints(canvas, bounds, view);
    }
    canvas.restore();
  }

  void _paintBoundingBox(Canvas canvas, CadBounds b, _View view) {
    final boxPaint = Paint()
      ..color = blueprint ? Blueprint.white(0.24) : SoftErpTheme.borderStrong
      ..strokeWidth = 0.9;
    final hx = b.sizeX / 2;
    final hy = b.sizeY / 2;
    final hz = b.sizeZ / 2;
    Offset corner(double x, double y, double z) =>
        Offset(view.screenX(x, y, z), view.screenY(x, y, z));
    final corners = <Offset>[
      corner(-hx, -hy, -hz),
      corner(hx, -hy, -hz),
      corner(hx, hy, -hz),
      corner(-hx, hy, -hz),
      corner(-hx, -hy, hz),
      corner(hx, -hy, hz),
      corner(hx, hy, hz),
      corner(-hx, hy, hz),
    ];
    const edges = <(int, int)>[
      (0, 1), (1, 2), (2, 3), (3, 0), //
      (4, 5), (5, 6), (6, 7), (7, 4),
      (0, 4), (1, 5), (2, 6), (3, 7),
    ];
    for (final (i, j) in edges) {
      canvas.drawLine(corners[i], corners[j], boxPaint);
    }
  }

  /// Every corner of every triangle onto the screen.
  void _project(_View view) {
    final s = scene;
    final tri = s.tri;
    final sx = s.sx;
    final sy = s.sy;
    final sd = s.sd;
    final count = s.triCount * 3;
    for (var k = 0, o = 0; k < count; k++, o += 3) {
      final x = tri[o];
      final y = tri[o + 1];
      final z = tri[o + 2];
      sx[k] = view.screenX(x, y, z);
      sy[k] = view.screenY(x, y, z);
      sd[k] = view.depth(x, y, z);
    }
  }

  /// Fill colours from darkest to lightest, 256 steps.
  Int32List _ramp() {
    final ramp = Int32List(256);
    for (var i = 0; i < 256; i++) {
      final t = i / 255;
      // On the blueprint the part is the paper lightened toward white, and
      // opaque: what is behind a face must not show through it.
      final color = blueprint
          ? Color.lerp(Blueprint.paper, Blueprint.line, 0.10 + 0.42 * t)!
          : Color.lerp(const Color(0xFFAAB5C6), const Color(0xFFF6F8FB), t)!;
      ramp[i] = color.toARGB32() | 0xFF000000;
    }
    return ramp;
  }

  /// An edge smaller on the screen than this many pixels is drawn faintly: a
  /// sheet with thousands of holes is otherwise one solid patch of line.
  static const double _smallEdge = 6;

  Paint _edgePaint({required bool strong, bool small = false}) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeWidth = small ? 0.8 : (strong ? 1.15 : 0.9)
    ..color = blueprint
        ? Blueprint.white((strong ? 0.96 : 0.78) * (small ? 0.4 : 1))
        : SoftErpTheme.textPrimary.withValues(
            alpha: (strong ? 0.88 : 0.7) * (small ? 0.4 : 1),
          );

  Paint _meshPaint({required bool strong}) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = strong ? 0.9 : 0.45
    ..color = blueprint
        ? Blueprint.white(strong ? 0.75 : 0.35)
        : SoftErpTheme.textPrimary.withValues(alpha: strong ? 0.7 : 0.25);

  void _paintSolid(Canvas canvas, Size size, _View view) {
    final s = scene;
    final n = s.triCount;
    _project(view);
    final sx = s.sx;
    final sy = s.sy;
    final sd = s.sd;
    final pa = s.pa;
    final pb = s.pb;
    final pc = s.pc;
    final far = s.far;
    final state = s.state;
    final tint = s.tint;

    // ── the depth picture ──────────────────────────────────────────────────
    // While the part is being turned: a cell to a pixel, and coarser only
    // for a canvas or a part so large that a drag would not keep up. Once it
    // is at rest: a cell to each pixel the screen really has, as far as
    // three million cells go.
    final area = size.width * size.height;
    double cell;
    if (settled) {
      cell = math.max(1 / math.max(pixelRatio, 1), math.sqrt(area / 3000000));
    } else {
      final load = area * (n > 9000 ? 2.0 : 1.0);
      cell = load > 1400000 ? 2.0 : (load > 600000 ? 1.5 : 1.0);
    }
    // The depth picture is at most 4096 cells a side.
    cell = math.max(cell, math.max(size.width, size.height) / 4096);
    final gw = (size.width / cell).ceil().clamp(1, 4096);
    final gh = (size.height / cell).ceil().clamp(1, 4096);
    if (s.depth.length != gw * gh) {
      s.depth = Float32List(gw * gh);
      s.owner = Int32List(gw * gh);
    }
    final depth = s.depth;
    final owner = s.owner;
    depth.fillRange(0, depth.length, double.infinity);
    owner.fillRange(0, owner.length, -1);
    // Two surfaces nearer each other than this are one surface: neither
    // hides the other.
    const tie = 0.05;
    for (var t = 0; t < n; t++) {
      final i0 = t * 3;
      final x0 = sx[i0];
      final y0 = sy[i0];
      final z0 = sd[i0];
      final x1 = sx[i0 + 1];
      final y1 = sy[i0 + 1];
      final z1 = sd[i0 + 1];
      final x2 = sx[i0 + 2];
      final y2 = sy[i0 + 2];
      final z2 = sd[i0 + 2];
      far[t] = math.max(z0, math.max(z1, z2));
      state[t] = 0;
      final area2 = (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0);
      // Seen edge-on (or not a number at all): nothing to fill.
      if (!(area2.abs() >= 1e-6) || !area2.isFinite || !far[t].isFinite) {
        continue;
      }
      final a = ((z1 - z0) * (y2 - y0) - (z2 - z0) * (y1 - y0)) / area2;
      final b = ((x1 - x0) * (z2 - z0) - (x2 - x0) * (z1 - z0)) / area2;
      final c = z0 - a * x0 - b * y0;
      pa[t] = a;
      pb[t] = b;
      pc[t] = c;
      // Corners run anticlockwise seen from outside the part; the screen's y
      // runs down, which turns that into a negative area.
      var flags = area2 < 0 ? _facing | _front : _facing;
      final top = math.min(y0, math.min(y1, y2));
      final bottom = math.max(y0, math.max(y1, y2));
      var jmin = (top / cell - 0.5).ceil();
      var jmax = (bottom / cell - 0.5).floor();
      if (jmin < 0) jmin = 0;
      if (jmax >= gh) jmax = gh - 1;
      var covered = false;
      for (var j = jmin; j <= jmax; j++) {
        final yc = (j + 0.5) * cell;
        var xl = double.infinity;
        var xr = double.negativeInfinity;
        if ((y0 <= yc) != (y1 <= yc)) {
          final x = x0 + (yc - y0) * (x1 - x0) / (y1 - y0);
          if (x < xl) xl = x;
          if (x > xr) xr = x;
        }
        if ((y1 <= yc) != (y2 <= yc)) {
          final x = x1 + (yc - y1) * (x2 - x1) / (y2 - y1);
          if (x < xl) xl = x;
          if (x > xr) xr = x;
        }
        if ((y2 <= yc) != (y0 <= yc)) {
          final x = x2 + (yc - y2) * (x0 - x2) / (y0 - y2);
          if (x < xl) xl = x;
          if (x > xr) xr = x;
        }
        if (!(xl <= xr)) continue;
        var imin = (xl / cell - 0.5).ceil();
        var imax = (xr / cell - 0.5).floor();
        if (imin < 0) imin = 0;
        if (imax >= gw) imax = gw - 1;
        if (imin > imax) continue;
        covered = true;
        var z = a * ((imin + 0.5) * cell) + b * yc + c;
        final dz = a * cell;
        var at = j * gw + imin;
        for (var i = imin; i <= imax; i++, at++, z += dz) {
          final d = depth[at];
          if (z < d) {
            final o = owner[at];
            if (o >= 0 && d - z > tie) state[o] |= _hidden;
            depth[at] = z;
            owner[at] = t;
          } else if (z - d > tie) {
            flags |= _hidden;
          }
        }
      }
      if (!covered) flags |= _fine;
      state[t] |= flags;
    }
    for (var at = 0; at < owner.length; at++) {
      final o = owner[at];
      if (o >= 0) state[o] |= _seen;
    }

    /// Whether a point of the part at ([x], [y]) on the screen and [z] deep
    /// has nothing standing in front of it.
    bool clear(double x, double y, double z, double slack) {
      final i = (x / cell).floor();
      final j = (y / cell).floor();
      if (i < 0 || j < 0 || i >= gw || j >= gh) return true;
      final o = owner[j * gw + i];
      if (o < 0) return true;
      // The nearest surface in this cell, followed to this very point. A
      // surface seen nearly edge-on changes depth fast across one cell, and
      // is allowed that much more: an edge at the rim of a hole would
      // otherwise come and go along the wall behind it.
      final a = pa[o];
      final b = pb[o];
      final steep = math.min(math.max(a.abs(), b.abs()), 6.0);
      return z <= a * x + b * y + pc[o] + slack + steep * cell;
    }

    // ── colours ────────────────────────────────────────────────────────────
    final ramp = _ramp();
    final normals = s.normals;
    final smooth = s.smooth;

    /// Works out the colour at each corner of triangle [t], once.
    void shade(int t) {
      if (state[t] & _shaded != 0) return;
      state[t] |= _shaded;
      final i0 = t * 3;
      if (normals != null && smooth![t] == 1) {
        // A facet of a round face: lit at each corner by the surface's own
        // normal there, so the shade runs smoothly across the face.
        final turn = state[t] & _front != 0 ? 1.0 : -1.0;
        for (var corner = 0; corner < 3; corner++) {
          final q = t * 9 + corner * 3;
          final x = normals[q];
          final y = normals[q + 1];
          final z = normals[q + 2];
          final lit =
              turn *
              ((view.rx * x + view.ry * y) * _lightX +
                  (view.ux * x + view.uy * y + view.uz * z) * _lightU +
                  (view.dx * x + view.dy * y + view.dz * z) * _lightD);
          final level = _ambient + (1 - _ambient) * (lit > 0 ? lit : 0);
          tint[i0 + corner] = ramp[(level * 255).round().clamp(0, 255)];
        }
        if (tint[i0 + 1] != tint[i0] || tint[i0 + 2] != tint[i0]) {
          state[t] |= _graded;
        }
        return;
      }
      // A flat one: lit by its own normal, whichever side it shows.
      final ex1 = sx[i0 + 1] - sx[i0];
      final eu1 = sy[i0] - sy[i0 + 1];
      final ed1 = sd[i0 + 1] - sd[i0];
      final ex2 = sx[i0 + 2] - sx[i0];
      final eu2 = sy[i0] - sy[i0 + 2];
      final ed2 = sd[i0 + 2] - sd[i0];
      var nx = eu1 * ed2 - ed1 * eu2;
      var nu = ed1 * ex2 - ex1 * ed2;
      var nd = ex1 * eu2 - eu1 * ex2;
      final length = math.sqrt(nx * nx + nu * nu + nd * nd);
      var level = _ambient;
      if (length > 0) {
        if (nd > 0) {
          nx = -nx;
          nu = -nu;
          nd = -nd;
        }
        final lit = (nx * _lightX + nu * _lightU + nd * _lightD) / length;
        level += (1 - _ambient) * (lit > 0 ? lit : 0);
      }
      final color = ramp[(level * 255).round().clamp(0, 255)];
      tint[i0] = color;
      tint[i0 + 1] = color;
      tint[i0 + 2] = color;
    }

    /// The colour of triangle [t] at ([x], [y]) on the screen, between its
    /// three corners' colours.
    int tintAt(int t, double x, double y) {
      final i0 = t * 3;
      final x0 = sx[i0];
      final y0 = sy[i0];
      final ax = sx[i0 + 1] - x0;
      final ay = sy[i0 + 1] - y0;
      final bx = sx[i0 + 2] - x0;
      final by = sy[i0 + 2] - y0;
      final area2 = ax * by - bx * ay;
      var w1 = ((x - x0) * by - bx * (y - y0)) / area2;
      var w2 = (ax * (y - y0) - (x - x0) * ay) / area2;
      w1 = w1.clamp(0.0, 1.0);
      w2 = w2.clamp(0.0, 1.0 - w1);
      final w0 = 1 - w1 - w2;
      final c0 = tint[i0];
      final c1 = tint[i0 + 1];
      final c2 = tint[i0 + 2];
      int channel(int shift) =>
          (((c0 >> shift) & 0xFF) * w0 +
                  ((c1 >> shift) & 0xFF) * w1 +
                  ((c2 >> shift) & 0xFF) * w2)
              .round()
              .clamp(0, 255);
      return 0xFF000000 | channel(16) << 16 | channel(8) << 8 | channel(0);
    }

    // Each corner's own colour, untouched by the paint's; and not smoothed
    // at the rim, where two fills that share a side would each fade and let
    // the background through.
    final fillPaint = Paint()..isAntiAlias = false;

    // ── 1. the faces, from the depth picture ───────────────────────────────
    var strips = Float32List(4096 * 12);
    var stripColors = Int32List(4096 * 6);
    var made = 0;
    for (var j = 0; j < gh; j++) {
      final row = j * gw;
      var i = 0;
      while (i < gw) {
        final t = owner[row + i];
        if (t < 0) {
          i++;
          continue;
        }
        final from = i;
        shade(t);
        var left = tint[t * 3];
        var right = left;
        if (state[t] & _graded != 0) {
          // A facet of a round face: its own run, shaded from end to end.
          while (i < gw && owner[row + i] == t) {
            i++;
          }
          final y = (j + 0.5) * cell;
          left = tintAt(t, (from + 0.5) * cell, y);
          right = tintAt(t, (i - 0.5) * cell, y);
        } else {
          // One colour: the run goes on through every neighbour of the same
          // colour, which is most of a flat face.
          i++;
          while (i < gw) {
            final u = owner[row + i];
            if (u != t) {
              if (u < 0) break;
              shade(u);
              if (state[u] & _graded != 0 || tint[u * 3] != left) break;
            }
            i++;
          }
        }
        if (made * 12 + 12 > strips.length) {
          strips = Float32List(strips.length * 2)
            ..setRange(0, made * 12, strips);
          stripColors = Int32List(stripColors.length * 2)
            ..setRange(0, made * 6, stripColors);
        }
        final x0 = from * cell;
        final x1 = i * cell;
        final y0 = j * cell;
        final y1 = y0 + cell;
        final p = made * 12;
        strips[p] = x0;
        strips[p + 1] = y0;
        strips[p + 2] = x1;
        strips[p + 3] = y0;
        strips[p + 4] = x1;
        strips[p + 5] = y1;
        strips[p + 6] = x0;
        strips[p + 7] = y0;
        strips[p + 8] = x1;
        strips[p + 9] = y1;
        strips[p + 10] = x0;
        strips[p + 11] = y1;
        final c = made * 6;
        stripColors[c] = left;
        stripColors[c + 1] = right;
        stripColors[c + 2] = right;
        stripColors[c + 3] = left;
        stripColors[c + 4] = right;
        stripColors[c + 5] = left;
        made++;
      }
    }
    if (made > 0) {
      canvas.drawVertices(
        ui.Vertices.raw(
          ui.VertexMode.triangles,
          Float32List.sublistView(strips, 0, made * 12),
          colors: Int32List.sublistView(stripColors, 0, made * 6),
        ),
        BlendMode.dst,
        fillPaint,
      );
    }

    // ── 2. the triangles in full view, as themselves ───────────────────────
    // A triangle too small to hold the middle of a cell is in view if its
    // own middle is.
    final whole = <int>[];
    for (var t = 0; t < n; t++) {
      final flags = state[t];
      if (flags & _facing == 0 || flags & _hidden != 0) continue;
      if (flags & _fine != 0) {
        final i0 = t * 3;
        final x = (sx[i0] + sx[i0 + 1] + sx[i0 + 2]) / 3;
        final y = (sy[i0] + sy[i0 + 1] + sy[i0 + 2]) / 3;
        if (x < 0 || y < 0 || x >= size.width || y >= size.height) continue;
        final z = (sd[i0] + sd[i0 + 1] + sd[i0 + 2]) / 3;
        if (!clear(x, y, z, tie)) continue;
      } else if (flags & _seen == 0) {
        continue;
      }
      whole.add(t);
    }
    // Far to near, so that where two of them overlap by less than a cell the
    // nearer one is on top.
    whole.sort((p, q) => far[q].compareTo(far[p]));
    final count = whole.length;
    if (count > 0) {
      final positions = Float32List(count * 6);
      final colors = Int32List(count * 3);
      for (var k = 0; k < count; k++) {
        final t = whole[k];
        final i0 = t * 3;
        final p = k * 6;
        positions[p] = sx[i0];
        positions[p + 1] = sy[i0];
        positions[p + 2] = sx[i0 + 1];
        positions[p + 3] = sy[i0 + 1];
        positions[p + 4] = sx[i0 + 2];
        positions[p + 5] = sy[i0 + 2];
        shade(t);
        colors[k * 3] = tint[i0];
        colors[k * 3 + 1] = tint[i0 + 1];
        colors[k * 3 + 2] = tint[i0 + 2];
      }
      canvas.drawVertices(
        ui.Vertices.raw(ui.VertexMode.triangles, positions, colors: colors),
        BlendMode.dst,
        fillPaint,
      );
    }

    // ── 3. edges ───────────────────────────────────────────────────────────
    var lines = Float32List(math.max(s.segCount * 4, 4096));
    var used = 0;
    // Small edges are kept from the end of the same list backward.
    var small = false;
    var usedSmall = 0;

    /// Adds the stretches of the line from a to b that nothing stands in
    /// front of.
    void line(
      double ax,
      double ay,
      double az,
      double bx,
      double by,
      double bz,
    ) {
      final reach = math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
      if (!reach.isFinite) return;
      final steps = (reach / (cell * 3)).ceil().clamp(1, 32);
      var from = -1;
      for (var i = 0; i <= steps; i++) {
        var open = false;
        if (i < steps) {
          final f = (i + 0.5) / steps;
          open = clear(
            ax + (bx - ax) * f,
            ay + (by - ay) * f,
            az + (bz - az) * f,
            0.75,
          );
        }
        if (open) {
          if (from < 0) from = i;
          continue;
        }
        if (from < 0) continue;
        if (used + usedSmall + 4 > lines.length) {
          final grown = Float32List(lines.length * 2)..setRange(0, used, lines);
          grown.setRange(
            grown.length - usedSmall,
            grown.length,
            lines,
            lines.length - usedSmall,
          );
          lines = grown;
        }
        final f0 = from / steps;
        final f1 = i / steps;
        var at = used;
        if (small) {
          usedSmall += 4;
          at = lines.length - usedSmall;
        } else {
          used += 4;
        }
        lines[at] = ax + (bx - ax) * f0;
        lines[at + 1] = ay + (by - ay) * f0;
        lines[at + 2] = ax + (bx - ax) * f1;
        lines[at + 3] = ay + (by - ay) * f1;
        from = -1;
      }
    }

    if (s.segCount == 0) {
      // A mesh has no edges of its own: the outline of each triangle in
      // view, faintly, shows how its surface runs.
      for (var t = 0; t < n; t++) {
        if (state[t] & _seen == 0) continue;
        final i0 = t * 3;
        for (var e = 0; e < 3; e++) {
          final a = i0 + e;
          final b = i0 + (e + 1) % 3;
          line(sx[a], sy[a], sd[a], sx[b], sy[b], sd[b]);
        }
      }
      if (used > 0) {
        canvas.drawRawPoints(
          ui.PointMode.lines,
          Float32List.sublistView(lines, 0, used),
          _meshPaint(strong: false),
        );
      }
      return;
    }
    // The part's own edges.
    final seg = s.seg;
    final smallBelow = _smallEdge / view.scale;
    for (var k = 0, o = 0; k < s.segCount; k++, o += 6) {
      small = s.segReach[k] < smallBelow;
      line(
        view.screenX(seg[o], seg[o + 1], seg[o + 2]),
        view.screenY(seg[o], seg[o + 1], seg[o + 2]),
        view.depth(seg[o], seg[o + 1], seg[o + 2]),
        view.screenX(seg[o + 3], seg[o + 4], seg[o + 5]),
        view.screenY(seg[o + 3], seg[o + 4], seg[o + 5]),
        view.depth(seg[o + 3], seg[o + 4], seg[o + 5]),
      );
    }
    if (usedSmall > 0) {
      canvas.drawRawPoints(
        ui.PointMode.lines,
        Float32List.sublistView(lines, lines.length - usedSmall),
        _edgePaint(strong: true, small: true),
      );
    }
    if (used > 0) {
      canvas.drawRawPoints(
        ui.PointMode.lines,
        Float32List.sublistView(lines, 0, used),
        _edgePaint(strong: true),
      );
    }
  }

  /// No faces: every edge, the far side's too.
  void _paintWire(Canvas canvas, _View view) {
    final s = scene;
    if (s.segCount > 0) {
      _paintSegments(canvas, view);
      return;
    }
    _project(view);
    final n = s.triCount;
    final sx = s.sx;
    final sy = s.sy;
    final lines = Float32List(n * 12);
    for (var t = 0; t < n; t++) {
      final i0 = t * 3;
      final p = t * 12;
      for (var e = 0; e < 3; e++) {
        final from = i0 + e;
        final to = i0 + (e + 1) % 3;
        lines[p + e * 4] = sx[from];
        lines[p + e * 4 + 1] = sy[from];
        lines[p + e * 4 + 2] = sx[to];
        lines[p + e * 4 + 3] = sy[to];
      }
    }
    canvas.drawRawPoints(ui.PointMode.lines, lines, _meshPaint(strong: true));
  }

  void _paintSegments(Canvas canvas, _View view) {
    final s = scene;
    final seg = s.seg;
    // Full-weight edges from the start of the list, small ones from its end.
    final lines = Float32List(s.segCount * 4);
    final smallBelow = _smallEdge / view.scale;
    var used = 0;
    var usedSmall = 0;
    for (var k = 0, o = 0; k < s.segCount; k++, o += 6) {
      var p = used;
      if (s.segReach[k] < smallBelow) {
        usedSmall += 4;
        p = lines.length - usedSmall;
      } else {
        used += 4;
      }
      lines[p] = view.screenX(seg[o], seg[o + 1], seg[o + 2]);
      lines[p + 1] = view.screenY(seg[o], seg[o + 1], seg[o + 2]);
      lines[p + 2] = view.screenX(seg[o + 3], seg[o + 4], seg[o + 5]);
      lines[p + 3] = view.screenY(seg[o + 3], seg[o + 4], seg[o + 5]);
    }
    final paint = s.triCount > 0
        ? _edgePaint(strong: false)
        : (Paint()
            ..strokeCap = StrokeCap.round
            ..color = blueprint ? Blueprint.line : SoftErpTheme.accent
            ..strokeWidth = 1.25);
    if (usedSmall > 0) {
      canvas.drawRawPoints(
        ui.PointMode.lines,
        Float32List.sublistView(lines, used),
        Paint()
          ..strokeCap = StrokeCap.round
          ..color = paint.color.withValues(alpha: paint.color.a * 0.4)
          ..strokeWidth = 0.8,
      );
    }
    if (used > 0) {
      canvas.drawRawPoints(
        ui.PointMode.lines,
        Float32List.sublistView(lines, 0, used),
        paint,
      );
    }
  }

  void _paintPoints(Canvas canvas, CadBounds bounds, _View view) {
    final c = bounds.center;
    final p = Paint()
      ..color = blueprint ? Blueprint.white(0.85) : SoftErpTheme.accent
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round;
    final points = Float32List(model.points.length * 2);
    var o = 0;
    for (final pt in model.points) {
      final x = pt.x - c.x;
      final y = pt.y - c.y;
      final z = pt.z - c.z;
      points[o++] = view.screenX(x, y, z);
      points[o++] = view.screenY(x, y, z);
    }
    canvas.drawRawPoints(ui.PointMode.points, points, p);
  }

  @override
  bool shouldRepaint(_CadMeshPainter old) =>
      !identical(old.scene, scene) ||
      old.yaw != yaw ||
      old.pitch != pitch ||
      old.zoom != zoom ||
      old.panX != panX ||
      old.panY != panY ||
      old.settled != settled ||
      old.pixelRatio != pixelRatio ||
      old.wireframe != wireframe ||
      old.blueprint != blueprint;
}
