import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../shortcuts/submit_anywhere.dart';
import '../theme/soft_erp_theme.dart';
import 'app_button.dart';
import 'soft_primitives.dart';

/// Wraps a form so Ctrl/Cmd+Enter presses its submit button — the first
/// enabled primary [AppButton] in the subtree, falling back to the first
/// enabled [FilledButton]. ponytail: forms whose submit is neither just
/// won't trigger; wrap them or give them a primary AppButton if needed.
class SubmitFormShortcuts extends StatelessWidget {
  const SubmitFormShortcuts({super.key, required this.child});

  final Widget child;

  void _submit(BuildContext context) {
    // The submit is conventionally the last action button (footer, bottom of
    // tree). Take the last enabled primary AppButton; fall back to the last
    // enabled FilledButton for forms that don't use AppButton.
    VoidCallback? onPressed;
    void visit(Element el) {
      final w = el.widget;
      if (w is AppButton &&
          w.variant == AppButtonVariant.primary &&
          !w.isLoading &&
          w.onPressed != null) {
        onPressed = w.onPressed;
      }
      el.visitChildElements(visit);
    }

    context.visitChildElements(visit);
    if (onPressed == null) {
      void visitFilled(Element el) {
        final w = el.widget;
        if (w is FilledButton && w.enabled) {
          onPressed = w.onPressed;
        }
        el.visitChildElements(visitFilled);
      }

      context.visitChildElements(visitFilled);
    }
    final press = onPressed;
    if (press == null) {
      // A save drawn as some other button.
      submitAnywhere();
      return;
    }
    press();
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.enter, control: true): () =>
            _submit(context),
        const SingleActivator(LogicalKeyboardKey.enter, meta: true): () =>
            _submit(context),
        const SingleActivator(
          LogicalKeyboardKey.numpadEnter,
          control: true,
        ): () =>
            _submit(context),
        const SingleActivator(LogicalKeyboardKey.numpadEnter, meta: true): () =>
            _submit(context),
      },
      child: child,
    );
  }
}

Future<T?> showErpFormDialog<T>(
  BuildContext context, {
  required Widget child,
  double maxWidth = 840,
  double maxHeight = 760,
  double mobileBreakpoint = 900,
  EdgeInsets desktopInsetPadding = const EdgeInsets.all(24),
}) {
  final wrappedChild = SubmitFormShortcuts(child: child);
  final isNarrow = MediaQuery.of(context).size.width < mobileBreakpoint;
  if (isNarrow) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: wrappedChild,
      ),
    );
  }

  return showDialog<T>(
    context: context,
    builder: (context) {
      final size = MediaQuery.of(context).size;
      return Dialog(
        insetPadding: desktopInsetPadding,
        backgroundColor: Colors.transparent,
        elevation: 0,
        shadowColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(side: BorderSide.none),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: math.min(
              maxHeight,
              size.height - desktopInsetPadding.vertical,
            ),
          ),
          child: SizedBox(
            width: math.min(
              maxWidth,
              size.width - desktopInsetPadding.horizontal,
            ),
            child: wrappedChild,
          ),
        ),
      );
    },
  );
}

class ErpFormScaffold extends StatelessWidget {
  const ErpFormScaffold({
    super.key,
    required this.title,
    this.subtitle,
    required this.body,
    required this.footer,
    this.onClose,
    this.errorBanner,
    this.eyebrow,
    this.leading,
    this.headerActions,
    this.bodyPadding = const EdgeInsets.fromLTRB(24, 22, 24, 22),
    this.bodyScrollable = true,
    this.borderRadius = 18,
    this.showHeader = true,
  });

  /// Off when the host draws the title and close itself (the machine
  /// folder's tab).
  final bool showHeader;

  final String title;
  final String? subtitle;
  final Widget body;
  final Widget footer;
  final VoidCallback? onClose;
  final Widget? errorBanner;
  final Widget? eyebrow;
  final Widget? leading;
  final Widget? headerActions;
  final EdgeInsets bodyPadding;
  final bool bodyScrollable;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    // Ctrl/Cmd+Enter submit is provided by SubmitFormShortcuts, which the
    // form presenters (showErpFormDialog etc.) wrap around this scaffold.
    return Material(
      color: SoftErpTheme.cardSurface,
      borderRadius: BorderRadius.circular(borderRadius),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showHeader)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(24, 20, 18, 16),
                decoration: BoxDecoration(
                  color: SoftErpTheme.adaptFill(const Color(0xFFFBFBFB)),
                  border: Border(
                    bottom: BorderSide(color: SoftErpTheme.border),
                  ),
                  borderRadius: BorderRadius.vertical(
                    top: Radius.circular(borderRadius),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (leading != null) ...[
                      leading!,
                      const SizedBox(width: 14),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (eyebrow != null) ...[
                            eyebrow!,
                            const SizedBox(height: 10),
                          ],
                          Text(
                            title,
                            style: Theme.of(context).textTheme.headlineSmall
                                ?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  color: SoftErpTheme.textPrimary,
                                ),
                          ),
                          if (subtitle != null) ...[
                            const SizedBox(height: 6),
                            Text(
                              subtitle!,
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(
                                    color: SoftErpTheme.textSecondary,
                                    height: 1.45,
                                  ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (headerActions != null) ...[
                      const SizedBox(width: 12),
                      headerActions!,
                    ],
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: 'Close',
                      onPressed:
                          onClose ?? () => Navigator.of(context).maybePop(),
                      style: IconButton.styleFrom(
                        backgroundColor: SoftErpTheme.adaptFill(const Color(0xFFF8FAFC)),
                        foregroundColor: SoftErpTheme.adaptInk(const Color(0xFF334155)),
                        side: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD9E2F2))),
                      ),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
            if (errorBanner != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
                child: errorBanner,
              ),
            Flexible(
              child: bodyScrollable
                  ? SingleChildScrollView(padding: bodyPadding, child: body)
                  : Padding(padding: bodyPadding, child: body),
            ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 18),
              decoration: BoxDecoration(
                color: SoftErpTheme.adaptFill(const Color(0xFFFBFBFB)),
                border: Border(top: BorderSide(color: SoftErpTheme.border)),
              ),
              child: footer,
            ),
          ],
        ),
      ),
    );
  }
}

class ErpDialogSectionCard extends StatelessWidget {
  const ErpDialogSectionCard({
    super.key,
    required this.title,
    required this.child,
    this.subtitle,
    this.headerAction,
  });

  final String title;
  final String? subtitle;
  final Widget? headerAction;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SoftSectionCard(
      title: title,
      subtitle: subtitle,
      headerAction: headerAction,
      padding: const EdgeInsets.all(18),
      child: child,
    );
  }
}

class ErpFormMessageBanner extends StatelessWidget {
  const ErpFormMessageBanner({
    super.key,
    required this.message,
    this.isError = true,
  });

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: isError ? SoftErpTheme.adaptFill(const Color(0xFFFEF2F2)) : SoftErpTheme.adapt(const Color(0xFFECFDF5)),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isError ? SoftErpTheme.adapt(const Color(0xFFFECACA)) : SoftErpTheme.adapt(const Color(0xFFA7F3D0)),
        ),
      ),
      child: Text(
        message,
        style: TextStyle(
          color: isError ? SoftErpTheme.adaptInk(const Color(0xFFB91C1C)) : SoftErpTheme.adaptInk(const Color(0xFF047857)),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
