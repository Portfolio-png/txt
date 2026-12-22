import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/labelled_field.dart';
import '../../../../core/widgets/searchable_select.dart';
import '../../../process_routes/data/process_route_service.dart';
import '../../../process_routes/domain/stage_pipeline.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';
import 'cnc_order_part_panel.dart';
import 'pipeline_tree.dart';
import 'pipeline_writer.dart';

/// A row of the list: a pipeline by its id, or an earlier order by the id of
/// the job its stages are read off.
typedef _Pick = ({bool order, int id});

/// The row that starts a new pipeline, called what was searched for.
const _Pick _new = (order: false, id: -1);

/// The pipeline an order being written goes through (owner, 2026-12-14: "add
/// a pipeline while entering the order, and there will be a standard or a
/// default pipeline that will be used"). The default one is chosen already;
/// another can be, and a stage this order does not need is left out in the
/// line below, where each is given its machine and its bench. An earlier order can be chosen by its number instead: this one
/// then goes through what that one does (owner: "rather than manually
/// unchecking every node").
///
/// One is made or changed right here: the field becomes its name and the line
/// below its stages.
class OrderPipelinePicker extends StatefulWidget {
  const OrderPipelinePicker({
    super.key,
    required this.service,
    required this.choice,
    this.machines = _none,
    this.earlier = const <OrderPipeline>[],
  });

  final ProcessRouteService service;

  /// The way the part being written goes. Its pipeline is null until the
  /// pipelines are read; saved like that, the server gives it the default one.
  final PipelineChoice choice;

  static List<OrderMachine> _none() => const <OrderMachine>[];

  /// The machines a stage can be given, as they are when it is asked.
  final List<OrderMachine> Function() machines;

  /// What earlier orders go through, newest first.
  final List<OrderPipeline> earlier;

  @override
  State<OrderPipelinePicker> createState() => _OrderPipelinePickerState();
}

class _OrderPipelinePickerState extends State<OrderPipelinePicker> {
  final FocusNode _nameFocus = FocusNode(debugLabel: 'pipeline_name');
  final FocusNode _stageFocus = FocusNode(debugLabel: 'pipeline_new_stage');

  List<StagePipeline> _pipelines = const <StagePipeline>[];
  bool _failed = false;

  /// What was searched for when a new one was asked for there.
  String _asked = '';

  /// Delete was pressed once; the next press does it.
  bool _sure = false;

  PipelineChoice get _draft => widget.choice;
  PipelineDraft? _wrote;

  @override
  void initState() {
    super.initState();
    _wrote = _draft.writing;
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant OrderPipelinePicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Saved from here or with the order: the list has changed either way.
    if (_wrote != null && _draft.writing == null) unawaited(_load());
    if (!identical(_wrote, _draft.writing)) _sure = false;
    _wrote = _draft.writing;
  }

  @override
  void dispose() {
    _nameFocus.dispose();
    _stageFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      // Only what an order can go through today (doc 21 P3 brings the rest).
      final read = [
        for (final one in await widget.service.pipelines())
          if (one.forOrders) one,
      ];
      if (!mounted) return;
      setState(() {
        _pipelines = read;
        _failed = false;
      });
      // An order's own stages stand until another one is chosen.
      if (read.isEmpty || _draft.likeOrder != null) return;
      final wanted = _draft.pipeline?.id;
      _draft.choosePipeline(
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

  /// Makes a pipeline, or changes [before], in place of the field. The
  /// keyboard goes to its name, or to its stages when it was named already.
  void _write(StagePipeline? before, {String name = ''}) {
    _draft.write(before, name: name);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _draft.writing == null) return;
      (name.trim().isEmpty ? _nameFocus : _stageFocus).requestFocus();
    });
  }

  Future<void> _delete(PipelineDraft writing) async {
    if (!_sure) return setState(() => _sure = true);
    final gone = await writing.delete(widget.service);
    if (gone && mounted && identical(writing, _draft.writing)) {
      _draft.stopWriting();
    }
  }

  /// What is chosen: with a stage left out, how many of its stages this order
  /// goes through.
  String _inField(StagePipeline one) {
    final path = one.orderStages(_draft.choices);
    final all = path.length;
    final going = path
        .where((s) => !_draft.skipStageIds.contains(s.stage.stageId))
        .length;
    final name = _draft.likeOrder?.orderNo ?? one.name;
    return going == all
        ? '$name · ${_stages(all)}'
        : '$name · $going of ${_stages(all)}';
  }

  static String _stages(int n) => n == 1 ? '1 stage' : '$n stages';

  SearchableSelectOption<_Pick> _row(StagePipeline one) =>
      SearchableSelectOption<_Pick>(
        value: (order: false, id: one.id),
        label: one.name,
        subtitle: _stages(one.orderStages().length),
        searchText: one.name,
        section: 'Pipelines',
      );

  SearchableSelectOption<_Pick> _orderRow(OrderPipeline one) =>
      SearchableSelectOption<_Pick>(
        value: (order: true, id: one.jobId),
        label: one.label,
        subtitle: one.made.isEmpty ? one.summary : one.made,
        detail: one.made.isEmpty ? null : one.summary,
        searchText: one.searchText,
        section: 'Orders',
      );

  OrderPipeline? _orderOf(_Pick pick) => pick.order
      ? widget.earlier.where((one) => one.jobId == pick.id).firstOrNull
      : null;

  void _take(_Pick? pick) {
    if (pick == null) return;
    if (pick == _new) return _write(null, name: _asked);
    final order = _orderOf(pick);
    if (order != null) return _draft.chooseOrder(order);
    for (final one in _pipelines) {
      if (one.id == pick.id) return _draft.choosePipeline(one);
    }
  }

  Widget _which(StagePipeline chosen) {
    final order = _draft.likeOrder;
    return SearchableSelectField<_Pick>(
      key: const ValueKey<String>('order_pipeline_field'),
      tapTargetKey: const ValueKey<String>('order_pipeline_field'),
      value: order == null
          ? (order: false, id: chosen.id)
          : (order: true, id: order.jobId),
      fieldText: _inField(chosen),
      decoration: labelledFieldDecoration(hintText: 'Select'),
      dialogTitle: 'Pipeline',
      searchHintText: 'Search part, order, client or machine',
      filters: [
        SearchableSelectFilter<_Pick>(
          name: 'Machine',
          of: (pick) => _orderOf(pick)?.machines ?? const <int, String>{},
          whyNone: 'No earlier order has been given to a machine yet',
        ),
        // Filled by the scans at the machines (doc 19): until then nothing
        // says who worked on an order, only which login wrote it down.
        SearchableSelectFilter<_Pick>(
          name: 'Worker',
          of: (_) => const <Object, String>{},
          whyNone: 'Workers show here once they scan the machines they work on',
        ),
      ],
      options: [
        for (final one in _pipelines) _row(one),
        // Just made, and the list not read again yet.
        if (order == null && !_pipelines.any((one) => one.id == chosen.id))
          _row(chosen),
        for (final one in widget.earlier) _orderRow(one),
      ],
      canCreateOption: (query, options) =>
          !options.any((option) => option.matchesQuery(query)),
      createOptionLabelBuilder: (query) => 'New pipeline "$query"',
      // Closes the list; the pipeline is then made in the form.
      onCreateOption: (query) async {
        _asked = query;
        return SearchableSelectOption<_Pick>(value: _new, label: query);
      },
      onChanged: _take,
    );
  }

  // --- where a stage is done -----------------------------------------------

  StagePlace _placeOf(JobStage stage) =>
      _draft.places[stage.stageId] ?? const StagePlace();

  void _say(BuildContext at, String what) {
    if (at.mounted) showAppToast(at, what, kind: AppToastKind.error);
  }

  Future<void> _place(BuildContext at, JobStage stage, {required bool bench}) =>
      bench ? _placeAtBench(at, stage) : _placeOnMachine(at, stage);

  Future<void> _placeOnMachine(BuildContext at, JobStage stage) async {
    final machines = widget.machines();
    final picked = await showSearchableSelectDialog<int>(
      context: at,
      title: 'Machine',
      searchHintText: 'Search machine',
      emptyText: machines.isEmpty ? 'No machines yet' : 'No such machine',
      minWidth: 320,
      selectedValue: _placeOf(stage).machineId,
      options: [
        for (final one in machines)
          SearchableSelectOption<int>(
            value: one.id,
            label: one.name,
            subtitle: [
              one.kind,
              if (!one.takesWork) one.statusLabel,
            ].where((part) => part.isNotEmpty).join(' · '),
            searchText: '${one.name} ${one.kind}',
          ),
      ],
    );
    if (picked == null || !mounted) return;
    final one = machines.firstWhere((m) => m.id == picked.value);
    if (!one.takesWork && at.mounted) {
      return _say(at, '${one.name}: ${one.statusLabel.toLowerCase()}.');
    }
    _draft.place(stage.stageId, _placeOf(stage).onMachine(one.id, one.name));
  }

  /// A bench is a name: one that is not there yet is made by typing it.
  Future<void> _placeAtBench(BuildContext at, JobStage stage) async {
    final jobs = context.read<WorkOrdersProvider>();
    final List<OrderBench> benches;
    try {
      benches = await jobs.benches();
    } catch (error) {
      if (at.mounted) _say(at, _why(error));
      return;
    }
    if (!at.mounted) return;
    final picked = await showSearchableSelectDialog<int>(
      context: at,
      title: 'Bench',
      searchHintText: benches.isEmpty ? 'Name a bench' : 'Search or name one',
      emptyText: 'No benches yet',
      minWidth: 320,
      selectedValue: _placeOf(stage).benchId,
      options: [
        for (final one in benches)
          SearchableSelectOption<int>(value: one.id, label: one.name),
      ],
      createOptionLabelBuilder: (name) => 'New bench "$name"',
      onCreateOption: (name) async {
        try {
          final made = await jobs.createBench(name);
          return SearchableSelectOption<int>(value: made.id, label: made.name);
        } catch (error) {
          if (at.mounted) _say(at, _why(error));
          return null;
        }
      },
      onDeleteOption: (option) async {
        try {
          await jobs.deleteBench(option.value);
          for (final MapEntry(key: id, value: place)
              in _draft.places.entries.toList()) {
            if (place.benchId == option.value) {
              _draft.place(id, place.atBench(null, ''));
            }
          }
          return true;
        } catch (error) {
          if (at.mounted) _say(at, _why(error));
          return false;
        }
      },
    );
    if (picked == null || !mounted) return;
    _draft.place(
      stage.stageId,
      _placeOf(stage).atBench(picked.value, picked.label),
    );
  }

  static String _why(Object error) =>
      error is StateError ? error.message : 'The server could not be reached.';

  void _unplace(JobStage stage, {required bool bench}) => _draft.place(
    stage.stageId,
    bench
        ? _placeOf(stage).atBench(null, '')
        : _placeOf(stage).onMachine(null, ''),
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

  Widget _choosing() {
    final chosen = _draft.pipeline;
    // The pipeline as it is kept, never an order's copy of it: that may be
    // older, and saving it would put the old stages back for everybody.
    final kept = _pipelines.where((one) => one.id == chosen?.id).firstOrNull;
    return LabelledField(
      label: 'Pipeline',
      actions: [
        FieldNameButton(
          key: const ValueKey<String>('order_pipeline_edit'),
          label: 'Edit',
          icon: CupertinoIcons.pencil,
          tooltip: kept != null
              ? 'Change ${kept.name} for all orders'
              : chosen == null
              ? 'No pipeline is chosen yet'
              : '${chosen.name} is not kept any more; only '
                    '${_draft.likeOrder?.orderNo ?? 'this order'} has it',
          onPressed: kept == null ? null : () => _write(kept),
        ),
        FieldNameButton(
          key: const ValueKey<String>('order_pipeline_new'),
          label: 'New',
          icon: CupertinoIcons.add,
          tooltip: 'New pipeline',
          onPressed: () => _write(null),
        ),
      ],
      child: chosen == null ? _unread() : _which(chosen),
    );
  }

  Widget _naming(PipelineDraft writing) {
    final changing = writing.before != null;
    final missing = writing.missing;
    return LabelledField(
      label: changing ? 'Edit Pipeline' : 'New Pipeline',
      actions: [
        if (changing)
          FieldNameButton(
            key: const ValueKey<String>('pipeline_delete'),
            label: _sure ? 'Delete it?' : 'Delete',
            icon: CupertinoIcons.trash,
            tooltip: writing.wasDefault
                ? 'New orders use this one. Make another the one they use '
                      'first'
                : 'Orders already going through it keep their stages',
            onPressed: writing.busy || writing.wasDefault
                ? null
                : () => _delete(writing),
          ),
        FieldNameButton(
          key: const ValueKey<String>('pipeline_cancel'),
          label: 'Cancel',
          icon: CupertinoIcons.xmark,
          tooltip: changing ? 'Leave it as it was' : 'Do without it',
          onPressed: writing.busy ? null : _draft.stopWriting,
        ),
        FieldNameButton(
          key: const ValueKey<String>('pipeline_save'),
          label: writing.busy ? 'Saving…' : 'Save',
          icon: CupertinoIcons.checkmark,
          tooltip: missing.isEmpty
              ? 'Keep it for other orders too'
              : 'Add ${missing.join(' and ')}',
          onPressed: writing.busy || missing.isNotEmpty
              ? null
              : () => _draft.keepWritten(widget.service),
        ),
      ],
      child: TextField(
        key: const ValueKey<String>('pipeline_name'),
        controller: writing.name,
        focusNode: _nameFocus,
        style: const TextStyle(fontSize: 16),
        decoration: labelledFieldDecoration(
          hintText: 'What to call it',
          errorText: writing.error,
          suffix: PipelineDefaultStar(writing: writing),
        ).copyWith(errorStyle: const TextStyle(fontSize: 14)),
        onEditingComplete: () {},
        onSubmitted: (_) => _stageFocus.requestFocus(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final writing = _draft.writing;
    final chosen = _draft.pipeline;
    return LayoutBuilder(
      builder: (context, box) {
        final fits = box.hasBoundedHeight;
        final line = writing != null
            ? PipelineWriter(
                key: ObjectKey(writing),
                writing: writing,
                stageFocus: _stageFocus,
                fits: fits,
              )
            : chosen == null
            ? null
            : PipelineTree(
                key: ValueKey<int>(chosen.id),
                name: 'order_pipeline',
                stages: JobStage.of(
                  chosen,
                  skip: _draft.skipStageIds,
                  places: _draft.places,
                  choices: _draft.choices,
                ),
                // Each decision made with the order is chosen on the
                // stage its way starts with (doc 21 P3).
                ways: {
                  for (final one in chosen.orderStages(_draft.choices))
                    one.stage.stageId: ?one.ways,
                },
                onWay: _draft.chooseWay,
                onPlace: _place,
                onUnplace: _unplace,
                onMaterial: (stage, from) =>
                    _draft.place(stage.stageId, StagePlace(material: from)),
                onSkipped: (ids) {
                  _draft.skipStageIds = ids;
                  _draft.changed();
                },
                fits: fits,
              );
        final all = Column(
          key: const ValueKey<String>('order_pipeline_section'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            writing == null ? _choosing() : _naming(writing),
            if (line != null) fits ? Flexible(child: line) : line,
          ],
        );
        // Esc puts away the pipeline, not the whole order with it.
        return CallbackShortcuts(
          bindings: {
            if (writing != null && !writing.busy)
              const SingleActivator(LogicalKeyboardKey.escape):
                  _draft.stopWriting,
          },
          child: all,
        );
      },
    );
  }
}
