import 'package:flutter/material.dart';

import '../theme/soft_erp_theme.dart';

/// A small yes/no confirmation dialog. Returns true only if the user confirms.
///
/// Used for immediate (hard) deletes now that archiving is gone — the message
/// should reassure the user the record can be recovered from the Action Center.
Future<bool> showConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Delete',
  String cancelLabel = 'Cancel',
  bool destructive = true,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      content: Text(message, style: const TextStyle(height: 1.4)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(cancelLabel),
        ),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(backgroundColor: SoftErpTheme.dangerText)
              : null,
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// A confirm for something hard to take back (owner, 2026-12-08: delete all
/// clients / vendors): the button stays disabled until [phrase] is typed
/// exactly. The server checks the same phrase, so this is the first guard,
/// not the only one.
Future<String?> showTypedConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String phrase,
  String confirmLabel = 'Delete',
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _TypedConfirmDialog(
      title: title,
      message: message,
      phrase: phrase,
      confirmLabel: confirmLabel,
    ),
  );
}

class _TypedConfirmDialog extends StatefulWidget {
  const _TypedConfirmDialog({
    required this.title,
    required this.message,
    required this.phrase,
    required this.confirmLabel,
  });

  final String title;
  final String message;
  final String phrase;
  final String confirmLabel;

  @override
  State<_TypedConfirmDialog> createState() => _TypedConfirmDialogState();
}

class _TypedConfirmDialogState extends State<_TypedConfirmDialog> {
  final _controller = TextEditingController();

  bool get _matches => _controller.text.trim() == widget.phrase;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _confirm() {
    if (_matches) Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Text(
        widget.title,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.message,
              style: const TextStyle(height: 1.4, fontSize: 14),
            ),
            const SizedBox(height: 16),
            Text(
              'Type ${widget.phrase} to confirm:',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey<String>('typed-confirm-field'),
              controller: _controller,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _confirm(),
              decoration: InputDecoration(
                hintText: widget.phrase,
                border: const OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey<String>('typed-confirm-button'),
          style: FilledButton.styleFrom(
            backgroundColor: SoftErpTheme.dangerText,
          ),
          onPressed: _matches ? _confirm : null,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
