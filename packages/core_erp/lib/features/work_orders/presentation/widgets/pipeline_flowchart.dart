import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/labelled_field.dart';
import '../../../../core/widgets/searchable_select.dart';
import '../../../process_routes/domain/stage_pipeline.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';
import 'job_pipeline.dart' show kEndProduct;
import 'pipeline_tree.dart' show PipelineScroll;
import 'pipeline_writer.dart';

/// A pipeline being written, drawn as a flowchart (owner, 2026-12-17: "this
/// can be a flowchart. It doesn't necessarily have to be a tree structure";
/// the look only: the stages still go one after another). Each stage is a box
/// with an arrow down to the next. What it is done with hangs off its side,
/// and its + adds a machine, a bench or anything else ("the user will create
/// it themselves").
class PipelineFlowchart extends StatefulWidget {
  const PipelineFlowchart({
    super.key,
    required this.writing,
    required this.stageFocus,
    this.machines = _none,
  });

  final PipelineDraft writing;

  /// The keyboard on the stage being typed.
  final FocusNode stageFocus;

  /// The machines a stage can be done with, as they are when it is asked.
  final List<OrderMachine> Function() machines;

  static List<OrderMachine> _none() => const <OrderMachine>[];

  static const double boxWidth = 280;
  static const double boxHeight = 52;

  @override
  State<PipelineFlowchart> createState() => _PipelineFlowchartState();
}

class _PipelineFlowchartState extends State<PipelineFlowchart> {
  static const double _branch = 32;
  static const double _chip = 38;

  final ScrollController _scroll = ScrollController();
  final TextEditingController _other = TextEditingController();
  final FocusNode _otherFocus = FocusNode(debugLabel: 'stage_use_other');

  /// The stage whose + is open: Machine, Bench or Other to choose.
  String? _adding;

  /// Other was chosen there: its name is being typed.
  bool _naming = false;

  PipelineDraft get _writing => widget.writing;

  @override
  void dispose() {
    _scroll.dispose();
    _other.dispose();
    _otherFocus.dispose();
    super.dispose();
  }

  /// Adds the stage typed and stays there for the next one, in sight.
  void _addStage() {
    _writing.addStage();
    widget.stageFocus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _open(String stage) => setState(() {
    _adding = stage;
    _naming = false;
    _other.clear();
  });

  void _close() => setState(() {
    _adding = null;
    _naming = false;
    _other.clear();
  });

  void _say(BuildContext at, Object error) {
    showAppToast(
      at,
      error is StateError ? error.message : 'The server could not be reached.',
      kind: AppToastKind.error,
    );
  }

  Future<void> _pickMachine(BuildContext at, String stage) async {
    final machines = widget.machines();
    final picked = await showSearchableSelectDialog<int>(
      context: at,
      title: 'Machine',
      searchHintText: 'Search machine',
      emptyText: machines.isEmpty ? 'No machines yet' : 'No such machine',
      minWidth: 320,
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
    if (_writing.addUse(stage, StageUse.machine(picked.value, picked.label))) {
      _close();
    }
  }

  /// A bench is a name: one that is not there yet is made by typing it.
  Future<void> _pickBench(BuildContext at, String stage) async {
    final jobs = context.read<WorkOrdersProvider>();
    final List<OrderBench> benches;
    try {
      benches = await jobs.benches();
    } catch (error) {
      if (at.mounted) _say(at, error);
      return;
    }
    if (!at.mounted) return;
    final picked = await showSearchableSelectDialog<int>(
      context: at,
      title: 'Bench',
      searchHintText: benches.isEmpty ? 'Name a bench' : 'Search or name one',
      emptyText: 'No benches yet',
      minWidth: 320,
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
          if (at.mounted) _say(at, error);
          return null;
        }
      },
    );
    if (picked == null || !mounted) return;
    if (_writing.addUse(stage, StageUse.bench(picked.value, picked.label))) {
      _close();
    }
  }

  void _nameOther(String stage) {
    final name = _other.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (name.isEmpty) return;
    if (_writing.addUse(stage, StageUse.other(name))) {
      _close();
    } else {
      _otherFocus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final stages = _writing.stages;
    return PipelineScroll(
      controller: _scroll,
      fits: true,
      slivers: [
        SliverReorderableList(
          key: const ValueKey<String>('pipeline_stages'),
          itemCount: stages.length,
          onReorder: _writing.moveStage,
          proxyDecorator: (_, i, _) => Align(
            alignment: Alignment.topLeft,
            child: Material(
              color: Colors.transparent,
              elevation: 6,
              borderRadius: BorderRadius.circular(12),
              child: _box(stages[i], lifted: true),
            ),
          ),
          itemBuilder: (context, i) => _stage(i, stages[i]),
        ),
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _nextStage(),
              if (_writing.stageError case final said?)
                Padding(
                  padding: const EdgeInsets.only(left: 8, top: 6),
                  child: Text(
                    said,
                    style: TextStyle(
                      fontSize: 14,
                      color: SoftErpTheme.dangerText,
                    ),
                  ),
                ),
              const _Arrow(),
              _end(),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ],
    );
  }

  /// A stage: its box, what hangs off it, and the arrow to what comes next.
  Widget _stage(int i, String stage) {
    final error = _writing.useError;
    return Column(
      key: ValueKey<String>('pipeline_stage_$stage'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ReorderableDragStartListener(index: i, child: _box(stage)),
            SizedBox(
              width: _branch,
              height: PipelineFlowchart.boxHeight,
              child: CustomPaint(
                painter: _BranchPainter(SoftErpTheme.textSecondary),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(
                  top: (PipelineFlowchart.boxHeight - _chip) / 2,
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final use in _writing.usesOf(stage))
                      _UseChip(
                        stage: stage,
                        use: use,
                        onRemove: _writing.busy
                            ? null
                            : () => _writing.removeUse(stage, use),
                      ),
                    ..._add(stage),
                  ],
                ),
              ),
            ),
          ],
        ),
        if (error != null && error.stage == stage)
          Padding(
            padding: const EdgeInsets.only(
              left: PipelineFlowchart.boxWidth + _branch,
              top: 6,
            ),
            child: Text(
              error.error,
              style: TextStyle(fontSize: 14, color: SoftErpTheme.dangerText),
            ),
          ),
        const _Arrow(),
      ],
    );
  }

  Widget _box(String stage, {bool lifted = false}) => Container(
    key: lifted ? null : ValueKey<String>('pipeline_box_$stage'),
    width: PipelineFlowchart.boxWidth,
    height: PipelineFlowchart.boxHeight,
    padding: const EdgeInsets.only(left: 8, right: 4),
    decoration: BoxDecoration(
      color: SoftErpTheme.cardSurface,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: SoftErpTheme.border, width: 1.2),
    ),
    child: Row(
      children: [
        Tooltip(
          message: 'Drag to move it',
          waitDuration: const Duration(milliseconds: 600),
          child: MouseRegion(
            cursor: SystemMouseCursors.grab,
            child: Icon(
              Icons.drag_indicator_rounded,
              size: 20,
              color: SoftErpTheme.textSecondary,
            ),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            stage,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: SoftErpTheme.textPrimary,
            ),
          ),
        ),
        if (!lifted)
          IconButton(
            key: ValueKey<String>('pipeline_remove_$stage'),
            tooltip: 'Take out',
            onPressed: _writing.busy ? null : () => _writing.removeStage(stage),
            visualDensity: VisualDensity.compact,
            icon: Icon(
              Icons.close_rounded,
              size: 18,
              color: SoftErpTheme.textSecondary,
            ),
          ),
      ],
    ),
  );

  /// The + at the end of what a stage is done with; open, what can go there.
  List<Widget> _add(String stage) {
    if (_adding != stage) {
      return [
        _Square(
          key: ValueKey<String>('pipeline_add_use_$stage'),
          tooltip: 'Add a machine, bench or anything else',
          icon: Icons.add_rounded,
          onTap: _writing.busy ? null : () => _open(stage),
        ),
      ];
    }
    final close = _Square(
      key: ValueKey<String>('pipeline_use_cancel_$stage'),
      tooltip: 'Cancel',
      icon: Icons.close_rounded,
      onTap: _close,
    );
    if (_naming) {
      return [
        SizedBox(
          width: 220,
          child: CallbackShortcuts(
            bindings: <ShortcutActivator, VoidCallback>{
              const SingleActivator(LogicalKeyboardKey.escape): _close,
            },
            child: TextField(
              key: ValueKey<String>('pipeline_use_name_$stage'),
              controller: _other,
              focusNode: _otherFocus,
              autofocus: true,
              style: const TextStyle(fontSize: 15),
              decoration: labelledFieldDecoration(
                hintText: 'Name it',
                suffixIcon: Icons.add_rounded,
                onSuffixTap: () => _nameOther(stage),
              ),
              onEditingComplete: () {},
              onSubmitted: (_) => _nameOther(stage),
            ),
          ),
        ),
        close,
      ];
    }
    return [
      for (final kind in StageUseKind.values)
        Builder(
          builder: (at) => _KindChip(
            key: ValueKey<String>('pipeline_use_${kind.name}_$stage'),
            kind: kind,
            onTap: () => switch (kind) {
              StageUseKind.machine => _pickMachine(at, stage),
              StageUseKind.bench => _pickBench(at, stage),
              StageUseKind.other => setState(() => _naming = true),
            },
          ),
        ),
      close,
    ];
  }

  /// Where the next stage is typed: a box like the others, dashed.
  Widget _nextStage() => SizedBox(
    width: PipelineFlowchart.boxWidth,
    child: TextField(
      key: const ValueKey<String>('pipeline_new_stage'),
      controller: _writing.newStage,
      focusNode: widget.stageFocus,
      style: const TextStyle(fontSize: 16),
      decoration: labelledFieldDecoration(
        hintText: 'Add a stage',
        suffixIcon: Icons.add_rounded,
        onSuffixTap: _addStage,
      ),
      // Enter adds it and stays for the next.
      onEditingComplete: () {},
      onSubmitted: (_) => _addStage(),
    ),
  );

  /// What comes out of the last stage: the pipeline finished, not a stage.
  Widget _end() => Container(
    key: const ValueKey<String>('pipeline_end'),
    width: PipelineFlowchart.boxWidth,
    height: 44,
    decoration: BoxDecoration(
      color: SoftErpTheme.accentSurface,
      borderRadius: BorderRadius.circular(22),
    ),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(Icons.circle, size: 10, color: SoftErpTheme.accentInk),
        const SizedBox(width: 8),
        Text(
          kEndProduct,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: SoftErpTheme.accentInk,
          ),
        ),
      ],
    ),
  );
}

IconData _iconOf(StageUseKind kind) => switch (kind) {
  StageUseKind.machine => Icons.precision_manufacturing_outlined,
  StageUseKind.bench => Icons.handyman_outlined,
  StageUseKind.other => Icons.label_outline_rounded,
};

/// What a stage is done with, on its branch: its kind's icon, its name and ×.
class _UseChip extends StatelessWidget {
  const _UseChip({required this.stage, required this.use, this.onRemove});

  final String stage;
  final StageUse use;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final list = use.kind == StageUseKind.machine ? 'Machines' : 'Benches';
    return Tooltip(
      message: use.gone
          ? 'No longer in $list. It goes when the pipeline is saved'
          : use.kind.label,
      child: Container(
        key: ValueKey<String>('pipeline_use_${stage}_${use.name}'),
        height: _PipelineFlowchartState._chip,
        padding: const EdgeInsets.only(left: 10, right: 2),
        decoration: BoxDecoration(
          color: use.gone
              ? SoftErpTheme.sectionSurface
              : SoftErpTheme.accentSurface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: use.gone
                ? SoftErpTheme.border
                : SoftErpTheme.adapt(const Color(0xFFD7CCFF)),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _iconOf(use.kind),
              size: 18,
              color: use.gone
                  ? SoftErpTheme.textSecondary
                  : SoftErpTheme.accentInk,
            ),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220),
              child: Text(
                use.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: use.gone
                      ? SoftErpTheme.textSecondary
                      : SoftErpTheme.textPrimary,
                  decoration: use.gone ? TextDecoration.lineThrough : null,
                ),
              ),
            ),
            IconButton(
              key: ValueKey<String>('pipeline_use_off_${stage}_${use.name}'),
              tooltip: 'Take off',
              onPressed: onRemove,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              icon: Icon(
                Icons.close_rounded,
                size: 16,
                color: SoftErpTheme.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Machine, Bench or Other, offered once a stage's + is pressed.
class _KindChip extends StatelessWidget {
  const _KindChip({super.key, required this.kind, required this.onTap});

  final StageUseKind kind;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: SoftErpTheme.cardSurface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
      side: BorderSide(color: SoftErpTheme.border),
    ),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        height: _PipelineFlowchartState._chip,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(_iconOf(kind), size: 18, color: SoftErpTheme.accentInk),
              const SizedBox(width: 6),
              Text(
                kind.label,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: SoftErpTheme.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// A square button the height of a chip: the + and the cancel.
class _Square extends StatelessWidget {
  const _Square({
    super.key,
    required this.tooltip,
    required this.icon,
    this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Material(
      color: SoftErpTheme.sectionSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: SoftErpTheme.border),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: SizedBox.square(
          dimension: _PipelineFlowchartState._chip,
          child: Icon(
            icon,
            size: 20,
            color: onTap == null
                ? SoftErpTheme.textSecondary.withValues(alpha: 0.5)
                : SoftErpTheme.textPrimary,
          ),
        ),
      ),
    ),
  );
}

/// The arrow from a box down to the next, under the boxes' middle.
class _Arrow extends StatelessWidget {
  const _Arrow();

  @override
  Widget build(BuildContext context) => SizedBox(
    width: PipelineFlowchart.boxWidth,
    height: 32,
    child: CustomPaint(painter: _ArrowPainter(SoftErpTheme.textSecondary)),
  );
}

class _ArrowPainter extends CustomPainter {
  const _ArrowPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final x = size.width / 2;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;
    canvas.drawLine(Offset(x, 4), Offset(x, size.height - 8), paint);
    canvas.drawPath(
      Path()
        ..moveTo(x - 5, size.height - 10)
        ..lineTo(x + 5, size.height - 10)
        ..lineTo(x, size.height - 3)
        ..close(),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_ArrowPainter old) => old.color != color;
}

/// The line from a stage's box out to what it is done with.
class _BranchPainter extends CustomPainter {
  const _BranchPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    canvas.drawLine(
      Offset(0, y),
      Offset(size.width - 6, y),
      Paint()
        ..color = color
        ..strokeWidth = 1.6,
    );
    canvas.drawCircle(Offset(size.width - 6, y), 2.5, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_BranchPainter old) => old.color != color;
}
