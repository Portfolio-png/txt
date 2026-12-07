import 'dart:async';

import 'package:flutter/material.dart';

import '../services/app_performance.dart';
import '../theme/soft_erp_theme.dart';

class SoftSurface extends StatelessWidget {
  const SoftSurface({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.width,
    this.height,
    this.alignment,
    Color? color,
    this.radius = SoftErpTheme.radiusMd,
    this.elevated = true,
    this.strongBorder = false,
    this.showBorder = true,
    this.clipContent = false,
  }) : _color = color;

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double? width;
  final double? height;
  final AlignmentGeometry? alignment;
  // Null = the palette's cardSurface, read at build so it follows dark mode.
  final Color? _color;
  Color get color => _color ?? SoftErpTheme.cardSurface;
  final double radius;
  final bool elevated;
  final bool strongBorder;
  final bool showBorder;
  final bool clipContent;

  @override
  Widget build(BuildContext context) {
    final resolvedChild = clipContent
        ? ClipRRect(borderRadius: BorderRadius.circular(radius), child: child)
        : child;

    return Container(
      margin: margin,
      width: width,
      height: height,
      alignment: alignment,
      padding: padding,
      decoration: SoftErpTheme.surfaceDecoration(
        color: color,
        radius: radius,
        elevated: elevated,
        strongBorder: strongBorder,
        showBorder: showBorder,
      ),
      child: resolvedChild,
    );
  }
}

class SoftSectionCard extends StatelessWidget {
  const SoftSectionCard({
    super.key,
    required this.child,
    this.title,
    this.subtitle,
    this.headerAction,
    this.padding = const EdgeInsets.all(16),
    this.radius = SoftErpTheme.radiusLg,
  });

  final Widget child;
  final String? title;
  final String? subtitle;
  final Widget? headerAction;
  final EdgeInsetsGeometry padding;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return SoftSurface(
      radius: radius,
      color: SoftErpTheme.cardSurface,
      strongBorder: false,
      elevated: true,
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title!,
                        style: TextStyle(
                          color: SoftErpTheme.textPrimary,
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          subtitle!,
                          style: TextStyle(
                            color: SoftErpTheme.textSecondary,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (headerAction != null) ...[
                  const SizedBox(width: 12),
                  headerAction!,
                ],
              ],
            ),
            const SizedBox(height: 14),
          ],
          child,
        ],
      ),
    );
  }
}

class SoftPill extends StatelessWidget {
  const SoftPill({
    super.key,
    required this.label,
    this.leading,
    this.trailing,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    Color? background,
    Color? foreground,
    Color? borderColor,
    this.onTap,
  }) : _background = background, _foreground = foreground, _borderColor = borderColor;

  final String label;
  final Widget? leading;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;
  // Null = the palette's cardSurfaceAlt, read at build so it follows dark mode.
  final Color? _background;
  Color get background => _background ?? SoftErpTheme.cardSurfaceAlt;
  // Null = the palette's textSecondary, read at build so it follows dark mode.
  final Color? _foreground;
  Color get foreground => _foreground ?? SoftErpTheme.textSecondary;
  // Null = the palette's border, read at build so it follows dark mode.
  final Color? _borderColor;
  Color get borderColor => _borderColor ?? SoftErpTheme.border;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: padding,
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: borderColor),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: 8)],
            Text(
              label,
              style: TextStyle(
                color: foreground,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 8), trailing!],
          ],
        ),
      ),
    );
  }
}

class SoftIconButton extends StatelessWidget {
  const SoftIconButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.tooltip,
    this.size = 36,
    Color? iconColor,
    Color? background,
    Color? borderColor,
  }) : _iconColor = iconColor, _background = background, _borderColor = borderColor;

  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final double size;
  // Null = the palette's textSecondary, read at build so it follows dark mode.
  final Color? _iconColor;
  Color get iconColor => _iconColor ?? SoftErpTheme.textSecondary;
  // Null = the palette's cardSurfaceAlt, read at build so it follows dark mode.
  final Color? _background;
  Color get background => _background ?? SoftErpTheme.cardSurfaceAlt;
  // Null = the palette's border, read at build so it follows dark mode.
  final Color? _borderColor;
  Color get borderColor => _borderColor ?? SoftErpTheme.border;

  @override
  Widget build(BuildContext context) {
    final button = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Ink(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: borderColor),
            boxShadow: SoftErpTheme.insetShadow,
          ),
          child: Icon(icon, size: 18, color: iconColor),
        ),
      ),
    );
    if (tooltip == null || tooltip!.trim().isEmpty) {
      return button;
    }
    return Tooltip(message: tooltip!, child: button);
  }
}

class SoftMetricCard extends StatefulWidget {
  const SoftMetricCard({
    super.key,
    required this.label,
    required this.value,
    required this.isActive,
    required this.onTap,
    this.subLabel,
  });

  final String label;
  final int value;
  final bool isActive;
  final VoidCallback onTap;
  final String? subLabel;

  @override
  State<SoftMetricCard> createState() => _SoftMetricCardState();
}

class _SoftMetricCardState extends State<SoftMetricCard> {
  bool _isHovered = false;
  bool _isPressed = false;

  @override
  Widget build(BuildContext context) {
    final isActive = widget.isActive;
    final lift = _isPressed ? 0.0 : (_isHovered ? -2.0 : 0.0);
    const cardRadius = 22.0;
    return MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() {
        _isHovered = false;
        _isPressed = false;
      }),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        transform: Matrix4.translationValues(0, lift, 0),
        child: InkWell(
          onTap: widget.onTap,
          onHighlightChanged: (pressed) => setState(() => _isPressed = pressed),
          borderRadius: BorderRadius.circular(cardRadius),
          child: SoftSurface(
            color: isActive
                ? SoftErpTheme.adaptFill(const Color(0xFFF0EDFF))
                : (_isHovered
                      ? SoftErpTheme.adapt(const Color(0xFFFDFDFF))
                      : SoftErpTheme.cardSurface),
            radius: cardRadius,
            strongBorder: isActive || _isHovered,
            elevated: true,
            clipContent: false,
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        widget.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: SoftErpTheme.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (widget.subLabel != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          widget.subLabel!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: isActive
                                ? SoftErpTheme.accentDarkInk
                                : SoftErpTheme.textSecondary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  constraints: const BoxConstraints(minWidth: 82),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: isActive
                        ? SoftErpTheme.adapt(const Color(0xFFDDD5FF))
                        : SoftErpTheme.cardSurfaceAlt,
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: isActive ? SoftErpTheme.subtleShadow : null,
                  ),
                  child: Text(
                    '${widget.value}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: isActive
                          ? SoftErpTheme.accentDarkInk
                          : SoftErpTheme.textPrimary,
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class SoftRowCard extends StatefulWidget {
  const SoftRowCard({
    super.key,
    required this.child,
    required this.onTap,
    this.onDoubleTap,
    this.isSelected = false,
    this.baseColor,
    this.hoverColor,
    this.selectedColor,
    this.baseShadow,
    this.hoverShadow,
  });

  final Widget child;
  final VoidCallback onTap;
  final VoidCallback? onDoubleTap;
  final bool isSelected;
  final Color? baseColor;
  final Color? hoverColor;
  final Color? selectedColor;
  final List<BoxShadow>? baseShadow;
  final List<BoxShadow>? hoverShadow;

  @override
  State<SoftRowCard> createState() => _SoftRowCardState();
}

class _SoftRowCardState extends State<SoftRowCard>
    with SingleTickerProviderStateMixin {
  bool _hovered = false;
  bool _pressed = false;
  late AnimationController _entranceController;
  late Animation<double> _fadeAnimation;
  late Animation<Offset> _slideAnimation;

  static int _staggerCounter = 0;
  static bool _resetScheduled = false;

  @override
  void initState() {
    super.initState();

    // Reduced effects is read here as well as in build: the controller and its
    // timer are per-row allocations, and a list of rows that will never fade
    // should not be paying for the machinery that would have faded them.
    //
    // Read from the notifier rather than the context because initState has no
    // MediaQuery yet; build handles the platform's own reduce-motion setting.
    if (AppPerformance.reducedEffects.value) {
      _entranceController = AnimationController(vsync: this);
      _fadeAnimation = const AlwaysStoppedAnimation<double>(1);
      _slideAnimation = const AlwaysStoppedAnimation<Offset>(Offset.zero);
      return;
    }

    final myIndex = _staggerCounter++;
    if (!_resetScheduled) {
      _resetScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _staggerCounter = 0;
        _resetScheduled = false;
      });
    }

    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _entranceController, curve: Curves.easeOut),
    );
    _slideAnimation =
        Tween<Offset>(begin: const Offset(0, 0.3), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _entranceController,
            curve: Curves.easeOutCubic,
          ),
        );

    // A cancellable timer, not a bare Future.delayed: an uncancelled one keeps
    // firing after the row is disposed, which leaks and makes every widget test
    // touching a list fail with "A Timer is still pending".
    // The stagger is also capped — a long list otherwise pushes late rows to
    // multi-second fade-ins.
    final delayMs = 150 + (myIndex.clamp(0, 12) * 50);
    _entranceTimer = Timer(Duration(milliseconds: delayMs), () {
      if (mounted) {
        _entranceController.forward();
      }
    });
  }

  Timer? _entranceTimer;

  @override
  void dispose() {
    _entranceTimer?.cancel();
    _entranceController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // On a machine without a GPU this row is the whole performance story: it is
    // drawn once per visible list entry, on every scroll frame. The fade is a
    // `saveLayer` and the hover shadow is a 12px blur — the two most expensive
    // things a software rasteriser can be asked for. Reduced effects keeps the
    // layout and the hover feedback and drops exactly those.
    final reduced = AppPerformance.of(context);
    final lift = _pressed ? 0.9 : (_hovered ? -1.7 : 0.0);
    final selected = widget.isSelected;
    final defaultHoverShadow = const [
      BoxShadow(color: Color(0x14000000), blurRadius: 12, offset: Offset(0, 7)),
    ];
    final shadow = reduced
        ? null
        : (_hovered
              ? (widget.hoverShadow ?? defaultHoverShadow)
              : (widget.baseShadow ?? SoftErpTheme.raisedShadow));
    final baseColor = widget.baseColor ?? SoftErpTheme.cardSurface;
    final hoverColor = widget.hoverColor ?? SoftErpTheme.adaptFill(const Color(0xFFFDFDFF));
    final selectedColor = widget.selectedColor ?? SoftErpTheme.adaptFill(const Color(0xFFF2EFFF));

    Widget wrapEntrance(Widget child) {
      // No fade and no slide when reduced — and no controller was started, so
      // there is nothing driving them anyway.
      if (reduced) return child;
      return FadeTransition(
        opacity: _fadeAnimation,
        child: SlideTransition(position: _slideAnimation, child: child),
      );
    }

    return wrapEntrance(
        MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() {
            _hovered = false;
            _pressed = false;
          }),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOutCubic,
            transform: Matrix4.translationValues(0, lift, 0),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: widget.onTap,
                onDoubleTap: widget.onDoubleTap,
                onHighlightChanged: (pressed) =>
                    setState(() => _pressed = pressed),
                borderRadius: BorderRadius.circular(22),
                child: Ink(
                  decoration: BoxDecoration(
                    color: selected
                        ? selectedColor
                        : (_hovered ? hoverColor : baseColor),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(
                      color: selected || _hovered
                          ? SoftErpTheme.borderStrong
                          : SoftErpTheme.border,
                    ),
                    boxShadow: shadow,
                  ),
                  child: widget.child,
                ),
              ),
            ),
          ),
        ),
    );
  }
}

class SoftStatusPill extends StatelessWidget {
  const SoftStatusPill({
    super.key,
    required this.label,
    Color? background,
    Color? textColor,
    Color? borderColor,
  }) : _background = background, _textColor = textColor, _borderColor = borderColor;

  final String label;
  // Null = the palette's infoBg, read at build so it follows dark mode.
  final Color? _background;
  Color get background => _background ?? SoftErpTheme.infoBg;
  // Null = the palette's infoText, read at build so it follows dark mode.
  final Color? _textColor;
  Color get textColor => _textColor ?? SoftErpTheme.infoText;
  // Null = the palette's borderStrong, read at build so it follows dark mode.
  final Color? _borderColor;
  Color get borderColor => _borderColor ?? SoftErpTheme.borderStrong;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: borderColor),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: textColor,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
