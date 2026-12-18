import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/labelled_field.dart';
import '../../../../core/widgets/soft_master_data.dart';
import '../../../process_routes/data/process_route_service.dart';
import '../../../process_routes/domain/stage_pipeline.dart';
import '../../domain/work_order_models.dart';
import '../widgets/pipeline_flowchart.dart';
import '../widgets/pipeline_writer.dart';

/// The pipelines an order can go through, as a master (owner, 2026-12-15:
/// "give pipeline tab in masters"): all of them at the left, and the one
/// chosen at the right, its name and its stages changed right there. The same
/// pipelines New Order offers. Drawn as a flowchart, each stage with what it
/// is done with (owner, 2026-12-17).
class OrderPipelinesScreen extends StatefulWidget {
  const OrderPipelinesScreen({super.key, this.machines = _none});

  /// The machines a stage can be done with, as they are when it is asked.
  final List<OrderMachine> Function() machines;

  static List<OrderMachine> _none() => const <OrderMachine>[];

  /// Ctrl+N: told to the screen that is open, which starts a new one.
  static final ValueNotifier<int> newAsked = ValueNotifier<int>(0);

  @override
  State<OrderPipelinesScreen> createState() => _OrderPipelinesScreenState();
}

class _OrderPipelinesScreenState extends State<OrderPipelinesScreen> {
  /// The pipeline being made, among [_drafts].
  static const int _new = 0;

  /// Null until they are read.
  List<StagePipeline>? _pipelines;
  bool _failed = false;
  int? _chosen;

  /// Delete was pressed once; the next press does it.
  bool _sure = false;

  /// What is being written, by pipeline: looking at another one loses nothing.
  final Map<int, PipelineDraft> _drafts = <int, PipelineDraft>{};
  final FocusNode _nameFocus = FocusNode(debugLabel: 'pipeline_name');
  final FocusNode _stageFocus = FocusNode(debugLabel: 'pipeline_new_stage');

  ProcessRouteService get _service => context.read<ProcessRouteService>();

  @override
  void initState() {
    super.initState();
    OrderPipelinesScreen.newAsked.addListener(_startNew);
    unawaited(_load());
  }

  @override
  void dispose() {
    OrderPipelinesScreen.newAsked.removeListener(_startNew);
    for (final draft in _drafts.values) {
      draft.dispose();
    }
    _nameFocus.dispose();
    _stageFocus.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    try {
      final read = await _service.pipelines();
      if (!mounted) return;
      setState(() {
        _pipelines = read;
        _failed = false;
        // Only what was changed here is kept; the rest is drawn as read.
        for (final id in _drafts.keys.toList()) {
          final draft = _drafts[id]!;
          if (id == _new || draft.busy) continue;
          final now = read.where((one) => one.id == id).firstOrNull;
          if (now != null && draft.changed) {
            draft.readAgain(now);
          } else {
            _drafts.remove(id);
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => draft.dispose(),
            );
          }
        }
        if (_chosen != _new && !read.any((one) => one.id == _chosen)) {
          _chosen = read.firstOrNull?.id;
        }
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  PipelineDraft? get _draft {
    final id = _chosen;
    if (id == null) return null;
    final there = _drafts[id];
    if (there != null) return there;
    final before = _pipelines?.where((one) => one.id == id).firstOrNull;
    if (before == null && id != _new) return null;
    return _drafts[id] = PipelineDraft(before: before)..addListener(_changed);
  }

  void _choose(int id) => setState(() {
    _chosen = id;
    _sure = false;
  });

  void _startNew() {
    _choose(_new);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _nameFocus.requestFocus();
    });
  }

  void _putAway(int id) {
    final draft = _drafts.remove(id);
    _sure = false;
    if (id == _new) _chosen = _pipelines?.firstOrNull?.id;
    setState(() {});
    // Its fields are still on screen until the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => draft?.dispose());
  }

  Future<void> _save(int id, PipelineDraft draft) async {
    final saved = await draft.save(_service);
    if (saved == null || !mounted) return;
    _putAway(id);
    _chosen = saved.id;
    await _load();
    if (mounted) {
      showAppToast(context, '${saved.name} saved.', kind: AppToastKind.success);
    }
  }

  /// The pipeline being made the default, while the server is asked.
  int? _defaulting;

  /// Makes [id] the one New Order starts with, straight from the list.
  Future<void> _makeDefault(int id) async {
    setState(() => _defaulting = id);
    try {
      final made = await _service.makeDefaultPipeline(id);
      await _load();
      if (mounted) {
        showAppToast(
          context,
          'New orders now use ${made.name}.',
          kind: AppToastKind.success,
        );
      }
    } catch (error) {
      if (mounted) {
        showAppToast(context, '$error', kind: AppToastKind.error);
      }
    } finally {
      if (mounted) setState(() => _defaulting = null);
    }
  }

  Future<void> _delete(int id, PipelineDraft draft) async {
    if (!_sure) return setState(() => _sure = true);
    final gone = await draft.delete(_service);
    if (!gone || !mounted) return;
    _putAway(id);
    await _load();
  }

  @override
  Widget build(BuildContext context) => SoftMasterDataPage(
    title: 'Pipelines',
    action: AppButton(
      key: const ValueKey<String>('pipelines_new'),
      label: 'New Pipeline',
      icon: Icons.add,
      onPressed: _startNew,
    ),
    toolbar: const SizedBox.shrink(),
    body: _body(),
  );

  Widget _body() {
    final all = _pipelines;
    if (all == null) {
      return Center(
        child: _failed
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'The server could not be reached.',
                    style: TextStyle(
                      fontSize: 14,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                  TextButton(
                    key: const ValueKey<String>('pipelines_retry'),
                    onPressed: _load,
                    child: const Text(
                      'Try again',
                      style: TextStyle(fontSize: 14),
                    ),
                  ),
                ],
              )
            : const CircularProgressIndicator(strokeWidth: 2),
      );
    }
    final draft = _draft;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 320,
            child: Material(
              type: MaterialType.transparency,
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  for (final one in all)
                    _row(
                      id: one.id,
                      name: one.name,
                      stages: one.stages.length,
                      isDefault: one.isDefault,
                    ),
                  if (_drafts.containsKey(_new))
                    _row(id: _new, name: 'New pipeline', stages: 0),
                ],
              ),
            ),
          ),
          VerticalDivider(width: 1, color: SoftErpTheme.border),
          Expanded(
            child: draft == null
                ? const SizedBox.shrink()
                : Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      // Wide enough for what hangs off the stages.
                      constraints: const BoxConstraints(maxWidth: 1040),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(28, 22, 28, 20),
                        child: KeyedSubtree(
                          key: ObjectKey(draft),
                          child: _writing(_chosen!, draft),
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _row({
    required int id,
    required String name,
    required int stages,
    bool isDefault = false,
  }) {
    final chosen = id == _chosen;
    final unsaved = _drafts[id]?.changed ?? false;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: chosen ? SoftErpTheme.accentSurface : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          key: ValueKey<String>('pipelines_row_$name'),
          onTap: () => _choose(id),
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: SoftErpTheme.textPrimary,
                        ),
                      ),
                      Text(
                        unsaved || id == _new
                            ? 'Not saved'
                            : stages == 1
                            ? '1 stage'
                            : '$stages stages',
                        style: TextStyle(
                          fontSize: 14,
                          color: SoftErpTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (id != _new)
                  _defaulting == id
                      ? const Padding(
                          padding: EdgeInsets.all(10),
                          child: SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : IconButton(
                          key: ValueKey<String>('pipelines_default_$name'),
                          tooltip: isDefault
                              ? 'Default: new orders use this one'
                              : 'Make default',
                          onPressed: isDefault || _defaulting != null
                              ? null
                              : () => _makeDefault(id),
                          icon: Icon(
                            isDefault
                                ? Icons.star_rounded
                                : Icons.star_outline_rounded,
                            size: 22,
                            color: isDefault
                                ? SoftErpTheme.accentInk
                                : SoftErpTheme.textSecondary,
                          ),
                        ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _nameField(PipelineDraft draft) => LabelledField(
    label: 'Pipeline Name',
    child: TextField(
      key: const ValueKey<String>('pipeline_name'),
      controller: draft.name,
      focusNode: _nameFocus,
      style: const TextStyle(fontSize: 16),
      decoration: labelledFieldDecoration(
        hintText: 'What to call it',
        errorText: draft.error,
        suffix: PipelineDefaultStar(writing: draft),
      ).copyWith(errorStyle: const TextStyle(fontSize: 14)),
      onEditingComplete: () {},
      onSubmitted: (_) => _stageFocus.requestFocus(),
    ),
  );

  Widget _writing(int id, PipelineDraft draft) {
    final missing = draft.missing;
    final why = missing.isNotEmpty
        ? 'Add ${missing.join(' and ')}'
        : !draft.changed
        ? 'Nothing has been changed'
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 564),
            child: _nameField(draft),
          ),
        ),
        const SizedBox(height: 18),
        Expanded(
          child: Align(
            alignment: Alignment.topLeft,
            child: PipelineFlowchart(
              writing: draft,
              stageFocus: _stageFocus,
              machines: widget.machines,
            ),
          ),
        ),
        Row(
          children: [
            if (id != _new)
              Tooltip(
                message: draft.wasDefault
                    ? 'New orders use this one. Make another the one they use '
                          'first'
                    : 'Orders already going through it keep their stages',
                child: AppButton(
                  key: const ValueKey<String>('pipeline_delete'),
                  label: _sure ? 'Delete it?' : 'Delete',
                  variant: AppButtonVariant.secondary,
                  onPressed: draft.busy || draft.wasDefault
                      ? null
                      : () => _delete(id, draft),
                ),
              ),
            const Spacer(),
            if (id == _new || draft.changed) ...[
              AppButton(
                key: const ValueKey<String>('pipeline_cancel'),
                label: 'Cancel',
                variant: AppButtonVariant.secondary,
                onPressed: draft.busy ? null : () => _putAway(id),
              ),
              const SizedBox(width: 10),
            ],
            Tooltip(
              message: why ?? '',
              child: AppButton(
                key: const ValueKey<String>('pipeline_save'),
                label: 'Save Pipeline',
                isLoading: draft.busy,
                onPressed: draft.busy || why != null
                    ? null
                    : () => _save(id, draft),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
