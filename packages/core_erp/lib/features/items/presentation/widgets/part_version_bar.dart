import 'package:flutter/material.dart';

import '../../../../core/theme/soft_erp_theme.dart';

/// One version in the bar: a saved part of the family, or a line of that
/// family on the sheet not saved yet.
class PartVersionEntry {
  const PartVersionEntry({
    required this.partNo,
    this.partNoSuffix = '',
    this.itemId,
    this.rowKey,
    this.code = '',
    this.isThisLine = false,
    this.isSaved = true,
    this.isChanging = false,
  });

  /// The saved part, or null for a line not saved yet.
  final int? itemId;

  /// Its row on the sheet, when it has one.
  final Object? rowKey;
  final int? partNo;

  /// The letters after it: the B of 7B.
  final String partNoSuffix;

  /// Its Part Code — what tells two of one number apart.
  final String code;

  /// The part the sheet shows now.
  final bool isThisLine;
  final bool isSaved;

  /// A saved part whose line holds changes not saved yet.
  final bool isChanging;

  String get label => partNo == null ? 'No number' : 'No. $partNo$partNoSuffix';
}

/// The versions of the open part — the saved parts with its Group, Type and
/// Part Name, by Part No — over its line (Docs/architecture/16-part-versions.md).
///
/// ‹ and › (and each pill) flip which version is the sheet's part: the one
/// shown is a row of the sheet like any other, so its die, machines, routing
/// and raw material below are its own, and its line's Edit changes it. While
/// flipped away from where it started ([anchor]), the bar is amber, the
/// line marks what differs from that one, and Back returns to it. Nothing
/// typed is lost by flipping: every line stays a row of the sheet.
class PartVersionBar extends StatelessWidget {
  const PartVersionBar({
    super.key,
    required this.partName,
    required this.entries,
    required this.shown,
    required this.onShow,
    this.anchor,
    this.onBack,
    this.onNewVersion,
    this.onTakeProperties,
    this.takeFrom,
  });

  final String partName;
  final List<PartVersionEntry> entries;

  /// Which entry is the sheet's part.
  final int shown;
  final ValueChanged<int> onShow;

  /// Where flipping started, while another version is shown; its Back.
  final PartVersionEntry? anchor;
  final VoidCallback? onBack;

  /// A new tab: this part's Group, Type, Name and properties, the next Part
  /// No. Null when the open line is not a saved part.
  final VoidCallback? onNewVersion;

  /// Fills the open line's empty properties from [takeFrom].
  final VoidCallback? onTakeProperties;
  final PartVersionEntry? takeFrom;

  /// "No. 1", or "No. 1 · ADPB23G1FH1" when another version has number 1.
  String _labelOf(PartVersionEntry entry) {
    final shared = entries.any(
      (e) =>
          e.partNo == entry.partNo &&
          e.partNoSuffix == entry.partNoSuffix &&
          !(e.rowKey != null && e.rowKey == entry.rowKey) &&
          !(e.itemId != null && e.itemId == entry.itemId),
    );
    return shared && entry.code.isNotEmpty
        ? '${entry.label} · ${entry.code}'
        : entry.label;
  }

  @override
  Widget build(BuildContext context) {
    final away = anchor != null;
    return Container(
      key: const ValueKey<String>('part_version_bar'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      decoration: BoxDecoration(
        color: away ? SoftErpTheme.warningBg : SoftErpTheme.sectionSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: away ? SoftErpTheme.warningText : SoftErpTheme.border,
        ),
      ),
      // One row: no subtext saying what is shown (owner, 2026-12-07) — the
      // filled pill and the amber bar say it.
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            'Versions of $partName',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: SoftErpTheme.textPrimary,
            ),
          ),
          _Arrow(
            key: const ValueKey<String>('version_prev'),
            tooltip: 'Earlier Part No',
            onPressed: shown > 0 ? () => onShow(shown - 1) : null,
            icon: Icons.chevron_left_rounded,
          ),
          for (var i = 0; i < entries.length; i += 1)
            _Pill(
              key: ValueKey<String>('version_pill_$i'),
              entry: entries[i],
              label: _labelOf(entries[i]),
              selected: i == shown,
              isAnchor:
                  anchor?.rowKey != null && entries[i].rowKey == anchor!.rowKey,
              onTap: () => onShow(i),
            ),
          _Arrow(
            key: const ValueKey<String>('version_next'),
            tooltip: 'Later Part No',
            onPressed: shown < entries.length - 1
                ? () => onShow(shown + 1)
                : null,
            icon: Icons.chevron_right_rounded,
          ),
          if (onTakeProperties != null && takeFrom != null)
            TextButton.icon(
              key: const ValueKey<String>('version_take_properties'),
              onPressed: onTakeProperties,
              icon: const Icon(Icons.content_copy_rounded, size: 18),
              label: Text(
                'Take properties from ${takeFrom!.label}',
                style: const TextStyle(fontSize: 14),
              ),
            ),
          if (onNewVersion != null)
            FilledButton.tonalIcon(
              key: const ValueKey<String>('version_new'),
              onPressed: onNewVersion,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text(
                'New version',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
              ),
            ),
          if (anchor != null && onBack != null)
            TextButton(
              key: const ValueKey<String>('version_back'),
              onPressed: onBack,
              child: Text(
                'Back to ${_labelOf(anchor!)}',
                style: const TextStyle(fontSize: 14),
              ),
            ),
        ],
      ),
    );
  }
}

/// ‹ or ›, bordered so it reads as a button (owner, 2026-12-07); faint when
/// there is nothing further that way.
class _Arrow extends StatelessWidget {
  const _Arrow({
    super.key,
    required this.tooltip,
    required this.onPressed,
    required this.icon,
  });

  final String tooltip;
  final VoidCallback? onPressed;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return IconButton.outlined(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 22),
      style: IconButton.styleFrom(
        minimumSize: const Size(36, 36),
        padding: EdgeInsets.zero,
        foregroundColor: SoftErpTheme.textPrimary,
        backgroundColor: SoftErpTheme.cardSurface,
        disabledBackgroundColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        side: BorderSide(
          color: enabled ? SoftErpTheme.borderStrong : SoftErpTheme.border,
          width: enabled ? 1.5 : 1,
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({
    super.key,
    required this.entry,
    required this.label,
    required this.selected,
    required this.isAnchor,
    required this.onTap,
  });

  final PartVersionEntry entry;
  final String label;
  final bool selected;

  /// Where flipping started: ringed, so the way back is plain.
  final bool isAnchor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final note = !entry.isSaved
        ? 'adding'
        : entry.isChanging
        ? 'changing'
        : null;
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? SoftErpTheme.accent : SoftErpTheme.cardSurface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: isAnchor || selected
                ? SoftErpTheme.accent
                : SoftErpTheme.borderStrong,
            width: isAnchor ? 2 : 1,
          ),
        ),
        child: Text(
          note == null ? label : '$label · $note',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w800,
            color: selected ? Colors.white : SoftErpTheme.textPrimary,
          ),
        ),
      ),
    );
  }
}
