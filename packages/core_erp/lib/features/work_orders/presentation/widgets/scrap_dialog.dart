import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/labelled_field.dart';
import '../../../../core/widgets/searchable_select.dart';
import '../../../units/domain/mass.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';

/// Writes down the scrap a part made: at which stage, off which machine and
/// what it weighs (owner, 2026-12-14: the workers will add it, and until they
/// do it properly "that has to be done through … the software itself").
///
/// It stays open after each one, since the scrap of a day is several, and
/// shows what the part has so far; one entered wrongly is taken back there.
/// [part] and [machineId] are what it was opened on; both can be changed.
Future<void> showScrapDialog(
  BuildContext context, {
  required List<OrderMachine> machines,
  WorkOrderRecord? part,
  int? machineId,
}) {
  final jobs = context.read<WorkOrdersProvider>();
  return showDialog<void>(
    context: context,
    builder: (_) => _ScrapDialog(
      jobs: jobs,
      machines: machines,
      partId: part?.id,
      machineId: machineId,
    ),
  );
}

/// Chosen in place of a machine for what was made by hand.
const int _noMachine = 0;

class _ScrapDialog extends StatefulWidget {
  const _ScrapDialog({
    required this.jobs,
    required this.machines,
    this.partId,
    this.machineId,
  });

  final WorkOrdersProvider jobs;
  final List<OrderMachine> machines;
  final int? partId;
  final int? machineId;

  @override
  State<_ScrapDialog> createState() => _ScrapDialogState();
}

class _ScrapDialogState extends State<_ScrapDialog> {
  final TextEditingController _weight = TextEditingController();
  final FocusNode _weightFocus = FocusNode();
  int? _partId;
  int? _stageId;
  int? _machineId;
  bool _saving = false;
  String? _error;

  WorkOrderRecord? get _part =>
      widget.jobs.workOrders.where((job) => job.id == _partId).firstOrNull;

  static List<JobStage> _stagesOf(WorkOrderRecord? part) => [
    for (final stage in part?.stages ?? const <JobStage>[])
      if (!stage.isSkipped) stage,
  ];

  @override
  void initState() {
    super.initState();
    _take(widget.partId, machineId: widget.machineId);
  }

  @override
  void dispose() {
    _weight.dispose();
    _weightFocus.dispose();
    super.dispose();
  }

  /// Turns to a part: the machine it is on when that is one, and the stage
  /// that machine's scrap came from before, or else where the part is.
  void _take(int? partId, {int? machineId}) {
    _partId = partId;
    final part = _part;
    _machineId =
        machineId ??
        (part?.machines.length == 1 ? part!.machines.single.machineId : null);
    final stages = _stagesOf(part);
    final before = part?.scrap
        .where((one) => one.machineId != null && one.machineId == _machineId)
        .lastOrNull
        ?.stageId;
    _stageId =
        (stages.where((stage) => stage.stageId == before).firstOrNull ??
                part?.currentStage ??
                stages.lastOrNull)
            ?.stageId;
  }

  /// Every machine, and those that held pieces and are no longer listed.
  Map<int, String> _machinesFor(WorkOrderRecord? part) => {
    for (final one in part?.machines ?? const <HeldPieces>[])
      one.machineId: one.machineName,
    for (final one in widget.machines) one.id: one.name,
  };

  int? get _mg => kilogramsTyped(_weight.text);

  bool get _ready {
    final part = _part;
    return part != null &&
        _mg != null &&
        _machineId != null &&
        (_stagesOf(part).isEmpty || _stageId != null);
  }

  Future<void> _write(Future<WorkOrderRecord?> Function() write) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final after = await write();
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (after == null) {
        _error = widget.jobs.errorMessage ?? 'That was not saved.';
      }
    });
  }

  Future<void> _add() async {
    if (_saving || !_ready) return;
    final part = _part!;
    final machineId = _machineId!;
    await _write(
      () => widget.jobs.addScrap(
        part.id,
        weightMg: _mg!,
        stage: _stagesOf(
          part,
        ).where((stage) => stage.stageId == _stageId).firstOrNull,
        machineId: machineId == _noMachine ? null : machineId,
        machineName: _machinesFor(part)[machineId] ?? '',
      ),
    );
    if (!mounted || _error != null) return;
    _weight.clear();
    _weightFocus.requestFocus();
  }

  Widget _select({
    required String name,
    required String label,
    required int? value,
    required List<SearchableSelectOption<int>> options,
    required ValueChanged<int> onChanged,
    bool enabled = true,
    String? fieldText,
  }) => LabelledField(
    label: label,
    child: SearchableSelectField<int>(
      // Each part's own, so what was chosen for another is not kept.
      key: ValueKey<String>('scrap_${name}_${_partId}_$value'),
      tapTargetKey: ValueKey<String>('scrap_$name'),
      value: value,
      fieldEnabled: enabled && !_saving,
      fieldText: fieldText,
      dialogTitle: label,
      decoration: labelledFieldDecoration(hintText: 'Select'),
      options: options,
      onChanged: (chosen) {
        if (chosen != null) setState(() => onChanged(chosen));
      },
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.jobs,
    builder: (context, _) {
      final part = _part;
      final stages = _stagesOf(part);
      final unread = _weight.text.trim().isNotEmpty && _mg == null;
      return AlertDialog(
        backgroundColor: SoftErpTheme.cardSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text(
          'Add scrap',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: SoftErpTheme.textPrimary,
          ),
        ),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _select(
                  name: 'part',
                  label: 'Part',
                  value: _partId,
                  // Two orders can have a part of the same name.
                  fieldText: part == null || part.orderNo.isEmpty
                      ? null
                      : '${part.itemName} · ${part.orderNo}',
                  options: [
                    for (final job in widget.jobs.workOrders)
                      SearchableSelectOption<int>(
                        value: job.id,
                        label: job.itemName,
                        subtitle: [
                          job.orderNo,
                          job.clientName,
                        ].where((text) => text.isNotEmpty).join(' · '),
                        searchText:
                            '${job.itemName} ${job.orderNo} ${job.clientName} '
                            '${job.machineName}',
                      ),
                  ],
                  onChanged: _take,
                ),
                const SizedBox(height: 14),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _select(
                        name: 'stage',
                        label: 'Stage',
                        value: _stageId,
                        enabled: stages.isNotEmpty,
                        options: [
                          for (final stage in stages)
                            SearchableSelectOption<int>(
                              value: stage.stageId,
                              label: stage.name,
                            ),
                        ],
                        onChanged: (id) => _stageId = id,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _select(
                        name: 'machine',
                        label: 'Machine',
                        value: _machineId,
                        enabled: part != null,
                        options: [
                          for (final MapEntry(key: id, value: name)
                              in _machinesFor(part).entries)
                            SearchableSelectOption<int>(value: id, label: name),
                          const SearchableSelectOption<int>(
                            value: _noMachine,
                            label: 'No machine',
                          ),
                        ],
                        onChanged: (id) => _machineId = id,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                LabelledField(
                  label: 'Weight',
                  child: TextField(
                    key: const ValueKey<String>('scrap_weight'),
                    controller: _weight,
                    focusNode: _weightFocus,
                    autofocus: part != null,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                    decoration: labelledFieldDecoration(
                      hintText: '0',
                      errorText: unread ? 'A weight in kilograms.' : null,
                    ).copyWith(suffixText: 'kg'),
                    onChanged: (_) => setState(() => _error = null),
                    onSubmitted: (_) => _add(),
                  ),
                ),
                const SizedBox(height: 18),
                _recorded(part),
                if (_error case final error?) ...[
                  const SizedBox(height: 12),
                  Text(
                    error,
                    key: const ValueKey<String>('scrap_error'),
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.35,
                      fontWeight: FontWeight.w600,
                      color: SoftErpTheme.dangerText,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey<String>('scrap_close'),
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('Close', style: TextStyle(fontSize: 15)),
          ),
          FilledButton(
            key: const ValueKey<String>('scrap_save'),
            onPressed: _saving || !_ready ? null : _add,
            child: Text(
              _saving ? 'Saving…' : 'Add',
              style: const TextStyle(fontSize: 15),
            ),
          ),
        ],
      );
    },
  );

  /// What the part has so far, newest first, in a box that keeps its height.
  Widget _recorded(WorkOrderRecord? part) {
    final entries = part?.scrap.reversed.toList() ?? const <ScrapEntry>[];
    return LabelledField(
      label: entries.isEmpty
          ? 'Recorded'
          : 'Recorded · ${kilogramsText(part!.scrapMg)}',
      child: Container(
        height: 148,
        decoration: BoxDecoration(
          color: SoftErpTheme.sectionSurface,
          borderRadius: BorderRadius.circular(14),
        ),
        child: entries.isEmpty
            ? Center(
                child: Text(
                  'None yet',
                  style: TextStyle(
                    fontSize: 14,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              )
            : ListView(
                padding: const EdgeInsets.symmetric(vertical: 4),
                children: [for (final one in entries) _entry(part!, one)],
              ),
      ),
    );
  }

  Widget _entry(WorkOrderRecord part, ScrapEntry one) => Padding(
    padding: const EdgeInsets.only(left: 14, right: 4),
    child: Row(
      children: [
        SizedBox(
          width: 96,
          child: Text(
            kilogramsText(one.weightMg),
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: SoftErpTheme.textPrimary,
            ),
          ),
        ),
        Expanded(
          child: Text(
            [
              one.stageName,
              one.machineName,
            ].where((text) => text.isNotEmpty).join(' · '),
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
          ),
        ),
        IconButton(
          key: ValueKey<String>('scrap_take_back_${one.id}'),
          tooltip: one.id == 0 ? 'Waiting to be sent' : 'Take it back',
          onPressed: _saving || one.id == 0
              ? null
              : () =>
                    _write(() => widget.jobs.takeBackScrap(part.id, one.id)),
          icon: const Icon(Icons.undo_rounded, size: 20),
        ),
      ],
    ),
  );
}
