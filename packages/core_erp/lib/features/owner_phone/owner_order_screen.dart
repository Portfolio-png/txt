import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/soft_erp_theme.dart';
import '../units/domain/mass.dart';
import '../work_orders/data/pipeline_alerts.dart';
import '../work_orders/domain/work_order_models.dart';
import '../work_orders/presentation/providers/work_orders_provider.dart';
import '../work_orders/presentation/widgets/job_journal.dart';
import '../work_orders/presentation/widgets/node_report_panel.dart';
import 'owner_order_now.dart';
import 'owner_phone_parts.dart';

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
    final alerts = context.watch<PipelineAlertsProvider>().alerts;
    final parts = [
      for (final job in jobs)
        if ((job.orderNo.isNotEmpty ? job.orderNo : job.woNo) == orderNo) job,
    ];
    final client = parts.isEmpty ? '' : parts.first.clientName;
    // The same step the manager reports on, to read: its pieces, its days,
    // what was reported, and "Add a note" (skill cnc-owner-manager §0.5).
    Widget panelOf(WorkOrderRecord job, JournalNodeAt at) => NodeReportPanel(
      key: ValueKey<String>('owner_step_${job.id}_${at.nodeKey}'),
      jobId: job.id,
      nodeKey: at.nodeKey,
      stageName: at.stageName,
      option: at.option,
      idle: at.idle,
      next: at.next,
      previous: at.previous,
      subtitle: [
        orderNo,
        job.itemName,
        client,
      ].where((one) => one.isNotEmpty).join(' · '),
      onClose: () {},
      upload: _noUpload,
      narrow: true,
      onNote: () => _note(context, job, at.nodeKey, at.stageName),
    );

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
              padding: const EdgeInsets.fromLTRB(8, 12, 8, 32),
              children: [
                for (final job in parts) ...[
                  // Pieces first (owner, 2026-12-29, Figma R3), then the
                  // conveyor.
                  _PiecesHead(job: job, now: ownerNowOf(job, alerts)),
                  const SizedBox(height: 16),
                  JobJournal(
                    key: ValueKey<String>('owner_order_journal_${job.id}'),
                    job: job,
                    readOnly: true,
                    layout: JournalLayout.rail,
                    railPanel: (at) => panelOf(job, at),
                    railPanelHeight: 520,
                  ),
                  const SizedBox(height: 20),
                ],
              ],
            ),
    );
  }

  /// The owner reads, never reports: nothing is stored from his phone but
  /// notes.
  static Future<String> _noUpload({
    required Uint8List bytes,
    required String fileName,
    required String contentType,
  }) async => throw StateError('The owner adds notes, not photos');

  Future<void> _note(
    BuildContext context,
    WorkOrderRecord job,
    String nodeKey,
    String name,
  ) async {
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
      NoteNode(nodeKey: nodeKey, text: text.trim(), requestKey: key),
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

/// The top of one part: how many of its pieces are through, out of how many,
/// a bar, and where it is now. The one big number on the screen.
class _PiecesHead extends StatelessWidget {
  const _PiecesHead({required this.job, required this.now});

  final WorkOrderRecord job;
  final OwnerOrderNow now;

  @override
  Widget build(BuildContext context) {
    final pieces = ownerPiecesOf(job);
    final late = now.look == OwnerOrderLook.timeUp;
    // Scrap at every step, summed (owner, 2026-12-30): "46 pcs · 49.7 kg".
    final scrapPieces = job.scrapQty;
    final scrapMg = ScrapEntry.totalMg(job.scrap);
    final scrap = [
      if (scrapPieces > 0) '${ownerCount(scrapPieces)} pcs',
      if (scrapMg > 0) kilogramsText(scrapMg),
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: OwnerCard(
        key: ValueKey<String>('owner_order_head_${job.id}'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              [
                job.itemName,
                job.clientName,
              ].where((one) => one.isNotEmpty).join(' · '),
              style: TextStyle(fontSize: 15, color: SoftErpTheme.textSecondary),
            ),
            const SizedBox(height: 4),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.end,
              spacing: 8,
              children: [
                Text(
                  ownerCount(pieces.count),
                  style: TextStyle(
                    fontSize: 42,
                    height: 1.1,
                    fontWeight: FontWeight.w700,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    'of ${ownerCount(pieces.of)} pcs'
                    '${pieces.word.isEmpty ? '' : ' ${pieces.word}'}',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w500,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: pieces.of <= 0
                    ? 0
                    : max(0.01, pieces.count / pieces.of).clamp(0, 1),
                minHeight: 8,
                backgroundColor: SoftErpTheme.border,
                color: SoftErpTheme.accent,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              now.line,
              style: TextStyle(
                fontSize: 15,
                fontWeight: late ? FontWeight.w600 : FontWeight.w400,
                color: late
                    ? SoftErpTheme.dangerText
                    : SoftErpTheme.textPrimary,
              ),
            ),
            if (scrap.isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                key: ValueKey<String>('owner_order_scrap_${job.id}'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: SoftErpTheme.sectionSurface,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Scrap so far',
                        style: TextStyle(
                          fontSize: 15,
                          color: SoftErpTheme.textSecondary,
                        ),
                      ),
                    ),
                    Text(
                      scrap,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: SoftErpTheme.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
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
