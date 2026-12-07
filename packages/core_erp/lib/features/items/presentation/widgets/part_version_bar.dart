import 'package:flutter/material.dart';

import '../../../../core/theme/soft_erp_theme.dart';

/// One version in the bar: a saved part of the family, or the line open on
/// the sheet (saved or being added).
class PartVersionEntry {
  const PartVersionEntry({
    required this.partNo,
    this.itemId,
    this.isThisLine = false,
    this.isSaved = true,
    this.isChanging = false,
  });

  /// The saved part, or null for a line not saved yet.
  final int? itemId;
  final int? partNo;

  /// The part open on the sheet.
  final bool isThisLine;
  final bool isSaved;

  /// An older version with changes on the sheet not saved yet.
  final bool isChanging;

  String get label => partNo == null ? 'No number' : 'No. $partNo';
}

/// The versions of the open part — the saved parts with its Group, Type and
/// Part Name, by Part No — over its line (Docs/architecture/16-part-versions.md).
///
/// ‹ and › (and each pill) flip which one the line shows: an older version is
/// shown read-only with what differs marked. Its Edit opens it right there,
/// to be saved or discarded (a version is changed when production or a client
/// needs the old one otherwise — the client, 2026-12-07); Item Master opens
/// the rest of it. Nothing typed is lost by flipping: the line being added
/// stays a row of the sheet, and a version being changed keeps its changes.
class PartVersionBar extends StatelessWidget {
  const PartVersionBar({
    super.key,
    required this.partName,
    required this.entries,
    required this.shown,
    required this.onShow,
    this.onEditShown,
    this.onChangeShown,
    this.onSaveShown,
    this.onDiscardShown,
    this.changingShown = false,
    this.savingShown = false,
    this.onNewVersion,
    this.onTakeProperties,
    this.takeFrom,
  });

  final String partName;
  final List<PartVersionEntry> entries;

  /// Which entry the line shows.
  final int shown;
  final ValueChanged<int> onShow;

  /// Opens the shown version in Item Master; null while the line itself is
  /// shown.
  final VoidCallback? onEditShown;

  /// Opens the shown version's line for changes; null while the line itself
  /// is shown.
  final VoidCallback? onChangeShown;

  /// Whether the shown version is open for changes, and its Save and
  /// Discard.
  final bool changingShown;
  final VoidCallback? onSaveShown;
  final VoidCallback? onDiscardShown;

  /// Its Save is running.
  final bool savingShown;

  /// A new tab: this part's Group, Type, Name and properties, the next Part
  /// No. Null when the open line is not a saved part.
  final VoidCallback? onNewVersion;

  /// Fills the open line's empty properties from [takeFrom].
  final VoidCallback? onTakeProperties;
  final PartVersionEntry? takeFrom;

  int get _thisIndex => entries.indexWhere((e) => e.isThisLine);

  @override
  Widget build(BuildContext context) {
    final thisIndex = _thisIndex;
    final peeking = shown != thisIndex;
    final shownEntry = entries[shown];
    final thisEntry = thisIndex < 0 ? null : entries[thisIndex];
    return Container(
      key: const ValueKey<String>('part_version_bar'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      decoration: BoxDecoration(
        color: peeking ? SoftErpTheme.warningBg : SoftErpTheme.sectionSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: peeking ? SoftErpTheme.warningText : SoftErpTheme.border,
        ),
      ),
      // One row: the subtext that said what is shown went, for room (owner,
      // 2026-12-07) — the bar's colour and the selected pill say it.
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            'Versions of $partName',
            style: const TextStyle(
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
              selected: i == shown,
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
          if (peeking) ...[
            if (changingShown) ...[
              FilledButton.icon(
                key: const ValueKey<String>('version_save'),
                onPressed: savingShown ? null : onSaveShown,
                icon: savingShown
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check_rounded, size: 18),
                label: Text(
                  'Save ${shownEntry.label}',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton(
                key: const ValueKey<String>('version_discard'),
                onPressed: savingShown ? null : onDiscardShown,
                child: const Text(
                  'Discard changes',
                  style: TextStyle(fontSize: 14),
                ),
              ),
            ] else ...[
              if (onChangeShown != null)
                FilledButton.tonalIcon(
                  key: const ValueKey<String>('version_change'),
                  onPressed: onChangeShown,
                  icon: const Icon(Icons.edit_rounded, size: 18),
                  label: Text(
                    'Edit ${shownEntry.label}',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              if (onEditShown != null)
                OutlinedButton.icon(
                  key: const ValueKey<String>('version_edit_shown'),
                  onPressed: onEditShown,
                  icon: const Icon(Icons.open_in_new_rounded, size: 18),
                  label: Text(
                    'Open in Item Master',
                    style: const TextStyle(fontSize: 14),
                  ),
                ),
            ],
            if (thisIndex >= 0)
              TextButton(
                key: const ValueKey<String>('version_back'),
                onPressed: savingShown ? null : () => onShow(thisIndex),
                child: Text(
                  'Back to ${thisEntry!.label}',
                  style: const TextStyle(fontSize: 14),
                ),
              ),
          ],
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
    required this.selected,
    required this.onTap,
  });

  final PartVersionEntry entry;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final note = entry.isChanging
        ? 'changing'
        : !entry.isThisLine
        ? null
        : entry.isSaved
        ? 'open'
        : 'adding';
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? SoftErpTheme.accent : SoftErpTheme.cardSurface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: entry.isThisLine
                ? SoftErpTheme.accent
                : SoftErpTheme.borderStrong,
            width: entry.isThisLine ? 2 : 1,
          ),
        ),
        child: Text(
          note == null ? entry.label : '${entry.label} · $note',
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
