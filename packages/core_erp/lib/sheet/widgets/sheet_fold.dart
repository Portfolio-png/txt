import 'package:flutter/material.dart';

/// A section's body that folds and opens with a slide and a fade, and its
/// one-line summary that takes its place while folded (owner, 2026-12-18:
/// "give a good collapse and expansion animation that it feels smooth").
///
/// Folded, the body is hidden and not thrown away, exactly as a [Visibility]
/// with `maintainState`: a die half typed or a route being laid out keeps its
/// state, nothing in it can take focus, and finders skip it. It is on screen
/// from the first frame of opening, so the keyboard can land in it at once.
class SheetFold extends StatefulWidget {
  const SheetFold({
    super.key,
    required this.open,
    required this.child,
    this.folded,
  });

  /// Open or folded. A change animates.
  final bool open;

  /// The body.
  final Widget child;

  /// Shown in the body's place while folded: the summary line.
  final Widget? folded;

  /// One fold or opening, start to end.
  static const Duration duration = Duration(milliseconds: 300);

  @override
  State<SheetFold> createState() => _SheetFoldState();
}

class _SheetFoldState extends State<SheetFold>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: SheetFold.duration,
    value: widget.open ? 1 : 0,
  )..addStatusListener(_settled);

  /// The height: quick to start, gentle to land, both ways.
  late final Animation<double> _height = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  /// The body fades in once it has some room, and out before it closes.
  late final Animation<double> _fade = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0.35, 1, curve: Curves.easeOut),
  );

  /// The summary goes in the first half of opening, comes back in the last
  /// half of folding.
  late final Animation<double> _summaryFade = ReverseAnimation(
    CurvedAnimation(
      parent: _controller,
      curve: const Interval(0, 0.5, curve: Curves.easeOut),
    ),
  );

  late final Animation<double> _summaryHeight = ReverseAnimation(_height);

  /// Holds focus while a field in the body has it.
  final FocusNode _area = FocusNode(
    debugLabel: 'sheet_fold_body',
    canRequestFocus: false,
    skipTraversal: true,
  );

  @override
  void didUpdateWidget(SheetFold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open == oldWidget.open) return;
    if (widget.open) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  /// Opened with the cursor already in it (the keyboard came here): the
  /// body grew under the field after the field was scrolled to, so scroll
  /// to it again now that it is whole.
  void _settled(AnimationStatus status) {
    if (status != AnimationStatus.completed || !_area.hasFocus) return;
    final field = FocusManager.instance.primaryFocus?.context;
    field?.findRenderObject()?.showOnScreen(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    _area.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final body = Focus(focusNode: _area, child: widget.child);
    return AnimatedBuilder(
      animation: _controller,
      // Built once and carried through every frame: only the fold moves.
      child: body,
      builder: (context, body) {
        final moving = _controller.isAnimating;
        final folded = widget.folded;
        final showSummary =
            folded != null && (!widget.open || _controller.value < 1);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (showSummary)
              _Reveal(
                key: const ValueKey<String>('sheet_fold_summary'),
                height: _summaryHeight.value,
                opacity: _summaryFade,
                clip: moving,
                child: folded,
              ),
            Visibility(
              key: const ValueKey<String>('sheet_fold_body'),
              visible: widget.open || _controller.value > 0,
              maintainState: true,
              child: _Reveal(
                height: _height.value,
                opacity: _fade,
                clip: moving,
                child: body!,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// [child] at [height] of its own height (0–1), from the top, faded by
/// [opacity]. Clipped only while it moves: at rest a shadow or a focus ring
/// at the edge is drawn whole, as it was before the fold animated.
class _Reveal extends StatelessWidget {
  const _Reveal({
    super.key,
    required this.height,
    required this.opacity,
    required this.clip,
    required this.child,
  });

  final double height;
  final Animation<double> opacity;
  final bool clip;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      clipBehavior: clip ? Clip.hardEdge : Clip.none,
      child: Align(
        alignment: AlignmentDirectional.topStart,
        // Its own width, as the body had without the fold.
        widthFactor: 1,
        heightFactor: height.clamp(0.0, 1.0),
        child: FadeTransition(opacity: opacity, child: child),
      ),
    );
  }
}
