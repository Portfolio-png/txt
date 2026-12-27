import 'package:flutter/material.dart';

import '../../core/theme/soft_erp_theme.dart';
import '../work_orders/domain/work_order_models.dart';
import '../work_orders/presentation/widgets/pipeline_across.dart';
import 'owner_order_now.dart';

/// The pieces the owner's phone screens are built from (owner, 2026-12-26;
/// Figma Mumbai screens 13–22): copies of the manager's phone cards, same
/// colours. Body text 14 or more, pills 13 or more.

/// A white card with a hairline, as every phone card is.
class OwnerCard extends StatelessWidget {
  const OwnerCard({
    super.key,
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.all(16),
  });

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: SoftErpTheme.cardSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: SoftErpTheme.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// A screen's big title and the line under it.
class OwnerHeading extends StatelessWidget {
  const OwnerHeading({super.key, required this.title, this.sub = ''});

  final String title;
  final String sub;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w600,
              color: SoftErpTheme.textPrimary,
            ),
          ),
          if (sub.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              sub,
              style: TextStyle(fontSize: 15, color: SoftErpTheme.textSecondary),
            ),
          ],
        ],
      ),
    );
  }
}

/// A section's name and what is on its right ("1", "Anil, manager").
class OwnerSectionTitle extends StatelessWidget {
  const OwnerSectionTitle({super.key, required this.title, this.end = ''});

  final String title;
  final String end;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: SoftErpTheme.textPrimary,
              ),
            ),
          ),
          if (end.isNotEmpty)
            Text(
              end,
              style: TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
            ),
        ],
      ),
    );
  }
}

/// The colour an order's line is said in.
Color ownerInkOf(OwnerOrderLook look) => switch (look) {
  OwnerOrderLook.timeUp => SoftErpTheme.dangerText,
  OwnerOrderLook.done => SoftErpTheme.successText,
  OwnerOrderLook.pick || OwnerOrderLook.waiting => SoftErpTheme.textSecondary,
  OwnerOrderLook.now => SoftErpTheme.accent,
};

/// The nodes of [job] as the owner's circles: done up to where it is, then
/// that node (now, time up or a pick), then the rest still to come.
List<PipelineAcrossNode> ownerCirclesOf(
  WorkOrderRecord job,
  OwnerOrderNow now,
) {
  final nodes = ownerNodesOf(job);
  // A pick is counted by the nodes before it; a stage by its own place.
  final here = now.look == OwnerOrderLook.done
      ? nodes.length
      : now.at == 0 && now.look == OwnerOrderLook.waiting
      ? -1
      : now.stageKey.isEmpty
      ? now.at
      : now.at - 1;
  final lookHere = switch (now.look) {
    OwnerOrderLook.timeUp => PipelineDotLook.timeUp,
    OwnerOrderLook.pick => PipelineDotLook.pick,
    _ => PipelineDotLook.now,
  };
  return [
    for (final (i, node) in nodes.indexed)
      PipelineAcrossNode(
        key: node.first.nodeKey,
        name: node.first.groupName.isEmpty
            ? node.first.name
            : node.first.groupName,
        look: i < here
            ? PipelineDotLook.done
            : i == here
            ? lookHere
            : PipelineDotLook.waiting,
      ),
  ];
}

/// One part of an order: its number and name, "3 of 7", its nodes across in
/// circles with the green line filled to where it is, and how it stands.
class OwnerOrderCard extends StatelessWidget {
  const OwnerOrderCard({
    super.key,
    required this.job,
    required this.now,
    required this.onTap,
  });

  final WorkOrderRecord job;
  final OwnerOrderNow now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ink = ownerInkOf(now.look);
    final order = job.orderNo.isNotEmpty ? job.orderNo : job.woNo;
    final circles = ownerCirclesOf(job, now);
    return OwnerCard(
      key: ValueKey<String>('owner_order_${job.id}'),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                order,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: SoftErpTheme.textPrimary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  job.itemName,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              ),
              if (now.of > 0)
                Text(
                  '${now.at} of ${now.of}',
                  style: TextStyle(
                    fontSize: 14,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
            ],
          ),
          if (circles.isNotEmpty) ...[
            const SizedBox(height: 12),
            PipelineAcross(
              key: ValueKey<String>('owner_order_circles_${job.id}'),
              nodes: circles,
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: ink, shape: BoxShape.circle),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  now.line,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 15, color: ink),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A round chip with a person's or a company's initials.
class OwnerInitials extends StatelessWidget {
  const OwnerInitials({super.key, required this.name, this.size = 32});

  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    final letters = words.take(2).map((w) => w[0].toUpperCase()).join();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: SoftErpTheme.accentSoft,
        shape: BoxShape.circle,
      ),
      child: Text(
        letters.isEmpty ? '?' : letters,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: SoftErpTheme.accentInk,
        ),
      ),
    );
  }
}

/// "2 h", "1 day 6 h", "40 min".
String ownerSpan(Duration span) {
  final minutes = span.inMinutes;
  if (minutes < 60) return '${minutes < 1 ? 1 : minutes} min';
  final days = span.inDays;
  final hours = span.inHours % 24;
  if (days == 0) return '${span.inHours} h';
  return hours == 0
      ? '$days day${days == 1 ? '' : 's'}'
      : '$days day${days == 1 ? '' : 's'} $hours h';
}

/// "10:20 am" today, "23 Dec, 10:20 am" another day.
String ownerWhen(BuildContext context, DateTime at) {
  final now = DateTime.now();
  final clock = TimeOfDay.fromDateTime(at).format(context).toLowerCase();
  final today =
      at.year == now.year && at.month == now.month && at.day == now.day;
  if (today) return clock;
  final day = MaterialLocalizations.of(context).formatShortMonthDay(at);
  return '$day, $clock';
}
