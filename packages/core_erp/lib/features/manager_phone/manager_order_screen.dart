import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/soft_erp_theme.dart';
import '../quotes/presentation/providers/quotes_provider.dart';
import '../work_orders/domain/work_order_models.dart';
import '../work_orders/presentation/providers/work_orders_provider.dart';
import '../work_orders/presentation/widgets/cnc_order_part_panel.dart';
import '../work_orders/presentation/widgets/job_journal.dart';
import '../work_orders/presentation/widgets/node_report_panel.dart';

/// One order on the manager's phone (owner's sketch, 2026-12-27; Figma
/// Mumbai 23–24): for each part, its nodes down the left with the green line
/// filled to the node that is now, and the Update panel beside it, pointing
/// at that node. A report said Done moves its pieces on to the next node.
class ManagerOrderScreen extends StatelessWidget {
  const ManagerOrderScreen({
    super.key,
    required this.orderNo,
    this.upload,
    this.fetch,
  });

  final String orderNo;

  /// Where a report's photo is stored, and how it is read back; the
  /// server's own when null.
  final OrderFileUpload? upload;
  final OrderFileFetch? fetch;

  @override
  Widget build(BuildContext context) {
    final jobs = context.watch<WorkOrdersProvider>().workOrders;
    final parts = [
      for (final job in jobs)
        if ((job.orderNo.isNotEmpty ? job.orderNo : job.woNo) == orderNo) job,
    ];
    final client = parts.isEmpty ? '' : parts.first.clientName;
    final store = upload ?? context.read<QuotesProvider>().uploadCadFile;
    final read =
        fetch ??
        (String key) =>
            context.read<QuotesProvider>().fetchCadBytes(objectKey: key);

    Widget panelOf(
      WorkOrderRecord job,
      JournalNodeAt at,
      Future<void> Function(int pieces)? moveOn,
    ) => NodeReportPanel(
      key: ValueKey<String>('manager_report_${job.id}_${at.nodeKey}'),
      jobId: job.id,
      nodeKey: at.nodeKey,
      stageName: at.stageName,
      option: at.option,
      idle: at.idle,
      subtitle: [
        orderNo,
        job.itemName,
        client,
      ].where((one) => one.isNotEmpty).join(' · '),
      onClose: () {},
      upload: store,
      fetch: (key) => read(key),
      narrow: true,
      source: NodeReportSource.phone,
      onSent: (state, pieces) async {
        if (state == NodeReportState.done && moveOn != null) {
          await moveOn(pieces);
        }
      },
    );

    return Scaffold(
      key: ValueKey<String>('manager_order_screen_$orderNo'),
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
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10, top: 4),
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
                    key: ValueKey<String>('manager_order_journal_${job.id}'),
                    job: job,
                    layout: JournalLayout.rail,
                    railPanel: (at, moveOn) => panelOf(job, at, moveOn),
                  ),
                  const SizedBox(height: 24),
                ],
              ],
            ),
    );
  }
}
