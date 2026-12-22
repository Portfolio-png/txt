import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/utils/quantity_shorthand.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../process_routes/data/process_route_service.dart';
import '../../../process_routes/domain/stage_pipeline.dart';
import '../../../units/domain/mass.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';
import 'cnc_job_dialogs.dart' show piecesLabel;
import 'pipeline_builder.dart';

TextStyle get _soft =>
    TextStyle(fontSize: 14, height: 1.35, color: SoftErpTheme.textSecondary);

/// What comes out of a pipeline's last stage. Not a stage: it is the pipeline
/// finished, so nobody ticks it or leaves it out.
const String kEndProduct = 'End product';

/// Why [stage] of [stages] cannot be left out or put back, or null when it
/// can.
String? stageFixedBecause(List<JobStage> stages, JobStage stage) {
  if (stage.seq <= JobStage.at(stages)) {
    return 'The part is already at or past this stage.';
  }
  if (!stage.isSkipped && stages.where((one) => !one.isSkipped).length == 1) {
    return 'An order goes through one stage at least.';
  }
  return null;
}

/// The ids left out of [stages] once [stage] is ticked or unticked.
Set<int> skippedAfter(List<JobStage> stages, JobStage stage) => {
  for (final one in stages)
    if (one.isSkipped != (one.stageId == stage.stageId)) one.stageId,
};

/// A pipeline's stages in order, the ones this order goes through, ending in
/// the end product. Behind its chevron each is ticked or not (owner,
/// 2026-12-14: "user can deselect any of this step then and there in order by
/// opening this pipeline by chevron").
class PipelineStages extends StatefulWidget {
  const PipelineStages({
    super.key,
    required this.name,
    required this.stages,
    required this.onSkipped,
    this.locked,
    this.scrapMg = const <int, int>{},
  });

  /// What its parts are found by, when several are on one screen.
  final String name;
  final List<JobStage> stages;

  /// Called with the id of every stage left out.
  final ValueChanged<Set<int>> onSkipped;

  /// Why nothing can be changed, or null when it can.
  final String? locked;

  /// The scrap made at each stage, by stage id, in milligrams.
  final Map<int, int> scrapMg;

  @override
  State<PipelineStages> createState() => _PipelineStagesState();
}

class _PipelineStagesState extends State<PipelineStages> {
  bool _open = false;

  void _toggle() => setState(() => _open = !_open);

  @override
  Widget build(BuildContext context) {
    final stages = widget.stages;
    final skipped = [
      for (final stage in stages)
        if (stage.isSkipped) stage.name,
    ];
    final over = JobStage.at(stages) > stages.length;
    final steps = <Widget>[
      for (final stage in stages)
        if (_open || !stage.isSkipped)
          _open
              ? _StageTick(
                  key: ValueKey<String>('${widget.name}_stage_${stage.name}'),
                  stage: stage,
                  fixed: widget.locked ?? stageFixedBecause(stages, stage),
                  onTick: () => widget.onSkipped(skippedAfter(stages, stage)),
                )
              : _StagePill(
                  name: stage.fullName,
                  isDone: stage.isDone,
                  isCurrent: stage.isCurrent,
                  place: stage.place.label,
                  scrapMg: widget.scrapMg[stage.stageId] ?? 0,
                ),
    ];
    final end = _StagePill(name: kEndProduct, isDone: over, isCurrent: false);
    final chevron = IconButton(
      key: ValueKey<String>('${widget.name}_open'),
      tooltip: _open
          ? 'Put the stages away'
          : skipped.isEmpty
          ? 'Choose the stages'
          : 'Choose the stages. Left out: ${skipped.join(', ')}',
      onPressed: _toggle,
      icon: Icon(
        _open
            ? Icons.keyboard_arrow_up_rounded
            : Icons.keyboard_arrow_down_rounded,
        size: 24,
        color: SoftErpTheme.textPrimary,
      ),
    );
    final content = Wrap(
      spacing: 4,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final step in steps) _Step(child: step),
        end,
      ],
    );
    return Material(
      color: SoftErpTheme.cardSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: SoftErpTheme.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        // Opened by a click anywhere on it; closed by its chevron, so a click
        // beside a tick does not put the ticks away.
        onTap: _open ? null : _toggle,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
          child: Row(
            children: [
              Expanded(child: content),
              const SizedBox(width: 8),
              chevron,
            ],
          ),
        ),
      ),
    );
  }
}

/// A stage and the arrow to the one after it.
class _Step extends StatelessWidget {
  const _Step({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(child: child),
      const SizedBox(width: 4),
      Icon(
        Icons.arrow_right_alt_rounded,
        size: 18,
        color: SoftErpTheme.textSecondary,
      ),
    ],
  );
}

class _StageTick extends StatelessWidget {
  const _StageTick({
    super.key,
    required this.stage,
    required this.fixed,
    required this.onTick,
  });

  final JobStage stage;
  final String? fixed;
  final VoidCallback onTick;

  @override
  Widget build(BuildContext context) {
    final on = !stage.isSkipped;
    final corners = BorderRadius.circular(20);
    final ink = on && fixed == null
        ? SoftErpTheme.textPrimary
        : SoftErpTheme.textSecondary;
    return Tooltip(
      message: fixed ?? '',
      child: Semantics(
        checked: on,
        enabled: fixed == null,
        label: stage.fullName,
        child: InkWell(
          onTap: fixed == null ? onTick : null,
          borderRadius: corners,
          child: ExcludeSemantics(
            child: Container(
              padding: const EdgeInsets.fromLTRB(8, 5, 12, 5),
              decoration: BoxDecoration(
                color: on ? SoftErpTheme.sectionSurface : Colors.transparent,
                borderRadius: corners,
                border: Border.all(color: SoftErpTheme.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    on
                        ? Icons.check_box_rounded
                        : Icons.check_box_outline_blank_rounded,
                    size: 20,
                    color: on && fixed == null ? SoftErpTheme.accentInk : ink,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      stage.fullName,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StagePill extends StatelessWidget {
  const _StagePill({
    required this.name,
    required this.isDone,
    required this.isCurrent,
    this.place = '',
    this.scrapMg = 0,
  });

  /// The machine and the bench it is done at.
  final String place;

  final int scrapMg;
  final String name;
  final bool isDone;
  final bool isCurrent;

  @override
  Widget build(BuildContext context) {
    final now = isCurrent;
    return Semantics(
      label:
          '$name, ${now
              ? 'now'
              : isDone
              ? 'finished'
              : 'to come'}${place.isEmpty ? '' : ', $place'}${scrapMg > 0 ? ', ${kilogramsText(scrapMg)} scrap' : ''}',
      child: ExcludeSemantics(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: now
                ? SoftErpTheme.infoBg
                : isDone
                ? SoftErpTheme.successBg
                : SoftErpTheme.sectionSurface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: now ? SoftErpTheme.infoText : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isDone) ...[
                Icon(
                  Icons.check_rounded,
                  size: 16,
                  color: SoftErpTheme.successText,
                ),
                const SizedBox(width: 4),
              ],
              Flexible(
                child: Text(
                  name,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: now ? FontWeight.w700 : FontWeight.w500,
                    color: now
                        ? SoftErpTheme.infoText
                        : isDone
                        ? SoftErpTheme.successText
                        : SoftErpTheme.textPrimary,
                  ),
                ),
              ),
              if (place.isNotEmpty) ...[
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    place,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                ),
              ],
              if (scrapMg > 0) ...[
                const SizedBox(width: 6),
                Text(
                  '${kilogramsText(scrapMg)} scrap',
                  style: TextStyle(
                    fontSize: 14,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Where one job is in its pipeline, and what moves it on: finish the stage
/// it is at, or put it at another. A job taken in before there were
/// pipelines is given one here.
class JobPipelineView extends StatelessWidget {
  const JobPipelineView({super.key, required this.job});

  final WorkOrderRecord job;

  Future<void> _move(BuildContext context, int seq) async {
    final jobs = context.read<WorkOrdersProvider>();
    final after = await jobs.moveToStage(job.id, seq);
    if (after != null || !context.mounted) return;
    showAppToast(
      context,
      jobs.errorMessage ?? 'The stage was not changed.',
      kind: AppToastKind.error,
    );
  }

  Future<void> _skip(BuildContext context, Set<int> stageIds) async {
    final jobs = context.read<WorkOrdersProvider>();
    final after = await jobs.skipStages(job.id, stageIds);
    if (after != null || !context.mounted) return;
    showAppToast(
      context,
      jobs.errorMessage ?? 'The stages were not changed.',
      kind: AppToastKind.error,
    );
  }

  /// Asks which pipeline, and gives it to the job.
  Future<void> _choose(BuildContext context) async {
    final jobs = context.read<WorkOrdersProvider>();
    final service = context.read<ProcessRouteService>();
    final List<StagePipeline> pipelines;
    try {
      pipelines = [
        for (final one in await service.pipelines())
          if (one.forOrders) one,
      ];
    } catch (_) {
      if (!context.mounted) return;
      showAppToast(
        context,
        'The pipelines could not be read: the server could not be reached. '
        'Try again.',
        kind: AppToastKind.error,
      );
      return;
    }
    if (!context.mounted) return;
    final chosen = await showDialog<StagePipeline>(
      context: context,
      builder: (context) => SimpleDialog(
        backgroundColor: SoftErpTheme.cardSurface,
        title: Text(
          'Which pipeline does ${job.itemName} go through?',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
        ),
        children: [
          for (final one in pipelines)
            SimpleDialogOption(
              key: ValueKey<String>('job_pipeline_option_${one.id}'),
              onPressed: () => Navigator.of(context).pop(one),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      one.name,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      one.orderStages().map((s) => s.stage.name).join(' › '),
                      style: _soft,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    if (chosen == null || !context.mounted) return;
    final after = await jobs.setPipeline(job.id, chosen);
    if (after != null || !context.mounted) return;
    showAppToast(
      context,
      jobs.errorMessage ?? 'The pipeline was not changed.',
      kind: AppToastKind.error,
    );
  }

  /// Since when the job has been at its stage, as a person says it.
  static String? _since(BuildContext context, JobStage stage) {
    final at = DateTime.tryParse(stage.startedAt ?? '')?.toLocal();
    if (at == null) return null;
    final day = MaterialLocalizations.of(context).formatShortMonthDay(at);
    return '$day, ${TimeOfDay.fromDateTime(at).format(context)}';
  }

  @override
  Widget build(BuildContext context) {
    const button = TextStyle(fontSize: 14);
    final saving = context.select<WorkOrdersProvider, bool>((p) => p.isSaving);
    if (job.stages.isEmpty) {
      return Wrap(
        spacing: 12,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('No pipeline on this part.', style: _soft),
          if (!job.isClosed)
            OutlinedButton(
              key: ValueKey<String>('job_pipeline_choose_${job.id}'),
              onPressed: saving ? null : () => _choose(context),
              child: const Text('Choose a pipeline', style: button),
            ),
        ],
      );
    }
    final now = job.currentStage;
    final since = now == null ? null : _since(context, now);
    final finished = job.pipelineFinished;
    final going = [
      for (final stage in job.stages)
        if (!stage.isSkipped) stage,
    ];
    return Column(
      key: ValueKey<String>('job_pipeline_${job.id}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PipelineStages(
          // Each part's own: another part's is not open because this one was.
          key: ValueKey<int>(job.id),
          name: 'job_pipeline_${job.id}',
          stages: job.stages,
          scrapMg: {
            for (final stage in job.stages)
              stage.stageId: job.scrapMgAt(stage.stageId),
          },
          locked: job.isClosed
              ? 'This job is ${job.status.label.toLowerCase()}, so its stages '
                    'stay as they were.'
              : null,
          onSkipped: (ids) {
            if (!saving) _skip(context, ids);
          },
        ),
        const SizedBox(height: 8),
        // A job kept as lots moves by its pieces, on its drawing (doc 21 P4):
        // how far they are, not one stage at a time.
        if (job.lots case final lots?)
          Tooltip(
            message: 'Press a stage, a split or a decision on the drawing '
                'to move its pieces',
            child: Text(
              [
                '${formatIndianNumber(job.completedQty)} of '
                    '${piecesLabel(job.targetQty)} made',
                if (job.scrapQty > 0)
                  '${formatIndianNumber(job.scrapQty)} scrapped',
                if (lots.entered == 0) 'Comes in when the draft is taken on',
              ].join(' · '),
              key: ValueKey<String>('job_lots_${job.id}'),
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: SoftErpTheme.textPrimary,
              ),
            ),
          )
        else
        Wrap(
          spacing: 12,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (!job.isClosed) ...[
              if (!finished)
                FilledButton.tonal(
                  key: ValueKey<String>('job_pipeline_next_${job.id}'),
                  onPressed: saving
                      ? null
                      : () => _move(context, (now?.seq ?? 0) + 1),
                  child: Text(
                    now == null
                        ? 'Start ${going.first.name}'
                        : 'Finish ${now.name}',
                    style: button,
                  ),
                ),
              PopupMenuButton<int>(
                key: ValueKey<String>('job_pipeline_move_${job.id}'),
                tooltip: 'Put it at another stage',
                enabled: !saving,
                onSelected: (seq) => _move(context, seq),
                itemBuilder: (_) => [
                  for (final stage in going)
                    PopupMenuItem<int>(
                      value: stage.seq,
                      enabled: !stage.isCurrent,
                      child: Text(
                        stage.isCurrent
                            ? '${stage.fullName} (now)'
                            : stage.fullName,
                        style: const TextStyle(fontSize: 15),
                      ),
                    ),
                ],
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Move to',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: SoftErpTheme.accentInk,
                        ),
                      ),
                      Icon(
                        Icons.arrow_drop_down_rounded,
                        color: SoftErpTheme.accentInk,
                      ),
                    ],
                  ),
                ),
              ),
            ],
            Text(
              finished
                  ? 'Every stage is finished.'
                  : now == null
                  ? 'Starts when the draft is taken on.'
                  : since == null
                  ? 'At ${now.name}'
                  : 'At ${now.name} since $since',
              style: _soft,
            ),
          ],
        ),
        JobDrawing(key: ValueKey<String>('job_drawing_${job.id}'), job: job),
      ],
    );
  }
}

/// A job's way drawn on the version of its pipeline it was taken on (doc 21
/// P3), opened under its stages, read only.
class JobDrawing extends StatefulWidget {
  const JobDrawing({super.key, required this.job});

  final WorkOrderRecord job;

  @override
  State<JobDrawing> createState() => _JobDrawingState();
}

class _JobDrawingState extends State<JobDrawing> {
  // A job kept as lots is moved on its drawing (doc 21 P4): open from the
  // start.
  late bool _open = widget.job.keptAsLots;

  /// Sends a change to the job's pieces; answers why it was refused.
  Future<String?> _moveLots(LotAction action) async {
    final jobs = context.read<WorkOrdersProvider>();
    final after = await jobs.moveLots(widget.job.id, action);
    return after == null ? (jobs.errorMessage ?? 'That was not saved.') : null;
  }

  @override
  Widget build(BuildContext context) {
    final job = widget.job;
    final version = job.pipelineVersion;
    final drawn =
        job.pipelineId != null &&
        version != null &&
        job.stages.any((stage) => stage.nodeKey.isNotEmpty);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Tooltip(
          message: drawn
              ? '${job.pipelineName}, v$version, as this order was taken'
              : 'Taken before pipelines had versions: only its stages are kept',
          child: TextButton.icon(
            key: ValueKey<String>('job_drawing_toggle_${job.id}'),
            onPressed: drawn ? () => setState(() => _open = !_open) : null,
            icon: Icon(
              _open ? Icons.expand_less_rounded : Icons.account_tree_rounded,
              size: 18,
            ),
            label: Text(
              _open ? 'Hide Drawing' : 'Show Drawing',
              style: const TextStyle(fontSize: 14),
            ),
          ),
        ),
        if (_open && drawn)
          SizedBox(
            height: 520,
            child: PipelineBuilder.forJob(
              // Moved on or left out: drawn again with its marks.
              key: ValueKey<String>('${job.pipelineId}:$version'),
              pipeline: StagePipeline(
                id: job.pipelineId!,
                name: job.pipelineName,
                stages: const <PipelineStage>[],
              ),
              version: version,
              stages: job.stages,
              lots: job.lots,
              onLots: job.isClosed ? null : _moveLots,
            ),
          ),
      ],
    );
  }
}
