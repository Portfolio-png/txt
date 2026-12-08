import 'package:flutter/material.dart';

import '../sync/pending_overlay.dart';
import '../theme/soft_erp_theme.dart';

/// How one record stands with the server, beside its name on a list or a
/// sheet row (Docs/architecture/18-local-first-writes.md): a small clock while
/// it waits in this computer's queue, red "Not saved" with the reason when the
/// server refused it, nothing once the server has it.
///
/// [table] is the replica table the record lives in (`local_clients`), [id]
/// its id — negative while the server has not numbered it.
class PendingMark extends StatelessWidget {
  const PendingMark({
    super.key,
    required this.table,
    required this.id,
    this.overlay,
  });

  final String table;
  final Object id;

  /// For tests; the app's own otherwise.
  final PendingOverlay? overlay;

  @override
  Widget build(BuildContext context) {
    final source = overlay ?? PendingOverlay.instance;
    return ListenableBuilder(
      listenable: source,
      builder: (context, _) {
        final row = source.rowOf(table, id);
        switch (row?.state) {
          case null:
          case PendingState.saved:
            return const SizedBox.shrink();
          case PendingState.waiting:
            return Tooltip(
              message:
                  'Saved on this computer. Being sent to the server in the '
                  'background.',
              child: Icon(
                Icons.schedule_rounded,
                key: ValueKey<String>('pending-mark-waiting-$table-$id'),
                size: 18,
                color: SoftErpTheme.textMuted,
              ),
            );
          case PendingState.refused:
            return Tooltip(
              message:
                  'Not saved: ${row!.error ?? 'the server refused it'}. '
                  'Fix it here, or see the Action Center.',
              child: Container(
                key: ValueKey<String>('pending-mark-refused-$table-$id'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: SoftErpTheme.dangerBg,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  'Not saved',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: SoftErpTheme.dangerText,
                  ),
                ),
              ),
            );
        }
      },
    );
  }
}
