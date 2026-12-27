import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/soft_erp_theme.dart';
import '../work_orders/data/pipeline_alerts.dart';
import '../work_orders/domain/work_order_models.dart';
import '../work_orders/presentation/providers/work_orders_provider.dart';
import '../work_orders/presentation/widgets/job_journal.dart';
import 'owner_order_now.dart';

/// One order on the owner's phone (owner, 2026-12-26; Figma Mumbai 15–17,
/// circles across from 2026-12-27, Figma 26): each part's nodes across in
/// circles, the node picked (the one now, at first) with who reported it
/// and what, the notes,
/// and one "Add a note" for the node its pieces are at now. Nothing else is
/// changed from here.
class OwnerOrderScreen extends StatelessWidget {
  const OwnerOrderScreen({super.key, required this.orderNo});

  final String orderNo;

  @override
  Widget build(BuildContext context) {
    final jobs = context.watch<WorkOrdersProvider>().workOrders;
    final parts = [
      for (final job in jobs)
        if ((job.orderNo.isNotEmpty ? job.orderNo : job.woNo) == orderNo) job,
    ];
    final client = parts.isEmpty ? '' : parts.first.clientName;
    final alerts = context.watch<PipelineAlertsProvider>().alerts;
    Widget noteButton(WorkOrderRecord job) {
      final now = ownerNowOf(job, alerts);
      final open = now.isOpen && now.stageKey.isNotEmpty;
      final button = FilledButton.tonalIcon(
        key: ValueKey<String>('owner_note_open_${job.id}'),
        onPressed: open ? () => _note(context, job, now) : null,
        icon: const Icon(Icons.sticky_note_2_outlined, size: 20),
        label: Text(
          open ? 'Add a note on ${now.node}' : 'Add a note',
          style: const TextStyle(fontSize: 16),
        ),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
      );
      if (open) return button;
      return Tooltip(
        message: now.isOpen
            ? 'It waits for a pick: a note goes on a step its pieces are at'
            : 'Every node is done',
        child: button,
      );
    }

    return Scaffold(
      key: ValueKey<String>('owner_order_screen_$orderNo'),
      backgroundColor: SoftErpTheme.canvas,
      appBar: AppBar(
        backgroundColor: SoftErpTheme.shellSurface,
        surfaceTintColor: Colors.transparent,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              orderNo,
              style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
            ),
            if (client.isNotEmpty)
              Text(
                client,
                style: TextStyle(
                  fontSize: 14,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
          ],
        ),
      ),
      bottomNavigationBar: parts.length == 1
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: noteButton(parts.single),
              ),
            )
          : null,
      body: parts.isEmpty
          ? Center(
              child: Text(
                'This order is not on the floor',
                style: TextStyle(
                  fontSize: 15,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                for (final job in parts) ...[
                  if (parts.length > 1 || job.itemName.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8, top: 4),
                      child: Text(
                        [
                          job.itemName,
                          job.targetQty == 1 ? '1 pc' : '${job.targetQty} pcs',
                        ].where((one) => one.isNotEmpty).join(' · '),
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          color: SoftErpTheme.textPrimary,
                        ),
                      ),
                    ),
                  JobJournal(
                    key: ValueKey<String>('owner_order_journal_${job.id}'),
                    job: job,
                    readOnly: true,
                    layout: JournalLayout.across,
                  ),
                  if (parts.length > 1) ...[
                    const SizedBox(height: 10),
                    noteButton(job),
                  ],
                  const SizedBox(height: 20),
                ],
              ],
            ),
    );
  }

  Future<void> _note(
    BuildContext context,
    WorkOrderRecord job,
    OwnerOrderNow now,
  ) async {
    final name = now.node;
    final text = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: SoftErpTheme.cardSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => OwnerNoteSheet(
        stageName: name,
        about: [
          orderNo,
          job.itemName,
          job.clientName,
        ].where((one) => one.isNotEmpty).join(' · '),
      ),
    );
    if (text == null || text.trim().isEmpty || !context.mounted) return;
    final jobs = context.read<WorkOrdersProvider>();
    final key =
        'note-${job.id}-${DateTime.now().microsecondsSinceEpoch}-'
        '${Random().nextInt(1 << 30)}';
    final after = await jobs.moveLots(
      job.id,
      NoteNode(nodeKey: now.stageKey, text: text.trim(), requestKey: key),
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          after == null
              ? (jobs.errorMessage ?? 'The note was not added.')
              : 'Note added to $name.',
          style: const TextStyle(fontSize: 15),
        ),
      ),
    );
  }
}

/// "Note on Turning": one field, Cancel and Add note (Figma 16).
class OwnerNoteSheet extends StatefulWidget {
  const OwnerNoteSheet({super.key, required this.stageName, this.about = ''});

  final String stageName;

  /// "SO-1042 · Flange shaft · Shree Engineering".
  final String about;

  @override
  State<OwnerNoteSheet> createState() => _OwnerNoteSheetState();
}

class _OwnerNoteSheetState extends State<OwnerNoteSheet> {
  final TextEditingController _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        16,
        20,
        20 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        key: const ValueKey<String>('owner_note_sheet'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Note on ${widget.stageName}',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: SoftErpTheme.textPrimary,
            ),
          ),
          if (widget.about.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              widget.about,
              style: TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
            ),
          ],
          const SizedBox(height: 14),
          TextField(
            key: const ValueKey<String>('owner_note_text'),
            controller: _text,
            autofocus: true,
            minLines: 3,
            maxLines: 6,
            maxLength: 2000,
            style: const TextStyle(fontSize: 16),
            decoration: const InputDecoration(
              hintText: 'Write the note',
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  key: const ValueKey<String>('owner_note_cancel'),
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Cancel', style: TextStyle(fontSize: 15)),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Tooltip(
                  message: _text.text.trim().isEmpty ? 'Write the note' : '',
                  child: FilledButton(
                    key: const ValueKey<String>('owner_note_add'),
                    onPressed: _text.text.trim().isEmpty
                        ? null
                        : () => Navigator.of(context).pop(_text.text),
                    child: const Text(
                      'Add note',
                      style: TextStyle(fontSize: 15),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
