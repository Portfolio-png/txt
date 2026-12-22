import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/labelled_field.dart';
import '../../../process_routes/data/process_route_service.dart';
import '../../../process_routes/domain/stage_pipeline.dart';
import 'pipeline_tree.dart';

/// A pipeline being made, or [before] being changed, in the order form itself
/// (owner, 2026-12-14: "don't open a pop-up upon a pop-up … they'll just see
/// the new pipeline name in the drop down, and down below they can add the
/// nodes as they go").
class PipelineDraft extends ChangeNotifier {
  PipelineDraft({this.before, String name = ''})
    : name = TextEditingController(text: before?.name ?? name),
      isDefault = before?.isDefault ?? false {
    this.name.addListener(_typed);
    newStage.addListener(_typed);
  }

  StagePipeline? before;
  final TextEditingController name;

  /// The next stage, until it is added.
  final TextEditingController newStage = TextEditingController();
  late final List<String> stages = [
    for (final stage in before?.stages ?? const <PipelineStage>[]) stage.name,
  ];

  /// What each stage is done with, by the stage's name (owner, 2026-12-17:
  /// "the thing itself with Machine, Bench, Other"). Kept by every view of the
  /// draft, the ones that do not show it too, so saving never loses it.
  late final Map<String, List<StageUse>> uses = {
    for (final stage in before?.stages ?? const <PipelineStage>[]) ...{
      if (stage.uses.isNotEmpty) stage.name: [...stage.uses],
      for (final option in stage.options)
        if (option.uses.isNotEmpty) option.name: [...option.uses],
    },
  };

  /// The stages under each main node, by its name (owner, 2026-12-18): kept
  /// like [uses], by every view of the draft.
  late final Map<String, List<String>> options = {
    for (final stage in before?.stages ?? const <PipelineStage>[])
      if (stage.isMain)
        stage.name: [for (final option in stage.options) option.name],
  };

  List<StageUse> usesOf(String stage) => uses[stage] ?? const <StageUse>[];

  /// Why the last thing could not go under a stage, and which stage.
  ({String stage, String error})? useError;

  /// New orders go through it when nobody chooses.
  bool isDefault;
  bool get wasDefault => before?.isDefault ?? false;

  /// Why it was not saved, in words.
  String? error;

  /// Why the stage typed was not added.
  String? stageError;

  Future<StagePipeline?>? _saving;
  bool _deleting = false;
  bool _gone = false;
  bool get busy => _saving != null || _deleting;

  void _typed() {
    error = null;
    stageError = null;
    useError = null;
    _tell();
  }

  void _tell() {
    if (!_gone) notifyListeners();
  }

  static String _tidy(String text) =>
      text.trim().replaceAll(RegExp(r'\s+'), ' ');

  /// A stage of its own, a main node or one under it: a name is in a
  /// pipeline once.
  bool _has(String stage) => [
    ...stages,
    for (final under in options.values) ...under,
  ].any((one) => one.toLowerCase() == stage.toLowerCase());

  /// Puts the stage typed at the end of the others.
  void addStage() {
    final stage = _tidy(newStage.text);
    if (stage.isEmpty) return;
    if (_has(stage)) {
      stageError = '$stage is already there';
      return _tell();
    }
    stages.add(stage);
    newStage.clear();
    _tell();
  }

  void removeStage(String stage) {
    stages.remove(stage);
    uses.remove(stage);
    for (final option in options.remove(stage) ?? const <String>[]) {
      uses.remove(option);
    }
    _typed();
  }

  /// Puts [use] under [stage], after the others there. Refused, with
  /// [useError], when the stage has it already.
  bool addUse(String stage, StageUse use) {
    final there = usesOf(stage).where((one) => one.sameAs(use)).firstOrNull;
    if (there != null) {
      useError = (stage: stage, error: '${there.name} is already under $stage');
      _tell();
      return false;
    }
    useError = null;
    uses.putIfAbsent(stage, () => <StageUse>[]).add(use);
    _tell();
    return true;
  }

  void removeUse(String stage, StageUse use) {
    final under = uses[stage];
    if (under == null) return;
    under.remove(use);
    if (under.isEmpty) uses.remove(stage);
    useError = null;
    _tell();
  }

  /// A machine or bench that is no longer there: left out when it is saved.
  bool get hasGone => uses.values.any((under) => under.any((use) => use.gone));

  void moveStage(int from, int to) {
    stages.insert(to > from ? to - 1 : to, stages.removeAt(from));
    _tell();
  }

  /// It was read again while being written: what was changed here stays, and
  /// the star follows if it was not touched (another one may have taken it).
  void readAgain(StagePipeline now) {
    if (isDefault == wasDefault) isDefault = now.isDefault;
    before = now;
  }

  void useForNewOrders(bool on) {
    isDefault = on;
    _tell();
  }

  /// Something in it is not as it was kept.
  bool get changed {
    final kept = before?.stages ?? const <PipelineStage>[];
    return _tidy(name.text) != (before?.name ?? '') ||
        _tidy(newStage.text).isNotEmpty ||
        isDefault != wasDefault ||
        !listEquals(stages, [for (final stage in kept) stage.name]) ||
        kept.any(
          (stage) =>
              !listEquals(usesOf(stage.name), stage.uses) ||
              !listEquals(options[stage.name] ?? const <String>[], [
                for (final option in stage.options) option.name,
              ]) ||
              stage.options.any(
                (option) => !listEquals(usesOf(option.name), option.uses),
              ),
        );
  }

  /// What it still needs, in words.
  List<String> get missing => [
    if (_tidy(name.text).isEmpty) 'a name for the pipeline',
    if (stages.isEmpty && _tidy(newStage.text).isEmpty)
      'a stage to the pipeline',
  ];

  /// Keeps it and answers it, or null with [error] saying why not. Asked
  /// again while it is being saved, it is the same save.
  Future<StagePipeline?> save(ProcessRouteService service) {
    final running = _saving;
    if (running != null) return running;
    // A stage typed and not yet added was meant to be one.
    final typed = _tidy(newStage.text);
    final started = _saving = _ask(
      () => service.savePipeline(
        id: before?.id,
        name: _tidy(name.text),
        stages: [...stages, if (typed.isNotEmpty && !_has(typed)) typed],
        // A machine or bench no longer there goes: the server would refuse it.
        uses: {
          for (final MapEntry(key: stage, value: under) in uses.entries)
            stage: [
              for (final use in under)
                if (!use.gone) use,
            ],
        },
        options: {
          // Only main nodes are in it.
          for (final stage in stages) stage: ?options[stage],
        },
        isDefault: isDefault,
      ),
    );
    _tell();
    return started;
  }

  /// Takes it off the list. Orders that go through it keep their stages.
  Future<bool> delete(ProcessRouteService service) async {
    if (busy) return false;
    _deleting = true;
    _tell();
    final done = await _ask(() async {
      await service.retirePipeline(before!.id);
      return true;
    });
    return done ?? false;
  }

  Future<T?> _ask<T>(Future<T> Function() what) async {
    error = null;
    try {
      return await what();
    } on ProcessRouteException catch (refused) {
      error = refused.message.startsWith('Could not reach')
          ? 'The server could not be reached. Try again.'
          : refused.message;
      return null;
    } finally {
      _saving = null;
      _deleting = false;
      _tell();
    }
  }

  @override
  void dispose() {
    _gone = true;
    name.dispose();
    newStage.dispose();
    super.dispose();
  }
}

/// At the end of a pipeline's name: whether new orders go through it when
/// nobody chooses.
class PipelineDefaultStar extends StatelessWidget {
  const PipelineDefaultStar({super.key, required this.writing});

  final PipelineDraft writing;

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    child: IconButton(
      key: const ValueKey<String>('pipeline_default'),
      tooltip: writing.wasDefault
          ? 'New orders use this one. To change that, star another'
          : writing.isDefault
          ? 'New orders will use this one'
          : 'Use it for new orders',
      onPressed: writing.wasDefault
          ? null
          : () => writing.useForNewOrders(!writing.isDefault),
      icon: Icon(
        writing.isDefault ? Icons.star_rounded : Icons.star_outline_rounded,
        size: 20,
        color: writing.isDefault
            ? SoftErpTheme.accentInk
            : SoftErpTheme.textSecondary,
      ),
    ),
  );
}

/// The stages of a [PipelineDraft] on the dotted line: typed one after
/// another, dragged to another place, taken out with their ×.
class PipelineWriter extends StatefulWidget {
  const PipelineWriter({
    super.key,
    required this.writing,
    required this.stageFocus,
    this.fits = false,
  });

  final PipelineDraft writing;

  /// The keyboard on the stage being typed.
  final FocusNode stageFocus;

  /// See [PipelineScroll.fits].
  final bool fits;

  @override
  State<PipelineWriter> createState() => _PipelineWriterState();
}

class _PipelineWriterState extends State<PipelineWriter> {
  final ScrollController _scroll = ScrollController();

  PipelineDraft get _writing => widget.writing;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Adds what is typed and stays there for the next one, in sight.
  void _add() {
    _writing.addStage();
    widget.stageFocus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    final stages = _writing.stages;
    return PipelineScroll(
      controller: _scroll,
      fits: widget.fits,
      slivers: [
        const SliverToBoxAdapter(child: OnPipelineLine.top),
        SliverReorderableList(
          key: const ValueKey<String>('pipeline_stages'),
          itemCount: stages.length,
          onReorder: _writing.moveStage,
          proxyDecorator: (_, i, _) => _lifted(stages[i]),
          itemBuilder: (context, i) => ReorderableDragStartListener(
            key: ValueKey<String>('pipeline_stage_${stages[i]}'),
            index: i,
            child: OnPipelineLine(child: _stage(stages[i])),
          ),
        ),
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OnPipelineLine(child: _next()),
              if (_writing.stageError case final said?)
                OnPipelineLine(
                  joined: false,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8, bottom: 6),
                    child: Text(
                      said,
                      style: TextStyle(
                        fontSize: 14,
                        color: SoftErpTheme.dangerText,
                      ),
                    ),
                  ),
                ),
              OnPipelineLine.end,
            ],
          ),
        ),
      ],
    );
  }

  Widget _name(String stage) => Text(
    stage,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w500,
      color: SoftErpTheme.textPrimary,
    ),
  );

  Widget _stage(String stage) => SizedBox(
    height: OnPipelineLine.height,
    child: Row(
      children: [
        const SizedBox(width: 8),
        Flexible(
          child: Tooltip(
            message: 'Drag to move it',
            waitDuration: const Duration(milliseconds: 600),
            child: MouseRegion(
              cursor: SystemMouseCursors.grab,
              child: _name(stage),
            ),
          ),
        ),
        const SizedBox(width: 2),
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

  /// A stage while it is dragged: off the line.
  Widget _lifted(String stage) => Align(
    alignment: Alignment.centerLeft,
    child: Padding(
      padding: const EdgeInsets.only(left: OnPipelineLine.inset),
      child: Material(
        color: SoftErpTheme.cardSurface,
        elevation: 4,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
          child: _name(stage),
        ),
      ),
    ),
  );

  /// Where the next stage is typed.
  Widget _next() => Padding(
    padding: const EdgeInsets.only(left: 4, top: 4, bottom: 4, right: 14),
    child: TextField(
      key: const ValueKey<String>('pipeline_new_stage'),
      controller: _writing.newStage,
      focusNode: widget.stageFocus,
      style: const TextStyle(fontSize: 16),
      decoration: labelledFieldDecoration(
        hintText: 'Add a stage',
        suffixIcon: Icons.add_rounded,
        onSuffixTap: _add,
      ),
      // Enter adds it and stays for the next.
      onEditingComplete: () {},
      onSubmitted: (_) => _add(),
    ),
  );
}
