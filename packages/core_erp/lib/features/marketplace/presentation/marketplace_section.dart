import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/soft_erp_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../data/marketplace_store.dart';

/// The Marketplace: each feature a card with its switch (owner, 2026-12-16:
/// "put this feature as like a card … treat PM as a marketplace … enabling
/// that will revert what we have now in place of that").
class MarketplaceSection extends StatefulWidget {
  const MarketplaceSection({
    super.key,
    this.store,
    this.features = MarketplaceFeature.all,
  });

  /// [MarketplaceStore.instance] when null.
  final MarketplaceStore? store;
  final List<MarketplaceFeature> features;

  @override
  State<MarketplaceSection> createState() => _MarketplaceSectionState();
}

class _MarketplaceSectionState extends State<MarketplaceSection> {
  MarketplaceStore get _store => widget.store ?? MarketplaceStore.instance;

  @override
  void initState() {
    super.initState();
    _store.addListener(_heard);
    unawaited(_store.load());
  }

  @override
  void dispose() {
    _store.removeListener(_heard);
    super.dispose();
  }

  void _heard() {
    if (mounted) setState(() {});
  }

  /// The feature whose page is open, in place of the cards.
  MarketplaceFeature? _open;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: const Duration(milliseconds: 220),
    switchInCurve: Curves.easeOutCubic,
    switchOutCurve: Curves.easeInCubic,
    transitionBuilder: (child, animation) => FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.02),
          end: Offset.zero,
        ).animate(animation),
        child: child,
      ),
    ),
    layoutBuilder: (current, previous) =>
        Stack(alignment: Alignment.topLeft, children: [...previous, ?current]),
    child: switch (_open) {
      final feature? => _FeatureDetails(
        key: ValueKey<String>('marketplace_page_${feature.id}'),
        feature: feature,
        on: _store.isOn(feature),
        onChanged: (on) => _store.turn(feature, on),
        onBack: () => setState(() => _open = null),
      ),
      null => _cards(),
    },
  );

  Widget _cards() => Column(
    key: const ValueKey<String>('marketplace'),
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        'Marketplace',
        style: TextStyle(
          fontSize: 24,
          fontWeight: FontWeight.w700,
          color: SoftErpTheme.textPrimary,
        ),
      ),
      const SizedBox(height: 16),
      Wrap(
        spacing: 16,
        runSpacing: 16,
        children: [
          for (final feature in widget.features)
            _FeatureCard(
              feature: feature,
              on: _store.isOn(feature),
              onChanged: (on) => _store.turn(feature, on),
              onDetails: () => setState(() => _open = feature),
            ),
        ],
      ),
    ],
  );
}

class _FeatureCard extends StatelessWidget {
  const _FeatureCard({
    required this.feature,
    required this.on,
    required this.onChanged,
    required this.onDetails,
  });

  final MarketplaceFeature feature;
  final bool on;
  final ValueChanged<bool> onChanged;
  final VoidCallback onDetails;

  @override
  Widget build(BuildContext context) => Material(
    color: SoftErpTheme.cardSurface,
    borderRadius: BorderRadius.circular(16),
    child: InkWell(
      // The whole card opens its page; its switch only switches.
      onTap: onDetails,
      borderRadius: BorderRadius.circular(16),
      child: AnimatedContainer(
        key: ValueKey<String>('marketplace_card_${feature.id}'),
        duration: const Duration(milliseconds: 180),
        width: 360,
        padding: const EdgeInsets.fromLTRB(18, 16, 14, 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: on
                ? SoftErpTheme.adapt(const Color(0xFFD7CCFF))
                : SoftErpTheme.border,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: on
                    ? SoftErpTheme.accentSurface
                    : SoftErpTheme.sectionSurface,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                feature.icon,
                size: 24,
                color: on ? SoftErpTheme.accentInk : SoftErpTheme.textSecondary,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          feature.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: SoftErpTheme.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Tooltip(
                        message: feature.about,
                        child: Icon(
                          CupertinoIcons.info_circle,
                          key: ValueKey<String>(
                            'marketplace_about_${feature.id}',
                          ),
                          size: 18,
                          color: SoftErpTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  // Wraps rather than overflows when the words run long.
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _Tag(feature.where),
                      TextButton(
                        key: ValueKey<String>(
                          'marketplace_details_${feature.id}',
                        ),
                        onPressed: onDetails,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 30),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text(
                          'Details',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Tooltip(
              message: on
                  ? 'Turn ${feature.title} off'
                  : 'Turn ${feature.title} on',
              child: Switch(
                key: ValueKey<String>('marketplace_switch_${feature.id}'),
                value: on,
                onChanged: onChanged,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Where a feature shows, in a word or two.
class _Tag extends StatelessWidget {
  const _Tag(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: SoftErpTheme.sectionSurface,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: SoftErpTheme.textSecondary,
      ),
    ),
  );
}

/// A feature's own page, as a browser shows an extension's (owner,
/// 2026-12-16): its name and switch over what it does, step by step, in
/// pictures of the app.
class _FeatureDetails extends StatefulWidget {
  const _FeatureDetails({
    super.key,
    required this.feature,
    required this.on,
    required this.onChanged,
    required this.onBack,
  });

  final MarketplaceFeature feature;
  final bool on;
  final ValueChanged<bool> onChanged;
  final VoidCallback onBack;

  @override
  State<_FeatureDetails> createState() => _FeatureDetailsState();
}

class _FeatureDetailsState extends State<_FeatureDetails> {
  int _step = 0;

  /// Which way the last move went: the picture slides in from that side.
  int _towards = 1;

  void _go(int step) {
    final steps = widget.feature.steps;
    if (step < 0 || step >= steps.length || step == _step) return;
    setState(() {
      _towards = step > _step ? 1 : -1;
      _step = step;
    });
  }

  @override
  Widget build(BuildContext context) {
    final feature = widget.feature;
    final steps = feature.steps;
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _go(_step - 1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _go(_step + 1),
        const SingleActivator(LogicalKeyboardKey.escape): widget.onBack,
      },
      child: Focus(
        autofocus: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1200),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextButton.icon(
                key: const ValueKey<String>('marketplace_back'),
                onPressed: widget.onBack,
                icon: const Icon(CupertinoIcons.chevron_left, size: 18),
                label: const Text(
                  'Marketplace',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 14),
              _header(feature),
              const SizedBox(height: 24),
              if (steps.isNotEmpty) ...[
                _picture(steps),
                const SizedBox(height: 16),
                _stepRow(steps),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(MarketplaceFeature feature) => Row(
    children: [
      Container(
        width: 64,
        height: 64,
        decoration: BoxDecoration(
          color: widget.on
              ? SoftErpTheme.accentSurface
              : SoftErpTheme.sectionSurface,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Icon(
          feature.icon,
          size: 32,
          color: widget.on
              ? SoftErpTheme.accentInk
              : SoftErpTheme.textSecondary,
        ),
      ),
      const SizedBox(width: 18),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Flexible(
                  child: Text(
                    feature.title,
                    key: const ValueKey<String>('marketplace_page_title'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w700,
                      color: SoftErpTheme.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Tooltip(
                  message: feature.about,
                  child: Icon(
                    CupertinoIcons.info_circle,
                    size: 20,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [_Tag(feature.where), _Tag(widget.on ? 'On' : 'Off')],
            ),
          ],
        ),
      ),
      const SizedBox(width: 16),
      AppButton(
        key: ValueKey<String>('marketplace_turn_${feature.id}'),
        label: widget.on ? 'Turn off' : 'Turn on',
        variant: widget.on
            ? AppButtonVariant.secondary
            : AppButtonVariant.primary,
        onPressed: () => widget.onChanged(!widget.on),
      ),
    ],
  );

  Widget _picture(List<MarketplaceStep> steps) {
    final step = steps[_step];
    Widget arrow(IconData icon, int to, String name) {
      final can = to >= 0 && to < steps.length;
      return Tooltip(
        message: can ? steps[to].title : '',
        child: IconButton.filledTonal(
          key: ValueKey<String>('marketplace_step_$name'),
          onPressed: can ? () => _go(to) : null,
          icon: Icon(icon, size: 20),
        ),
      );
    }

    // The arrows stand outside the picture, so they hide none of it.
    return Row(
      children: [
        arrow(CupertinoIcons.chevron_left, _step - 1, 'back'),
        const SizedBox(width: 12),
        Expanded(
          child: AspectRatio(
            aspectRatio: 3 / 2,
            child: Container(
              decoration: BoxDecoration(
                color: SoftErpTheme.sectionSurface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: SoftErpTheme.border),
              ),
              clipBehavior: Clip.antiAlias,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 280),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) {
                  final coming = child.key == ValueKey<int>(_step);
                  final from = Offset(
                    coming ? 0.08 * _towards : -0.08 * _towards,
                    0,
                  );
                  return FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: from,
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  );
                },
                child: Image.asset(
                  step.picture,
                  key: ValueKey<int>(_step),
                  package: 'core_erp',
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => Center(
                    child: Icon(
                      CupertinoIcons.photo,
                      size: 40,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        arrow(CupertinoIcons.chevron_right, _step + 1, 'next'),
      ],
    );
  }

  /// Every step by its number and title; the one shown is marked.
  Widget _stepRow(List<MarketplaceStep> steps) => Wrap(
    spacing: 10,
    runSpacing: 10,
    children: [
      for (final (i, step) in steps.indexed)
        _StepChip(
          key: ValueKey<String>('marketplace_step_$i'),
          number: i + 1,
          title: step.title,
          shown: i == _step,
          onTap: () => _go(i),
        ),
    ],
  );
}

class _StepChip extends StatelessWidget {
  const _StepChip({
    super.key,
    required this.number,
    required this.title,
    required this.shown,
    required this.onTap,
  });

  final int number;
  final String title;
  final bool shown;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: shown ? SoftErpTheme.accentSurface : SoftErpTheme.cardSurface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(
        color: shown
            ? SoftErpTheme.adapt(const Color(0xFFD7CCFF))
            : SoftErpTheme.border,
      ),
    ),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 14, 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 26,
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: shown
                    ? SoftErpTheme.accent
                    : SoftErpTheme.sectionSurface,
                shape: BoxShape.circle,
              ),
              child: Text(
                '$number',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: shown ? Colors.white : SoftErpTheme.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              title,
              style: TextStyle(
                fontSize: 15,
                fontWeight: shown ? FontWeight.w700 : FontWeight.w500,
                color: shown
                    ? SoftErpTheme.accentInk
                    : SoftErpTheme.textPrimary,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
