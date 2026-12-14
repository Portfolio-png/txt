import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/labelled_field.dart';
import '../../../process_routes/data/process_route_service.dart';
import '../../../process_routes/domain/stage_pipeline.dart';
import '../../../process_routes/presentation/widgets/stage_pipeline_dialog.dart';
import '../../domain/work_order_models.dart';
import 'pipeline_tree.dart';

/// The pipeline an order being written goes through (owner, 2026-12-14: "add
/// a pipeline while entering the order, and there will be a standard or a
/// default pipeline that will be used"). The default one is chosen already;
/// another can be, changed or made here, and a stage this order does not need
/// is unticked in the line below.
class OrderPipelinePicker extends StatefulWidget {
  const OrderPipelinePicker({
    super.key,
    required this.service,
    required this.chosen,
    required this.onChosen,
    required this.skipped,
    required this.onSkipped,
  });

  final ProcessRouteService service;

  /// Null until the pipelines are read. An order saved like that gets the
  /// default one from the server.
  final StagePipeline? chosen;
  final ValueChanged<StagePipeline> onChosen;

  /// The stages of [chosen] this order does without, by id.
  final Set<int> skipped;
  final ValueChanged<Set<int>> onSkipped;

  @override
  State<OrderPipelinePicker> createState() => _OrderPipelinePickerState();
}

class _OrderPipelinePickerState extends State<OrderPipelinePicker> {
  /// Between the field and the first stage under it.
  static const double _gap = 10;

  List<StagePipeline> _pipelines = const <StagePipeline>[];
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load({int? choose}) async {
    try {
      final read = await widget.service.pipelines();
      if (!mounted) return;
      setState(() {
        _pipelines = read;
        _failed = false;
      });
      if (read.isEmpty) return;
      final wanted = choose ?? widget.chosen?.id;
      widget.onChosen(
        read.firstWhere(
          (one) => one.id == wanted,
          orElse: () =>
              read.firstWhere((one) => one.isDefault, orElse: () => read.first),
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _edit(StagePipeline? pipeline) async {
    int? saved;
    final changed = await showStagePipelineDialog(
      context,
      service: widget.service,
      pipeline: pipeline,
      onSaved: (one) => saved = one.id,
    );
    if (changed) await _load(choose: saved);
  }

  Widget _icon(String key, IconData icon, String tip, VoidCallback onPressed) =>
      IconButton(
        key: ValueKey<String>(key),
        onPressed: onPressed,
        tooltip: tip,
        icon: Icon(icon, size: 20, color: SoftErpTheme.accentInk),
      );

  /// The pipeline chosen: with a stage unticked, how many of its stages this
  /// order goes through.
  String _inField(StagePipeline one) {
    final all = one.stages.length;
    final going = one.stages
        .where((s) => !widget.skipped.contains(s.stageId))
        .length;
    return going == all
        ? '${one.name} · $all stages'
        : '${one.name} · $going of $all stages';
  }

  Widget _name(String text) => Text(
    text,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(fontSize: 16, color: SoftErpTheme.textPrimary),
  );

  Widget _which(StagePipeline chosen) => DropdownButtonFormField<int>(
    key: ValueKey<String>('order_pipeline_${chosen.id}'),
    initialValue: chosen.id,
    isExpanded: true,
    icon: const Icon(Icons.keyboard_arrow_down_rounded),
    decoration: labelledFieldDecoration(),
    selectedItemBuilder: (_) => [
      for (final one in _pipelines) _name(_inField(one)),
    ],
    items: [
      for (final one in _pipelines)
        DropdownMenuItem<int>(
          value: one.id,
          child: _name('${one.name} · ${one.stages.length} stages'),
        ),
    ],
    onChanged: (id) {
      for (final one in _pipelines) {
        if (one.id == id) widget.onChosen(one);
      }
    },
  );

  /// The field before there is anything to choose from.
  Widget _unread() => InputDecorator(
    isEmpty: true,
    decoration: labelledFieldDecoration(
      hintText: _failed ? 'The standard one will be used' : 'Reading…',
      suffix: _failed
          ? TextButton(
              key: const ValueKey<String>('order_pipeline_retry'),
              onPressed: _load,
              child: const Text('Try again', style: TextStyle(fontSize: 14)),
            )
          : null,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final chosen = widget.chosen;
    return Column(
      key: const ValueKey<String>('order_pipeline_section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        LabelledField(
          label: 'Pipeline',
          child: chosen == null
              ? _unread()
              : Row(
                  children: [
                    Expanded(child: _which(chosen)),
                    const SizedBox(width: 4),
                    _icon(
                      'order_pipeline_edit',
                      Icons.edit_outlined,
                      'Change ${chosen.name} for all orders',
                      () => _edit(chosen),
                    ),
                    _icon(
                      'order_pipeline_new',
                      Icons.add_rounded,
                      'New pipeline',
                      () => _edit(null),
                    ),
                  ],
                ),
        ),
        if (chosen != null) ...[
          const SizedBox(height: _gap),
          PipelineTree(
            key: ValueKey<int>(chosen.id),
            name: 'order_pipeline',
            above: _gap,
            stages: JobStage.of(chosen, skip: widget.skipped),
            onSkipped: widget.onSkipped,
          ),
        ],
      ],
    );
  }
}
