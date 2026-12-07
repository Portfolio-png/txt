import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/production_provider.dart';
import '../providers/production_run_provider.dart';
import '../../production_pipelines/data/repositories/pipeline_run_repository.dart';
import 'package:core_erp/features/orders/domain/order_inputs.dart';
import 'package:core_erp/features/orders/domain/order_entry.dart';
import 'package:core_erp/features/orders/presentation/providers/orders_provider.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:core_erp/shared/widgets/output_variation_prompt.dart';
import '../../production_pipelines/domain/pipeline_template.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';

class RemoteActionConsole extends StatelessWidget {
  const RemoteActionConsole({super.key, required this.provider});

  final ProductionProvider provider;

  @override
  Widget build(BuildContext context) {
    final runState = context.select<ProductionRunProvider, ProductionState>(
      (p) => p.state,
    );
    final isRunning = runState == ProductionState.running;
    final isPaused = runState == ProductionState.paused;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: _ConsoleAction(
                  label: isRunning ? 'RUN ACTIVE' : 'START RUN',
                  icon: Icons.rocket_launch,
                  color: SoftErpTheme.adapt(const Color(0xFF10B981)),
                  onPressed: isRunning ? null : () => _deployAndStart(context),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: _ConsoleAction(
                  label: isPaused ? 'RESUME EXECUTION' : 'HALT / PAUSE',
                  icon: isPaused
                      ? Icons.play_arrow
                      : Icons.stop_circle_outlined,
                  color: SoftErpTheme.adapt(const Color(0xFFF59E0B)),
                  onPressed: isRunning || isPaused
                      ? () => _togglePause(context, isPaused)
                      : null,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _deployAndStart(BuildContext context) async {
    final production = context.read<ProductionProvider>();
    final run = context.read<ProductionRunProvider>();

    // Simulate remote deployment confirmation. Scrap routing is configured
    // per stage in the pipeline editor, so there is nothing to pick here.
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: SoftErpTheme.cardSurface,
        title: Text(
          'Deploy Configuration',
          style: TextStyle(color: SoftErpTheme.adaptInk(const Color(0xFF0F172A))),
        ),
        content: Text(
          'This will push the active routing specs to the physical machine and initialize the run.',
          style: TextStyle(color: SoftErpTheme.adaptInk(const Color(0xFF475569))),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(
              'CANCEL',
              style: TextStyle(color: SoftErpTheme.adaptInk(const Color(0xFF64748B))),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: SoftErpTheme.adaptFill(const Color(0xFF10B981)),
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('DEPLOY', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirm == true && context.mounted) {
      final repo = context.read<PipelineRunRepository>();
      final template = production.template;

      String runId;
      if (run.runId != null) {
        runId = run.runId!;
      } else {
        // A run started here answers to no order line, so nothing downstream
        // can say which variation it produced — and completing it would
        // decline to mint rather than guess. The operator standing at the
        // machine does know, so ask them, once, here.
        //
        // Only when there is something to ask: a base item, or an output this
        // workspace does not carry as an item, has no variation to state and
        // must not be interrupted with an empty dialog.
        final target = template.linkedOrderId == null
            ? await promptStandaloneRunOutputVariation(
                context,
                outputName: _finalOutputName(template),
                items: context.read<ItemsProvider>().items,
              )
            : null;
        if (!context.mounted) return;

        try {
          final newRun = await repo.createRun(
            template.id,
            name: '${template.name} Run',
            outputVariationLeafNodeId: target?.variationLeafNodeId,
            outputVariationPathLabel: target?.variationPathLabel,
          );
          runId = newRun.id;
        } catch (e) {
          // Fallback: create template first if it doesn't exist
          await repo.createTemplate(template);
          final newRun = await repo.createRun(
            template.id,
            name: '${template.name} Run',
            outputVariationLeafNodeId: target?.variationLeafNodeId,
            outputVariationPathLabel: target?.variationPathLabel,
          );
          runId = newRun.id;
        }
      }

      if (context.mounted) {
        production.startRun();
        run.startRun(runId: runId);

        if (template.linkedOrderId != null) {
          try {
            await context.read<OrdersProvider>().updateOrderLifecycle(
              UpdateOrderLifecycleInput(
                id: template.linkedOrderId!,
                status: OrderStatus.inProgress,
              ),
            );
          } catch (e) {
            debugPrint('Failed to update order status: $e');
          }
        }
      }
    }
  }

  Future<void> _togglePause(BuildContext context, bool isPaused) async {
    final production = context.read<ProductionProvider>();
    final run = context.read<ProductionRunProvider>();
    if (isPaused) {
      // It is essentially starting the run again from paused state
      production.startRun();
      run.resumeRun();
      return;
    }
    production.pauseRun();
    await run.pauseRun();
  }
}

class _ConsoleAction extends StatelessWidget {
  const _ConsoleAction({
    required this.label,
    required this.icon,
    required this.color,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final disabled = onPressed == null;
    return ElevatedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 20),
      label: Text(
        label,
        style: const TextStyle(fontWeight: FontWeight.w900, letterSpacing: 0.5),
      ),
      style: ElevatedButton.styleFrom(
        foregroundColor: disabled
            ? SoftErpTheme.textMuted
            : color.withValues(alpha: 0.9),
        backgroundColor: disabled
            ? SoftErpTheme.adaptFill(const Color(0xFFF1F5F9))
            : color.withValues(alpha: 0.1),
        disabledBackgroundColor: SoftErpTheme.adaptFill(const Color(0xFFF1F5F9)),
        padding: const EdgeInsets.symmetric(vertical: 24),
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: disabled
                ? SoftErpTheme.adapt(const Color(0xFFE2E8F0))
                : color.withValues(alpha: 0.3),
            width: 2,
          ),
        ),
      ),
    );
  }
}

/// What the template says it finally produces.
///
/// The last non-intermediate node is the one whose output leaves the factory;
/// intermediate nodes name half-finished things nobody dispatches.
String _finalOutputName(PipelineTemplate template) {
  final finalNode =
      template.nodes.where((node) => !node.isIntermediate).lastOrNull ??
          (template.nodes.isEmpty ? null : template.nodes.last);
  return finalNode?.outputs.firstOrNull?.trim() ?? '';
}
