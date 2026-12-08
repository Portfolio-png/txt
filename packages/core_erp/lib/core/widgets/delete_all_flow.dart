import 'package:flutter/material.dart';

import '../domain/delete_all.dart';
import '../theme/soft_erp_theme.dart';
import 'confirm_dialog.dart';

/// Delete every record of a master (owner, 2026-12-08: "give me a delete all
/// in the clients and vendors so production can refill these with new values
/// or imports"): the typed phrase, then the server's answer — how many went
/// to the trash and which were kept, and why.
Future<void> runDeleteAllFlow(
  BuildContext context, {
  required String plural,
  required int count,
  required String phrase,
  required Future<DeleteAllResult?> Function(String confirm) deleteAll,
  required String? Function() errorMessage,
}) async {
  final typed = await showTypedConfirmDialog(
    context,
    title: 'Delete all $count $plural?',
    message:
        'Every $plural record goes to the trash; each one can be restored from '
        'the Action Center. Any still named on an order, challan, part or '
        'sub-contractor is kept, and you will see which.',
    phrase: phrase,
    confirmLabel: 'Delete all',
  );
  if (typed == null || !context.mounted) return;
  final result = await deleteAll(typed);
  if (!context.mounted) return;
  if (result == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(errorMessage() ?? 'Could not delete the $plural.'),
      ),
    );
    return;
  }
  if (result.kept.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Deleted ${result.deleted} $plural.')),
    );
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Text(
        'Deleted ${result.deleted}; kept ${result.kept.length}',
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: 520,
        height: 320,
        child: ListView(
          key: const ValueKey<String>('delete-all-kept'),
          children: [
            Text(
              'These are still in use, so they stay:',
              style: TextStyle(color: SoftErpTheme.textSecondary, fontSize: 14),
            ),
            const SizedBox(height: 8),
            for (final k in result.kept)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: k.name,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      TextSpan(text: ' — ${k.reason}'),
                    ],
                  ),
                  style: const TextStyle(fontSize: 14),
                ),
              ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}
