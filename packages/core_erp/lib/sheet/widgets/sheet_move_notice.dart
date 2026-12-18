import 'package:flutter/material.dart';

import '../../core/theme/soft_erp_theme.dart';

/// Says where the keyboard is going before it goes there, then closes by
/// itself (owner, 2026-12-18: "when user enters die data and is being shifted
/// focus and cursor to raw material tab, show a dialog box that moving to
/// raw material"). Enter or Esc closes it at once; either way the move goes
/// on. The bar under the title runs down until it closes.
Future<void> showSheetMoveNotice(
  BuildContext context, {
  required String title,
  String? detail,
  IconData icon = Icons.arrow_forward_rounded,
  Duration stay = defaultSheetMoveNoticeStay,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) =>
        _SheetMoveNotice(title: title, detail: detail, icon: icon, stay: stay),
  );
}

/// How long the notice stays when nothing is pressed.
const Duration defaultSheetMoveNoticeStay = Duration(milliseconds: 1400);

class _SheetMoveNotice extends StatefulWidget {
  const _SheetMoveNotice({
    required this.title,
    required this.detail,
    required this.icon,
    required this.stay,
  });

  final String title;
  final String? detail;
  final IconData icon;
  final Duration stay;

  @override
  State<_SheetMoveNotice> createState() => _SheetMoveNoticeState();
}

class _SheetMoveNoticeState extends State<_SheetMoveNotice>
    with SingleTickerProviderStateMixin {
  // An animation rather than a timer: it draws the bar, and a widget test's
  // clock runs it out like any other animation.
  late final AnimationController _left = AnimationController(
    vsync: this,
    duration: widget.stay,
    value: 1,
  );

  bool _closed = false;

  @override
  void initState() {
    super.initState();
    _left.reverse().whenCompleteOrCancel(_close);
  }

  void _close() {
    if (_closed || !mounted) return;
    _closed = true;
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    // Closed by Esc or a click outside: stopping the bar below counts as its
    // end, and must not pop again — that would close the sheet under it.
    _closed = true;
    _left.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final detail = widget.detail;
    return AlertDialog(
      key: const ValueKey<String>('sheet_move_notice'),
      titlePadding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
      contentPadding: const EdgeInsets.fromLTRB(24, 14, 24, 4),
      title: Row(
        children: [
          Icon(widget.icon, size: 24, color: SoftErpTheme.accentInk),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              widget.title,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (detail != null) ...[
              Text(
                detail,
                key: const ValueKey<String>('sheet_move_notice_detail'),
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 14),
            ],
            AnimatedBuilder(
              animation: _left,
              builder: (context, _) => ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: _left.value,
                  minHeight: 4,
                  color: SoftErpTheme.accent,
                  backgroundColor: SoftErpTheme.accent.withValues(alpha: 0.15),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        Tooltip(
          message: 'Enter',
          child: FilledButton(
            key: const ValueKey<String>('sheet_move_notice_go'),
            autofocus: true,
            onPressed: _close,
            child: const Text('Go on', style: TextStyle(fontSize: 14)),
          ),
        ),
      ],
    );
  }
}
