import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../../core/services/config_service.dart';
import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/utils/quantity_shorthand.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/labelled_field.dart';
import '../../../../core/widgets/searchable_select.dart';
import '../../../process_routes/data/process_route_service.dart';
import '../../../process_routes/domain/journal_pipeline.dart';
import '../../../process_routes/domain/pipeline_graph.dart';
import '../../../process_routes/domain/pipeline_tracking.dart';
import '../../../process_routes/domain/process_stage.dart';
import '../../../process_routes/domain/stage_pipeline.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';
import 'cnc_job_dialogs.dart' show piecesTyped;
import 'pipeline_builder_layout.dart';
import 'pipeline_journal.dart';
import 'pipeline_node.dart' show pipelineRefusal, tidyPipelineName;
import 'pipeline_steps.dart';

/// The shop draws its own pipeline (doc 21; owner, 2026-12-19: "This is
/// something that I've intuitively wanted the user to do and make for
/// themselves"): the kinds of node and the shop's stages at the left, the
/// drawing in the middle, laid out by itself top to bottom, and the settings
/// of the node chosen at the right, only while one is ("acceptable only like
/// that").
///
/// Only a draft is changed, every change kept at once. A published version
/// is read only; Edit makes the next draft from it, and Publish checks every
/// rule on the server, the nodes that break one marked on the drawing.
class PipelineBuilder extends StatefulWidget {
  const PipelineBuilder({
    super.key,
    required this.pipeline,
    required this.onChanged,
    this.machines = _none,
    this.places,
  }) : job = null,
       version = null,
       lots = null,
       onLots = null,
       drawing = false;

  /// One order's way through the version it was taken on (doc 21 P3): the
  /// drawing alone, read only, the stages it goes through lit and each marked
  /// done, here or left out; the ways it does not take faded.
  ///
  /// With [lots] the job's pieces are kept at each node (doc 21 P4): each
  /// node says how many are there, and a node pressed shows on the drawing
  /// what can be done with them, sent through [onLots].
  const PipelineBuilder.forJob({
    super.key,
    required this.pipeline,
    required int this.version,
    required List<JobStage> stages,
    this.lots,
    this.onLots,
  }) : job = stages,
       onChanged = _nothing,
       machines = _none,
       drawing = true,
       places = null;

  /// The Pipelines screen's places for the keys (doc 22, "Keyboard path"):
  /// the builder says how to get onto its nodes and how to publish.
  final PipelineKeyPlaces? places;

  /// One order's drawing ([PipelineBuilder.forJob]); else the list of steps
  /// is the builder (doc 22 S1), and the drawing shows only for a pipeline
  /// whose ways cross, which no list can show (owner, 2026-12-22: "remove
  /// drawing tab").
  final bool drawing;

  /// Where the job's pieces are, when its pipeline splits or decides on the
  /// floor; null otherwise.
  final JobLots? lots;

  /// Sends a change to the pieces; answers why it was refused, or null.
  final Future<String?> Function(LotAction action)? onLots;

  final StagePipeline pipeline;

  /// The order's stages, for [PipelineBuilder.forJob]; null in the builder.
  final List<JobStage>? job;

  /// The version the order was taken on, for [PipelineBuilder.forJob].
  final int? version;

  static void _nothing() {}

  /// A version was published, a draft made or thrown away: the list says so.
  final VoidCallback onChanged;

  /// The machines a stage can be done with, as they are when it is asked.
  final List<OrderMachine> Function() machines;

  static List<OrderMachine> _none() => const <OrderMachine>[];

  @override
  State<PipelineBuilder> createState() => _PipelineBuilderState();
}

/// Something from the library: a kind of node, or one of the shop's stages.
@immutable
class _Pick {
  const _Pick.kind(this.kind) : stage = null;
  const _Pick.stage(String this.stage) : kind = PipelineNodeKind.operation;

  final PipelineNodeKind kind;
  final String? stage;
}

class _PipelineBuilderState extends State<PipelineBuilder> {
  ProcessRouteService get _service => context.read<ProcessRouteService>();

  /// The version drawn: the draft while there is one.
  PipelineGraph? _graph;

  /// The draft as the server last kept it.
  PipelineGraph? _kept;
  bool _loading = true;
  String? _failed;

  /// An older version looked at, read only.
  bool _old = false;

  /// The floor's numbers for the version drawn, when it is published or
  /// retired (doc 21 P5).
  PipelineTracking? _tracking;

  List<ProcessStage> _stages = const <ProcessStage>[];

  String? _selected;

  /// The ⊕ pressed: a stage is being typed onto this line.
  PipelineLine? _typingOn;

  /// "Another way" pressed: its first stage is being typed.
  String? _typingWayOf;
  final TextEditingController _typed = TextEditingController();

  bool _saving = false;
  bool _again = false;
  String? _saveError;
  bool _busy = false;

  /// Pressed once; the next press does it.
  String? _sure;

  final TransformationController _view = TransformationController();

  /// Held by the builder once a node is pressed, so Esc lets it go.
  final FocusNode _focus = FocusNode(debugLabel: 'pipeline_builder');
  Size? _viewport;
  bool _placed = false;

  /// The canvas's width when last laid out: when the side panel opens or
  /// closes, the drawing moves by half the difference and stays centred.
  double? _width;

  @override
  void initState() {
    super.initState();
    _typed.addListener(() => setState(() {}));
    unawaited(_load(version: widget.version?.toString()));
  }

  @override
  void dispose() {
    _typed.dispose();
    _view.dispose();
    final places = widget.places;
    if (places?.onNodes == _enterPage) places!.onNodes = null;
    if (places?.publish == _publishKey) places!.publish = null;
    _focus.dispose();
    _floorPieces.dispose();
    for (final one in _wayPieces) {
      one.dispose();
    }
    super.dispose();
  }

  bool get _editable => !_viewing && (_graph?.isDraft ?? false) && !_old;

  /// Showing one order's way ([PipelineBuilder.forJob]), not drawing.
  bool get _viewing => widget.job != null;

  /// The order's stage at [key], when it goes through it.
  JobStage? _jobAt(String key) =>
      widget.job?.where((one) => one.nodeKey == key).firstOrNull;

  /// A stage the order does not go through, on a way it does not take.
  bool _offTheWay(PipelineGraph graph, String key) =>
      _viewing &&
      graph.node(key)?.kind == PipelineNodeKind.operation &&
      _jobAt(key) == null;

  Set<int> get _repeatable => {
    for (final stage in _stages)
      if (stage.repeatable) stage.id,
  };

  void _say(String message, {bool good = false}) {
    if (!mounted) return;
    showAppToast(
      context,
      message,
      kind: good ? AppToastKind.success : AppToastKind.error,
    );
  }

  Future<void> _load({String? version}) async {
    setState(() {
      _loading = true;
      _failed = null;
    });
    try {
      final stages = _service.stages().catchError((_) => _stages);
      PipelineGraph? graph;
      try {
        graph = await _service.pipelineGraph(
          widget.pipeline.id,
          version: version,
        );
      } on ProcessRouteException catch (error) {
        if (error.code != 'version_not_found') rethrow;
      }
      final read = await stages;
      if (!mounted) return;
      setState(() {
        _stages = read;
        _graph = graph;
        _kept = graph?.isDraft ?? false ? graph : null;
        _old =
            version != null &&
            graph != null &&
            !graph.isDraft &&
            !graph.isPublished;
        _loading = false;
        _selected = null;
        _typingOn = null;
        _typingWayOf = null;
        _sure = null;
        _placed = false;
        _tracking = null;
      });
      if (graph != null && !graph.isDraft && !_viewing) {
        unawaited(_track(graph.versionId));
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _failed = pipelineRefusal(error);
        });
      }
    }
  }

  /// Reads the floor's numbers for [versionId]. They only add to the
  /// drawing: one that cannot be read leaves it as it is.
  Future<void> _track(int versionId) async {
    try {
      final read = await _service.pipelineTracking(versionId);
      if (mounted && _graph?.versionId == versionId) {
        setState(() => _tracking = read);
      }
    } catch (_) {}
  }

  /// The floor's numbers, while the version they are of is drawn read only.
  PipelineTracking? get _numbers {
    final tracking = _tracking;
    final graph = _graph;
    if (tracking == null || graph == null || _viewing || graph.isDraft) {
      return null;
    }
    return tracking.versionId == graph.versionId && tracking.orders > 0
        ? tracking
        : null;
  }

  // -- keeping a change --------------------------------------------------------

  /// [next] drawn at once and kept on the server; changes made while one is
  /// on its way follow it, in order.
  void _change(PipelineGraph next) {
    final graph = _graph;
    if (graph == null || !_editable || next.sameDrawing(graph)) return;
    setState(() {
      _graph = next.drawn(repeatable: _repeatable);
      _saveError = null;
      _sure = null;
    });
    // A field kept by Enter may be drawn anew: the builder keeps the keys.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _selected != null) _hold();
    });
    unawaited(_save());
  }

  Future<void> _save() async {
    if (_saving) {
      _again = true;
      return;
    }
    setState(() => _saving = true);
    try {
      while (true) {
        _again = false;
        final sending = _graph!;
        final kept = await _service.savePipelineDraft(
          widget.pipeline.id,
          sending,
          expectedRevision: _kept?.revision,
        );
        _kept = kept;
        if (!mounted) return;
        if (!_again) {
          setState(() => _graph = kept);
          break;
        }
      }
    } on ProcessRouteException catch (error) {
      if (!mounted) return;
      if (error.code == 'draft_changed') {
        _say(error.message);
        _saving = false;
        await _load();
        return;
      }
      setState(() {
        _graph = _kept;
        _saveError = error.message;
      });
      _say(pipelineRefusal(error));
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _graph = _kept;
        _saveError = pipelineRefusal(error);
      });
      _say(pipelineRefusal(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _edit() async {
    setState(() => _busy = true);
    try {
      final draft = await _service.startPipelineDraft(widget.pipeline.id);
      if (!mounted) return;
      setState(() {
        _graph = draft
            .drawn(repeatable: _repeatable)
            .copyWith(problems: draft.problems);
        _kept = draft;
        _old = false;
        _selected = null;
      });
      widget.onChanged();
    } catch (error) {
      _say(pipelineRefusal(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _discard() async {
    if (_sure != 'discard') return setState(() => _sure = 'discard');
    setState(() => _busy = true);
    try {
      await _service.discardPipelineDraft(widget.pipeline.id);
      if (!mounted) return;
      widget.onChanged();
      await _load();
    } catch (error) {
      _say(pipelineRefusal(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _publish() async {
    final graph = _graph;
    if (graph == null) return;
    setState(() => _busy = true);
    try {
      final published = await _service.publishPipeline(
        widget.pipeline.id,
        expectedRevision: _kept?.revision,
      );
      if (!mounted) return;
      setState(() {
        _graph = published;
        _kept = null;
        _selected = null;
      });
      widget.onChanged();
      _say('Version ${published.version} published.', good: true);
    } on PipelineInvalidException catch (error) {
      if (!mounted) return;
      setState(() => _graph = graph.copyWith(problems: error.problems));
      _say(error.message);
    } catch (error) {
      _say(pipelineRefusal(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // -- what the library and the drawing do -------------------------------------

  PipelineGraphNode _made(_Pick pick, String key, {String? name}) =>
      PipelineGraphNode(
        key: key,
        kind: pick.kind,
        name: name ?? pick.stage ?? '',
        decided: pick.kind == PipelineNodeKind.decision
            ? PipelineDecided.floor
            : null,
      );

  /// Where something picked from the library goes: after the node chosen
  /// (on a split or a decision chosen, a stage is another way out of it), or
  /// just before the End.
  void _pickFromLibrary(_Pick pick) {
    final graph = _graph;
    if (graph == null || !_editable) return;
    final chosen = _selected == null ? null : graph.node(_selected!);
    if (chosen != null && chosen.kind.branches && pick.stage != null) {
      return _addWay(chosen.key, pick.stage!);
    }
    PipelineLine? line;
    if (chosen != null && chosen.kind != PipelineNodeKind.end) {
      final after = chosen.kind.branches
          ? graph.mergeOf(chosen.key) ?? chosen.key
          : chosen.key;
      line = graph.out(after).firstOrNull;
    }
    line ??= graph.nodes
        .where((one) => one.kind == PipelineNodeKind.end)
        .map((end) => graph.into(end.key).firstOrNull)
        .firstOrNull;
    if (line == null) {
      return _say('Join the drawing to its End first.');
    }
    _dropOn(line, pick);
  }

  /// [pick] put on [line]: a stage by name at once, an empty stage typed.
  void _dropOn(PipelineLine line, _Pick pick) {
    final graph = _graph;
    if (graph == null || !_editable) return;
    if (graph.nodes.length >= kMostPipelineNodes - 1) {
      return _say('A pipeline has at most $kMostPipelineNodes nodes.');
    }
    if (pick.kind == PipelineNodeKind.operation && pick.stage == null) {
      return _startTyping(line: line);
    }
    final key = graph.freshKey();
    _change(graph.insertOn(line, _made(pick, key)));
    _hold();
    setState(() {
      _selected = key;
      _typingOn = null;
    });
  }

  void _startTyping({PipelineLine? line, String? wayOf}) => setState(() {
    _typingOn = line;
    _typingWayOf = wayOf;
    _typed.clear();
    _sure = null;
  });

  void _stopTyping() => setState(() {
    _typingOn = null;
    _typingWayOf = null;
    _typed.clear();
  });

  void _typedStage([String? chosen]) {
    final name = tidyPipelineName(chosen ?? _typed.text);
    if (name.isEmpty) return _stopTyping();
    if (name.length > 60) return _say('Keep a stage name under 60 characters.');
    final line = _typingOn;
    final way = _typingWayOf;
    _stopTyping();
    if (line != null) {
      _dropOn(line, _Pick.stage(name));
    } else if (way != null) {
      _addWay(way, name);
    }
  }

  /// The next way's name: the stage's for a decision made at the order (it
  /// is the stage done that way), else "Way n".
  String _wayName(PipelineGraph graph, String branch, String stage) {
    final node = graph.node(branch);
    final taken = {
      for (final line in graph.out(branch)) line.label.toLowerCase(),
    };
    if (node?.decided == PipelineDecided.order &&
        !taken.contains(stage.toLowerCase())) {
      return stage;
    }
    var n = graph.out(branch).length + 1;
    while (taken.contains('way $n')) {
      n += 1;
    }
    return 'Way $n';
  }

  void _addWay(String branch, String stage) {
    final graph = _graph;
    if (graph == null || !_editable) return;
    if (graph.out(branch).length >= kMostPipelineWays) {
      return _say('At most $kMostPipelineWays ways out of one node.');
    }
    final key = graph.freshKey();
    final next = graph.addWay(
      branch,
      PipelineGraphNode(
        key: key,
        kind: PipelineNodeKind.operation,
        name: stage,
      ),
      _wayName(graph, branch, stage),
    );
    if (next == null) return _say('Its ways do not meet again.');
    _change(next);
  }

  void _remove(String key) {
    final graph = _graph;
    if (graph == null) return;
    if (_sure != 'node:$key') return setState(() => _sure = 'node:$key');
    _change(graph.remove(key));
    setState(() => _selected = null);
  }

  /// The builder takes the keyboard (Esc lets the chosen node go), unless
  /// something is being typed.
  void _hold() {
    final now = FocusManager.instance.primaryFocus;
    if (isTypingIn(now)) return;
    // Something inside the builder already has the keys (the version 1
    // line takes them for its own arrows): leave them there.
    if (now != null && now.ancestors.contains(_focus)) return;
    _focus.requestFocus();
  }

  /// Onto the nodes of a pipeline not drawn as one line: the page holds the
  /// keys (Esc, Ctrl+S / ⌘S, the list's own keys).
  void _enterPage() => _focus.requestFocus();

  void _publishKey() => unawaited(_publishFromKeys());

  /// The page takes the keys when nothing has them, or only the window
  /// around it does (after a button is clicked): Ctrl+S / ⌘S and Esc must
  /// work without first clicking into the page.
  void _claimKeys() {
    if (!mounted) return;
    final now = FocusManager.instance.primaryFocus;
    if (now == null || _focus.ancestors.contains(now)) _focus.requestFocus();
  }

  /// Why the draft cannot be published now, or null.
  String? _cannotPublish(PipelineGraph? graph) {
    final problems = graph?.problems ?? const <PipelineProblem>[];
    return graph == null
        ? null
        : _saving
        ? 'Wait for the last change to be kept'
        : problems.isNotEmpty
        ? problems.length == 1
              ? problems.first.message
              : '${problems.first.message} And ${problems.length - 1} more.'
        : null;
  }

  /// ⌘S on a Mac, Ctrl+S on Windows: whatever is being typed is kept
  /// first, then the draft is published once that change is on the server.
  Future<void> _publishFromKeys() async {
    if (!_editable || _busy) return;
    final typing = FocusManager.instance.primaryFocus;
    if (isTypingIn(typing)) typing!.unfocus();
    await Future<void>.delayed(Duration.zero);
    for (var waited = 0; _saving && waited < 100 && mounted; waited++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!mounted || !_editable || _busy) return;
    final why = _cannotPublish(_graph);
    if (why != null) return _say(why);
    await _publish();
  }

  void _select(String? key) {
    if (_viewing) {
      _pressOnFloor(key);
      return;
    }
    final node = key == null ? null : _graph?.node(key);
    final settable =
        node != null &&
        (node.kind == PipelineNodeKind.operation ||
            node.kind.branches ||
            // In the list the Start and the End are cards too: their name
            // and the line under it are set at the right.
            (!widget.drawing &&
                (node.kind == PipelineNodeKind.start ||
                    node.kind == PipelineNodeKind.end)));
    if (settable) _hold();
    setState(() {
      _selected = settable ? key : null;
      _sure = null;
      if (_typingOn != null || _typingWayOf != null) {
        _typingOn = null;
        _typingWayOf = null;
        _typed.clear();
      }
    });
  }

  /// The machines, the benches and anything else a stage is done with: one
  /// list, a row already on it takes it off; typing makes a bench or
  /// anything else.
  Future<void> _pickUses(BuildContext at, PipelineGraphNode node) async {
    final jobs = context.read<WorkOrdersProvider>();
    List<OrderBench> benches;
    try {
      benches = await jobs.benches();
    } catch (_) {
      benches = const <OrderBench>[];
    }
    if (!at.mounted) return;
    String keyOf(StageUse use) => use.kind == StageUseKind.other
        ? 'other:${use.name.toLowerCase()}'
        : '${use.kind.name}:${use.id}';
    final on = {for (final use in node.uses) keyOf(use): use};
    String? said(String what, String key) =>
        on.containsKey(key) ? '$what · on it' : what;
    final picked = await showSearchableSelectDialog<String>(
      context: at,
      title: node.name,
      searchHintText: 'Machine, bench or anything else',
      emptyText: 'Nothing yet',
      minWidth: 340,
      options: [
        for (final one in widget.machines())
          SearchableSelectOption<String>(
            value: 'machine:${one.id}',
            label: one.name,
            section: 'Machines',
            subtitle: said(
              [
                one.kind,
                if (!one.takesWork) one.statusLabel,
              ].where((part) => part.isNotEmpty).join(' · '),
              'machine:${one.id}',
            ),
            searchText: '${one.name} ${one.kind}',
          ),
        for (final one in benches)
          SearchableSelectOption<String>(
            value: 'bench:${one.id}',
            label: one.name,
            section: 'Benches',
            subtitle: said('Bench', 'bench:${one.id}'),
          ),
        for (final use in node.uses)
          if (use.kind == StageUseKind.other || use.gone)
            SearchableSelectOption<String>(
              value: keyOf(use),
              label: use.name,
              section: 'Other',
              subtitle: said('', keyOf(use)),
            ),
      ],
      createOptionLabelBuilder: (name) => 'New bench "$name"',
      onCreateOption: (name) async {
        try {
          final made = await jobs.createBench(name);
          return SearchableSelectOption<String>(
            value: 'bench:${made.id}',
            label: made.name,
          );
        } catch (error) {
          _say(error is StateError ? error.message : '$error');
          return null;
        }
      },
      secondaryCreateOptionLabelBuilder: (name) => 'Other "$name"',
      onSecondaryCreateOption: (name) async => SearchableSelectOption<String>(
        value: 'other:${tidyPipelineName(name).toLowerCase()}',
        label: tidyPipelineName(name),
      ),
    );
    if (picked == null || !mounted) return;
    final key = picked.value;
    final kind = key.substring(0, key.indexOf(':'));
    final use = switch (kind) {
      'machine' => StageUse.machine(int.parse(key.substring(8)), picked.label),
      'bench' => StageUse.bench(int.parse(key.substring(6)), picked.label),
      _ => StageUse.other(picked.label),
    };
    _toggleUse(node.key, use);
  }

  void _toggleUse(String key, StageUse use) {
    final graph = _graph;
    if (graph == null) return;
    _change(
      graph.changeNode(key, (node) {
        final uses = [...node.uses];
        final there = uses.indexWhere((one) => one.sameAs(use));
        there >= 0 ? uses.removeAt(there) : uses.add(use);
        return node.copyWith(uses: List.unmodifiable(uses));
      }),
    );
  }

  // -- drawing -----------------------------------------------------------------

  static const List<Color> _hues = <Color>[
    Color(0xFF6366F1),
    Color(0xFF0EA5E9),
    Color(0xFF14B8A6),
    Color(0xFFF43F5E),
    Color(0xFF8B5CF6),
    Color(0xFF10B981),
  ];
  static const Color _splitHue = Color(0xFFF59E0B);
  static const Color _decisionHue = Color(0xFFA855F7);
  static const Color _startHue = Color(0xFF10B981);
  static const Color _endHue = Color(0xFF6366F1);
  static const Color _mergeHue = Color(0xFF14B8A6);

  /// What a stage is done with, as blocks snapped under it (owner,
  /// 2026-12-19: "show that machine attached to our parent node").
  static const Color _machineHue = Color(0xFFFFAB19);
  static const Color _benchHue = Color(0xFF4CBFE6);
  static const Color _otherHue = Color(0xFF9966FF);

  Color _hueOf(PipelineGraph graph, PipelineGraphNode node) =>
      switch (node.kind) {
        PipelineNodeKind.start => _startHue,
        PipelineNodeKind.end => _endHue,
        PipelineNodeKind.merge => _mergeHue,
        PipelineNodeKind.split => _splitHue,
        PipelineNodeKind.decision => _decisionHue,
        PipelineNodeKind.operation =>
          _hues[_placeOf(graph, node) % _hues.length],
      };

  /// The number a stage is shown with: the order's own for a stage it goes
  /// through, else its place among the stages.
  String _numberOf(PipelineGraph graph, PipelineGraphNode node) =>
      _offTheWay(graph, node.key)
      ? '–'
      : '${_jobAt(node.key)?.seq ?? _placeOf(graph, node) + 1}';

  /// A stage's place among the stages, in the order drawn.
  int _placeOf(PipelineGraph graph, PipelineGraphNode node) {
    var n = 0;
    for (final one in graph.nodes) {
      if (one.kind != PipelineNodeKind.operation) continue;
      if (one.key == node.key) return n;
      n += 1;
    }
    return n;
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _graph == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    final failed = _failed;
    if (failed != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              failed,
              style: TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
            ),
            TextButton(
              key: const ValueKey<String>('builder_retry'),
              onPressed: _load,
              child: const Text('Try again', style: TextStyle(fontSize: 14)),
            ),
          ],
        ),
      );
    }
    final graph = _graph;
    final selected = _selected == null ? null : graph?.node(_selected!);
    if (_viewing) {
      final steps = _jobSteps && graph != null && widget.lots != null;
      return DecoratedBox(
        key: const ValueKey<String>('job_drawing'),
        decoration: BoxDecoration(
          color: SoftErpTheme.canvas,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: SoftErpTheme.border),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: graph == null
              ? _empty()
              : Stack(
                  children: [
                    Positioned.fill(
                      child: steps
                          ? PipelineSteps(
                              graph: graph,
                              title: widget.pipeline.name,
                              editable: false,
                              selected: null,
                              stages: _stages,
                              onChange: (_) {},
                              onSelect: (_) {},
                              onSay: _say,
                              onDrawing: () =>
                                  setState(() => _jobSteps = false),
                              lots: widget.lots,
                              floorAt: _floorAt == null
                                  ? null
                                  : (key: _floorAt!, pass: _floorPass),
                              onFloor: (at) =>
                                  _pressOnFloor(at.key, pass: at.pass),
                              floorStrip: _floorStrip,
                            )
                          : _canvas(graph),
                    ),
                    if (widget.lots != null)
                      Positioned(
                        left: 14,
                        top: 14,
                        child: _viewToggle(
                          drawing: !steps,
                          onPick: (drawing) => setState(() {
                            _jobSteps = !drawing;
                            _floorAt = null;
                          }),
                        ),
                      ),
                    if (steps)
                      Positioned(
                        right: 14,
                        top: 14,
                        child: _takeBackButton(graph),
                      ),
                  ],
                ),
        ),
      );
    }
    // Version 1 (doc 22): one straight line of nodes with their options,
    // where the workspace builds pipelines so and this one is drawn so.
    final journal = graph == null || !ConfigService.instance.pipelineJournal
        ? null
        : JournalPipeline.read(graph);
    WidgetsBinding.instance.addPostFrameCallback((_) => _claimKeys());
    final places = widget.places;
    if (places != null) {
      places.publish = _publishKey;
      // A line builder says so itself when it is made.
      if (journal == null) places.onNodes = _enterPage;
    }
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () => _select(null),
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
            unawaited(_publishFromKeys()),
        const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () =>
            unawaited(_publishFromKeys()),
      },
      child: Focus(
        focusNode: _focus,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _toolbar(graph),
            const SizedBox(height: 12),
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: SoftErpTheme.canvas,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: SoftErpTheme.border),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: graph == null
                            ? _empty()
                            : journal != null
                            ? PipelineJournalBuilder(
                                key: const ValueKey<String>('journal_builder'),
                                graph: graph,
                                steps: journal,
                                editable: _editable,
                                selected: _selected,
                                onChange: _change,
                                onSelect: _select,
                                latest: () => _graph ?? graph,
                                onStartEdit: !_editable && !_old && !_busy
                                    ? _edit
                                    : null,
                                places: widget.places,
                              )
                            : PipelineSteps(
                                graph: graph,
                                title: widget.pipeline.name,
                                editable: _editable,
                                selected: _selected,
                                stages: _stages,
                                numbers: _numbers,
                                onChange: _change,
                                onSelect: _select,
                                onSay: _say,
                                notAList: () => Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    _library(),
                                    VerticalDivider(
                                      width: 1,
                                      color: SoftErpTheme.border,
                                    ),
                                    Expanded(child: _canvas(graph)),
                                  ],
                                ),
                              ),
                      ),
                      if (graph != null &&
                          selected != null &&
                          journal == null) ...[
                        VerticalDivider(width: 1, color: SoftErpTheme.border),
                        _panel(graph, selected),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _empty() => Center(
    child: Text(
      'Nothing drawn yet',
      style: TextStyle(fontSize: 16, color: SoftErpTheme.textSecondary),
    ),
  );

  // -- the bar over the drawing ------------------------------------------------

  Widget _toolbar(PipelineGraph? graph) {
    final String? why = _cannotPublish(graph);
    return Row(
      children: [
        if (graph != null) _versionChip(graph),
        const SizedBox(width: 6),
        _versions(),
        const SizedBox(width: 10),
        if (_editable)
          Flexible(
            child: Text(
              _saveError ?? (_saving ? 'Saving…' : 'Kept'),
              key: const ValueKey<String>('builder_saved'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                color: _saveError != null
                    ? SoftErpTheme.dangerText
                    : SoftErpTheme.textSecondary,
              ),
            ),
          )
        else
          const Spacer(),
        if (_editable) const Spacer(),
        if (_old)
          AppButton(
            key: const ValueKey<String>('builder_back'),
            label: 'Back to Current',
            variant: AppButtonVariant.secondary,
            onPressed: _busy ? null : () => _load(),
          )
        else if (_editable) ...[
          _problemsChip(graph!),
          const SizedBox(width: 10),
          AppButton(
            key: const ValueKey<String>('builder_discard'),
            label: _sure == 'discard' ? 'Throw It Away?' : 'Throw Away Draft',
            variant: AppButtonVariant.secondary,
            onPressed: _busy || _saving ? null : _discard,
          ),
          const SizedBox(width: 10),
          Tooltip(
            message: why ?? 'Orders taken from now go through this version',
            child: AppButton(
              key: const ValueKey<String>('builder_publish'),
              label: 'Publish',
              icon: Icons.publish_rounded,
              isLoading: _busy,
              onPressed: _busy || why != null ? null : _publish,
            ),
          ),
        ] else
          Tooltip(
            message: graph == null
                ? 'Start drawing it'
                : 'Draw the next version; this one stays as it is',
            child: AppButton(
              key: const ValueKey<String>('builder_edit'),
              label: graph == null ? 'Start Drawing' : 'Edit',
              icon: Icons.edit_rounded,
              isLoading: _busy,
              onPressed: _busy ? null : _edit,
            ),
          ),
      ],
    );
  }

  /// The list of steps, or the drawing: one version, two ways to see it.
  Widget _viewToggle({
    required bool drawing,
    required ValueChanged<bool> onPick,
  }) {
    final showing = drawing;
    final pick = onPick;
    Widget side(
      String key,
      String word,
      IconData icon,
      bool on,
      bool drawing,
    ) => InkWell(
      key: ValueKey<String>(key),
      borderRadius: BorderRadius.circular(10),
      onTap: on ? null : () => pick(drawing),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: on ? SoftErpTheme.accentSurface : null,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 17,
              color: on ? SoftErpTheme.accentInk : SoftErpTheme.textSecondary,
            ),
            const SizedBox(width: 6),
            Text(
              word,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: on ? SoftErpTheme.accentInk : SoftErpTheme.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          side(
            'builder_view_steps',
            'Steps',
            Icons.format_list_numbered_rounded,
            !showing,
            false,
          ),
          side(
            'builder_view_drawing',
            'Drawing',
            Icons.account_tree_outlined,
            showing,
            true,
          ),
        ],
      ),
    );
  }

  Widget _versionChip(PipelineGraph graph) {
    final (word, fill, ink) = graph.isDraft
        ? (
            'Draft · v${graph.version}',
            SoftErpTheme.warningBg,
            SoftErpTheme.warningText,
          )
        : graph.isPublished
        ? (
            'v${graph.version} · Published',
            SoftErpTheme.successBg,
            SoftErpTheme.successText,
          )
        : (
            'v${graph.version} · Retired',
            SoftErpTheme.sectionSurface,
            SoftErpTheme.textSecondary,
          );
    return Container(
      key: const ValueKey<String>('builder_version'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        word,
        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: ink),
      ),
    );
  }

  /// Every version, newest first; one picked is looked at, read only.
  Widget _versions() => PopupMenuButton<PipelineVersionInfo>(
    key: const ValueKey<String>('builder_versions'),
    tooltip: 'Versions',
    enabled: !_busy && !_saving,
    icon: Icon(
      Icons.history_rounded,
      size: 22,
      color: SoftErpTheme.textSecondary,
    ),
    itemBuilder: (_) => [
      PopupMenuItem<PipelineVersionInfo>(
        enabled: false,
        child: FutureBuilder<List<PipelineVersionInfo>>(
          future: _service.pipelineVersions(widget.pipeline.id),
          builder: (context, snap) {
            final all = snap.data;
            if (all == null) {
              return const SizedBox(
                height: 24,
                child: Center(
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final one in all)
                  InkWell(
                    key: ValueKey<String>('builder_version_${one.version}'),
                    onTap: () {
                      Navigator.of(context).pop();
                      final current =
                          one.status == 'draft' || one.status == 'published';
                      unawaited(
                        current ? _load() : _load(version: '${one.version}'),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        'v${one.version} · ${switch (one.status) {
                          'draft' => 'Draft',
                          'published' => 'Published',
                          _ => 'Retired',
                        }}',
                        style: TextStyle(
                          fontSize: 15,
                          color: SoftErpTheme.textPrimary,
                          fontWeight: one.version == _graph?.version
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    ],
  );

  Widget _problemsChip(PipelineGraph graph) {
    final problems = graph.problems;
    final ok = problems.isEmpty;
    return Tooltip(
      message: ok
          ? 'Every rule holds'
          : [for (final one in problems) one.message].join('\n'),
      child: InkWell(
        key: const ValueKey<String>('builder_problems'),
        borderRadius: BorderRadius.circular(20),
        onTap: ok
            ? null
            : () {
                final first = problems
                    .map((one) => one.node)
                    .whereType<String>()
                    .firstOrNull;
                if (first != null) _select(first);
              },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: ok ? SoftErpTheme.successBg : SoftErpTheme.dangerBg,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                size: 17,
                color: ok ? SoftErpTheme.successText : SoftErpTheme.dangerText,
              ),
              const SizedBox(width: 6),
              Text(
                ok
                    ? 'Ready'
                    : problems.length == 1
                    ? '1 to fix'
                    : '${problems.length} to fix',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: ok
                      ? SoftErpTheme.successText
                      : SoftErpTheme.dangerText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // -- the library -------------------------------------------------------------

  Widget _library() {
    final picks = <(_Pick, IconData, Color, String)>[
      (
        const _Pick.kind(PipelineNodeKind.operation),
        Icons.crop_square_rounded,
        _hues.first,
        'Stage',
      ),
      (
        const _Pick.kind(PipelineNodeKind.split),
        Icons.call_split_rounded,
        _splitHue,
        'Split',
      ),
      (
        const _Pick.kind(PipelineNodeKind.decision),
        Icons.alt_route_rounded,
        _decisionHue,
        'Decision',
      ),
    ];
    final stages = [
      for (final stage in _stages)
        if (stage.active) stage,
    ];
    final enabled = _editable;
    return SizedBox(
      width: 200,
      child: Tooltip(
        message: enabled ? '' : 'Press Edit to change it',
        child: Opacity(
          opacity: enabled ? 1 : 0.5,
          child: IgnorePointer(
            ignoring: !enabled,
            child: ListView(
              key: const ValueKey<String>('builder_library'),
              padding: const EdgeInsets.fromLTRB(12, 14, 12, 14),
              children: [
                for (final (pick, icon, hue, word) in picks)
                  _libraryTile(
                    pick,
                    key: 'builder_add_${pick.kind.name}',
                    icon: icon,
                    hue: hue,
                    word: word,
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 16, 6, 6),
                  child: Text(
                    'Stages',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                ),
                for (var i = 0; i < stages.length; i += 1)
                  _libraryTile(
                    _Pick.stage(stages[i].name),
                    key: 'builder_stage_${stages[i].name}',
                    icon: Icons.circle,
                    hue: _hues[i % _hues.length],
                    word: stages[i].name,
                    small: true,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _libraryTile(
    _Pick pick, {
    required String key,
    required IconData icon,
    required Color hue,
    required String word,
    bool small = false,
  }) {
    Widget tile({bool lifted = false}) => Material(
      color: lifted ? SoftErpTheme.cardSurface : Colors.transparent,
      elevation: lifted ? 6 : 0,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        key: lifted ? null : ValueKey<String>(key),
        borderRadius: BorderRadius.circular(12),
        onTap: () => _pickFromLibrary(pick),
        child: Container(
          width: 176,
          padding: EdgeInsets.symmetric(
            horizontal: 10,
            vertical: small ? 8 : 10,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: small
                ? null
                : Border.all(color: hue.withValues(alpha: 0.35)),
            gradient: small
                ? null
                : LinearGradient(
                    colors: [
                      hue.withValues(alpha: SoftErpTheme.isDark ? 0.22 : 0.12),
                      hue.withValues(alpha: 0.02),
                    ],
                  ),
          ),
          child: Row(
            children: [
              Icon(icon, size: small ? 10 : 19, color: hue),
              SizedBox(width: small ? 10 : 9),
              Expanded(
                child: Text(
                  word,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: small ? 14.5 : 15,
                    fontWeight: small ? FontWeight.w500 : FontWeight.w700,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Draggable<_Pick>(
        data: pick,
        feedback: tile(lifted: true),
        childWhenDragging: Opacity(opacity: 0.4, child: tile()),
        child: tile(),
      ),
    );
  }

  // -- the drawing -------------------------------------------------------------

  /// The drawing's middle in the middle of the canvas, its top at the top.
  void _placeView(PipelineBuilderLayout layout) {
    final viewport = _viewport;
    if (_placed || viewport == null) return;
    _placed = true;
    _width = viewport.width;
    // An order opens on where it is, big enough to read; a drawing is drawn
    // on at full size.
    _view.value = _viewing
        ? _openOnTheJob(layout, viewport)
        : Matrix4.translationValues(_across(layout, viewport.width), 0, 0);
  }

  /// How far across a drawing at full size is put in [width]: what is drawn
  /// in the middle. A way back (doc 22 S2) swings out on the right only, so
  /// what is left over is taken from the empty side first.
  double _across(PipelineBuilderLayout layout, double width) {
    final whole = layout.size.width;
    if (whole <= width) return (width - whole) / 2;
    var left = whole;
    for (final box in layout.boxes.values) {
      left = math.min(left, box.left);
    }
    left = math.max(0.0, left - 24);
    final drawn = whole - left;
    return drawn <= width ? (width - drawn) / 2 - left : -left;
  }

  /// The canvas got wider or narrower (the side panel): the drawing keeps
  /// its place in the middle.
  void _keepCentred(double width) {
    final was = _width;
    _width = width;
    if (!_placed || was == null || (width - was).abs() < 0.5) return;
    _view.value = Matrix4.translationValues((width - was) / 2, 0, 0)
      ..multiply(_view.value);
  }

  void _zoom(double by) {
    final viewport = _viewport ?? Size.zero;
    final centre = Offset(viewport.width / 2, viewport.height / 2);
    final scale = _view.value.getMaxScaleOnAxis();
    final next = (scale * by).clamp(0.25, 2.0);
    final m = _view.value.clone()
      ..translateByDouble(centre.dx, centre.dy, 0, 1)
      ..scaleByDouble(next / scale, next / scale, 1, 1)
      ..translateByDouble(-centre.dx, -centre.dy, 0, 1);
    setState(() => _view.value = m);
  }

  void _fit(PipelineBuilderLayout layout) {
    final viewport = _viewport;
    if (viewport == null) return;
    setState(() => _view.value = _fitted(layout, viewport));
  }

  /// [layout] in [viewport] as small as it fits, but never so small it
  /// cannot be read, with the stage the order is at (else the first to come)
  /// in the middle across and in the upper part down.
  Matrix4 _openOnTheJob(PipelineBuilderLayout layout, Size viewport) {
    final stages = widget.job ?? const <JobStage>[];
    final at =
        stages.where((one) => one.isCurrent).firstOrNull ??
        stages.where((one) => !one.isDone && !one.isSkipped).firstOrNull;
    final box = layout.boxes[at?.nodeKey] ?? layout.boxes['start'];
    final fit = math.min(
      viewport.width / layout.size.width,
      viewport.height / layout.size.height,
    );
    final scale = fit.clamp(0.7, 1.0);
    if (box == null || fit >= 0.7) return _fitted(layout, viewport);
    final width = layout.size.width * scale;
    final height = layout.size.height * scale;
    final double dx = width <= viewport.width
        ? (viewport.width - width) / 2
        : (viewport.width / 2 - box.center.dx * scale)
              .clamp(viewport.width - width, 0.0)
              .toDouble();
    final double dy = (viewport.height * 0.4 - box.center.dy * scale)
        .clamp(math.min(0.0, viewport.height - height), 0.0)
        .toDouble();
    return Matrix4.identity()
      ..translateByDouble(dx, dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  /// All of [layout] in [viewport], in the middle, never bigger than drawn.
  Matrix4 _fitted(PipelineBuilderLayout layout, Size viewport) {
    final scale = math
        .min(
          viewport.width / layout.size.width,
          viewport.height / layout.size.height,
        )
        .clamp(0.25, 1.0);
    final dx = math.max(0.0, (viewport.width - layout.size.width * scale) / 2);
    return Matrix4.identity()
      ..translateByDouble(dx, 0, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  Widget _canvas(PipelineGraph graph) {
    final layout = PipelineBuilderLayout.of(graph);
    return LayoutBuilder(
      builder: (context, box) {
        _viewport = box.biggest;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (!_placed) {
            setState(() => _placeView(layout));
          } else if (_width != box.maxWidth) {
            setState(() => _keepCentred(box.maxWidth));
          }
        });
        return Stack(
          children: [
            Positioned.fill(
              child: AnimatedBuilder(
                animation: _view,
                builder: (context, _) => CustomPaint(
                  painter: _GridPainter(
                    _view.value,
                    SoftErpTheme.textSecondary.withValues(
                      alpha: SoftErpTheme.isDark ? 0.22 : 0.2,
                    ),
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => _select(null),
                child: InteractiveViewer(
                  key: const ValueKey<String>('builder_canvas'),
                  transformationController: _view,
                  constrained: false,
                  minScale: 0.25,
                  maxScale: 2,
                  boundaryMargin: const EdgeInsets.all(double.infinity),
                  child: SizedBox(
                    width: layout.size.width,
                    height: layout.size.height,
                    child: CustomPaint(
                      painter: _DrawingPainter(
                        layout: layout,
                        faded: (line) =>
                            _offTheWay(graph, line.from) ||
                            _offTheWay(graph, line.to),
                        hueOf: (key) {
                          final node = graph.node(key);
                          return node == null
                              ? SoftErpTheme.textSecondary
                              : _hueOf(graph, node);
                        },
                      ),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          for (final laid in layout.lines)
                            ..._onLine(graph, laid),
                          for (final node in graph.nodes)
                            if (layout.boxes[node.key] case final rect?)
                              Positioned.fromRect(
                                rect: rect,
                                child: _node(graph, node),
                              ),
                          if (_viewing && widget.lots != null)
                            ..._floorControls(graph, layout),
                          if (_editable)
                            for (final entry in layout.adders.entries)
                              if (graph.out(entry.key).length <
                                  kMostPipelineWays)
                                _adder(graph, entry.key, entry.value),
                          ?_typingField(graph, layout),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(right: 14, bottom: 14, child: _zoomBar(layout)),
            if (_viewing && widget.lots != null)
              Positioned(right: 14, top: 14, child: _takeBackButton(graph)),
          ],
        );
      },
    );
  }

  Widget _zoomBar(PipelineBuilderLayout layout) {
    Widget button(String key, IconData icon, String tip, VoidCallback onTap) =>
        IconButton(
          key: ValueKey<String>(key),
          tooltip: tip,
          onPressed: onTap,
          icon: Icon(icon, size: 20, color: SoftErpTheme.textSecondary),
        );
    return Container(
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SoftErpTheme.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(
              alpha: SoftErpTheme.isDark ? 0.3 : 0.06,
            ),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          button(
            'builder_zoom_out',
            Icons.remove_rounded,
            'Smaller',
            () => _zoom(1 / 1.2),
          ),
          button(
            'builder_zoom_fit',
            Icons.fit_screen_rounded,
            'All of it',
            () => _fit(layout),
          ),
          button(
            'builder_zoom_in',
            Icons.add_rounded,
            'Bigger',
            () => _zoom(1.2),
          ),
        ],
      ),
    );
  }

  /// A line's ⊕ (a stage or anything from the library is put there) and the
  /// name of a way out of a split or a decision.
  List<Widget> _onLine(PipelineGraph graph, LaidLine laid) {
    final from = graph.node(laid.line.from);
    final hue = from == null ? SoftErpTheme.textSecondary : _hueOf(graph, from);
    final widgets = <Widget>[];
    if (laid.outOfBranch) {
      final at = laid.labelAt;
      widgets.add(
        Positioned(
          left: at.dx - 70,
          top: at.dy - 15,
          width: 140,
          height: 30,
          child: Opacity(
            opacity: _offTheWay(graph, laid.line.to) ? 0.3 : 1,
            child: Center(
              child: InkWell(
                key: ValueKey<String>('builder_way_${laid.line.label}'),
                borderRadius: BorderRadius.circular(16),
                onTap: () => _select(laid.line.from),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: SoftErpTheme.cardSurface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: laid.line.label.isEmpty
                          ? SoftErpTheme.dangerText
                          : hue.withValues(alpha: 0.6),
                      width: 1.3,
                    ),
                  ),
                  child: _wayLabel(graph, laid.line),
                ),
              ),
            ),
          ),
        ),
      );
    }
    if (laid.back) {
      // How many times the same pieces go back, on the swing out.
      final times = laid.line.mostTimes ?? 1;
      final at = laid.plus;
      widgets.add(
        Positioned(
          left: at.dx - 60,
          top: at.dy - 15,
          width: 120,
          height: 30,
          child: Center(
            child: Tooltip(
              message:
                  'Back, at most ${times == 1
                      ? 'once'
                      : times == 2
                      ? 'twice'
                      : '$times times'} for the same pieces',
              child: Container(
                key: ValueKey<String>('builder_back_${laid.line.from}'),
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: SoftErpTheme.cardSurface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: hue.withValues(alpha: 0.6),
                    width: 1.3,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.replay_rounded, size: 15, color: hue),
                    const SizedBox(width: 4),
                    Text(
                      '×$times',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: SoftErpTheme.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      return widgets;
    }
    if (_editable && _typingOn != laid.line) {
      final at = laid.plus;
      widgets.add(
        Positioned(
          left: at.dx - 16,
          top: at.dy - 16,
          width: 32,
          height: 32,
          child: DragTarget<_Pick>(
            onAcceptWithDetails: (drop) => _dropOn(laid.line, drop.data),
            builder: (context, wanting, _) => _plus(
              'builder_plus_${laid.line.from}_${laid.line.to}',
              hue,
              big: wanting.isNotEmpty,
              tip: 'Put a stage here',
              onTap: () => _startTyping(line: laid.line),
            ),
          ),
        ),
      );
    }
    return widgets;
  }

  /// A way's name, and on a version orders went through, how many went
  /// down it.
  Widget _wayLabel(PipelineGraph graph, PipelineLine line) {
    final named = Text(
      line.label.isEmpty ? 'No name' : line.label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w700,
        color: line.label.isEmpty
            ? SoftErpTheme.dangerText
            : SoftErpTheme.textPrimary,
      ),
    );
    final numbers = _numbers;
    final node = graph.node(line.from);
    if (numbers == null || node == null) return named;
    final all = numbers.outOf(line.from);
    final way = numbers.way(line.from, line.to);
    final byOrder =
        node.kind == PipelineNodeKind.decision &&
        node.decided == PipelineDecided.order;
    if ((byOrder ? all.orders : all.pieces) == 0) return named;
    final share = byOrder
        ? (way?.orders ?? 0) / all.orders
        : (way?.pieces ?? 0) / all.pieces;
    final tip = byOrder
        ? '${_count(way?.orders ?? 0)} of ${_count(all.orders)} orders went '
              'this way (${_count(way?.pieces ?? 0)} pieces)'
        : '${_count(way?.pieces ?? 0)} of ${_count(all.pieces)} pieces '
              'divided here went this way';
    return Tooltip(
      message: tip,
      child: Row(
        key: ValueKey<String>('track_way_${line.from}_${line.to}'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: named),
          const SizedBox(width: 6),
          Text(
            shareText(share),
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              color: SoftErpTheme.accent,
            ),
          ),
        ],
      ),
    );
  }

  /// [drawn] with the floor's numbers for it: how many pieces wait there now,
  /// how long a piece spends there, how much is scrapped there; the orders
  /// at the Start and the pieces made at the End.
  Widget _withNumbers(
    PipelineGraph graph,
    PipelineGraphNode node,
    Widget drawn,
  ) {
    final numbers = _numbers;
    if (numbers == null) return drawn;
    const green = Color(0xFF10B981);
    // Grey that white words stay readable on, in light and dark.
    final neutral = SoftErpTheme.isDark
        ? const Color(0xFF4B5563)
        : SoftErpTheme.textSecondary;
    final String word;
    final Color fill;
    final List<String> tip;
    switch (node.kind) {
      case PipelineNodeKind.start:
        word = numbers.orders == 1
            ? '1 order'
            : '${_count(numbers.orders)} orders';
        fill = neutral;
        tip = [
          '${_count(numbers.orders)} taken on v${graph.version}, '
              '${_count(numbers.open)} not done yet',
          '${_count(numbers.pieces)} pieces asked for',
        ];
      case PipelineNodeKind.end:
        if (numbers.made == 0) return drawn;
        word = '${_count(numbers.made)} made';
        fill = green;
        tip = [
          '${_count(numbers.made)} pieces made',
          if (numbers.scrapped > 0) '${_count(numbers.scrapped)} scrapped',
          if (numbers.leadOrders > 0)
            'An order takes ${spanText(numbers.leadS)} from Start to End on '
                'average (${_count(numbers.leadOrders)} '
                '${numbers.leadOrders == 1 ? 'order' : 'orders'})',
        ];
      case PipelineNodeKind.merge:
        return drawn;
      default:
        final here = numbers.at(node.key);
        if (here == null) return drawn;
        final scrap = here.scrapShare;
        word = [
          if (here.waiting > 0) '${_count(here.waiting)} waiting',
          if (here.timedPieces > 0) '~${spanText(here.averageS)}',
          if (scrap != null && scrap > 0) '${shareText(scrap)} scrap',
        ].join(' · ');
        fill = here.waiting > 0 ? SoftErpTheme.accent : neutral;
        tip = [
          if (here.waiting > 0)
            '${_count(here.waiting)} pieces of ${_count(here.orders)} '
                '${here.orders == 1 ? 'order' : 'orders'} wait here, the '
                'longest for ${spanText(here.oldestS)}',
          if (here.timedPieces > 0)
            'A piece spends ${spanText(here.averageS)} here on average '
                '(${_count(here.timedPieces)} pieces that left)',
          if (here.scrapped > 0)
            '${_count(here.scrapped)} scrapped here: '
                '${shareText(scrap!)} of the pieces done with here',
        ];
    }
    if (word.isEmpty) return drawn;
    final chip = Tooltip(
      message: tip.join('\n'),
      child: Container(
        key: ValueKey<String>('track_${node.key}'),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(14),
          boxShadow: [
            BoxShadow(
              color: fill.withValues(alpha: 0.35),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Text(
          word,
          maxLines: 1,
          softWrap: false,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
      ),
    );
    // Beside the Start and the End, whose pills are short; over the middle
    // of a card.
    final beside =
        node.kind == PipelineNodeKind.start ||
        node.kind == PipelineNodeKind.end;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        drawn,
        Positioned.fill(
          child: OverflowBox(
            minWidth: 0,
            minHeight: 0,
            maxWidth: double.infinity,
            maxHeight: double.infinity,
            alignment: beside ? Alignment.centerRight : Alignment.topCenter,
            child: FractionalTranslation(
              translation: beside ? const Offset(1, 0) : const Offset(0, -0.55),
              child: Padding(
                padding: EdgeInsets.only(left: beside ? 10 : 0),
                child: chip,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _plus(
    String key,
    Color hue, {
    required bool big,
    required String tip,
    required VoidCallback onTap,
  }) => Tooltip(
    message: tip,
    child: Center(
      child: InkWell(
        key: ValueKey<String>(key),
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: big ? 30 : 22,
          height: big ? 30 : 22,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: big ? hue : SoftErpTheme.cardSurface,
            border: Border.all(color: hue.withValues(alpha: 0.85), width: 1.6),
          ),
          child: Icon(
            Icons.add_rounded,
            size: big ? 20 : 15,
            color: big ? Colors.white : hue,
          ),
        ),
      ),
    ),
  );

  /// "Another way" out of a split or a decision, beside its last way.
  Widget _adder(PipelineGraph graph, String branch, Offset at) {
    final node = graph.node(branch);
    final hue = node == null ? _splitHue : _hueOf(graph, node);
    if (_typingWayOf == branch) return const SizedBox.shrink();
    return Positioned(
      left: at.dx - 40,
      top: at.dy - 16,
      width: 80,
      height: 32,
      child: DragTarget<_Pick>(
        onWillAcceptWithDetails: (drop) =>
            drop.data.kind == PipelineNodeKind.operation,
        onAcceptWithDetails: (drop) {
          final stage = drop.data.stage;
          stage == null ? _startTyping(wayOf: branch) : _addWay(branch, stage);
        },
        builder: (context, wanting, _) => Tooltip(
          message: 'Another way',
          child: Center(
            child: InkWell(
              key: ValueKey<String>('builder_add_way_$branch'),
              borderRadius: BorderRadius.circular(16),
              onTap: () => _startTyping(wayOf: branch),
              child: CustomPaint(
                painter: _DashedPill(hue.withValues(alpha: 0.85)),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  color: wanting.isNotEmpty
                      ? hue.withValues(alpha: 0.18)
                      : null,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.add_rounded, size: 15, color: hue),
                      Text(
                        'Way',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: hue,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Where a stage is typed, at the ⊕ or the "another way" pressed: the
  /// shop's stages that match offered under it.
  Widget? _typingField(PipelineGraph graph, PipelineBuilderLayout layout) {
    Offset? at;
    final line = _typingOn;
    final way = _typingWayOf;
    if (line != null) {
      at = layout.lines.where((one) => one.line == line).firstOrNull?.plus;
    } else if (way != null) {
      at = layout.adders[way];
    }
    if (at == null) return null;
    final typed = _typed.text.trim().toLowerCase();
    final offered = [
      for (final stage in _stages)
        if (stage.active &&
            typed.isNotEmpty &&
            stage.name.toLowerCase().contains(typed) &&
            stage.name.toLowerCase() != typed)
          stage.name,
    ].take(4).toList();
    return Positioned(
      left: at.dx - 120,
      top: at.dy - 22,
      width: 240,
      child: Material(
        color: SoftErpTheme.cardSurface,
        elevation: 8,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CallbackShortcuts(
                bindings: <ShortcutActivator, VoidCallback>{
                  const SingleActivator(LogicalKeyboardKey.escape): _stopTyping,
                },
                child: TextField(
                  key: const ValueKey<String>('builder_type_stage'),
                  controller: _typed,
                  autofocus: true,
                  style: const TextStyle(fontSize: 15),
                  decoration: labelledFieldDecoration(
                    hintText: way != null ? 'Stage on the new way' : 'Stage',
                  ),
                  onEditingComplete: () {},
                  onSubmitted: (_) => _typedStage(),
                ),
              ),
              for (final name in offered)
                InkWell(
                  key: ValueKey<String>('builder_offer_$name'),
                  onTap: () => _typedStage(name),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Text(name, style: const TextStyle(fontSize: 14.5)),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _node(PipelineGraph graph, PipelineGraphNode node) {
    final hue = _hueOf(graph, node);
    final problems = graph.problemsOf(node.key);
    final chosen = _selected == node.key || _floorAt == node.key;
    final tip = [for (final one in problems) one.message].join('\n');
    final Widget drawn = switch (node.kind) {
      PipelineNodeKind.start ||
      PipelineNodeKind.end => _pill(node, hue, problems.isNotEmpty),
      PipelineNodeKind.merge => _merge(hue, problems.isNotEmpty),
      _ => _card(graph, node, hue, chosen: chosen, wrong: problems.isNotEmpty),
    };
    final marked = !_viewing
        ? _withNumbers(graph, node, drawn)
        : widget.lots != null
        ? _onTheLots(graph, node, drawn)
        : _onTheJob(graph, node, drawn);
    return Tooltip(
      message: tip,
      child: GestureDetector(
        key: ValueKey<String>('builder_node_${node.key}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _select(node.key),
        child: marked,
      ),
    );
  }

  /// [drawn] as one order goes through it: faded on a way it does not take,
  /// else marked done, here, or left out.
  Widget _onTheJob(PipelineGraph graph, PipelineGraphNode node, Widget drawn) {
    if (_offTheWay(graph, node.key)) {
      return Opacity(
        key: ValueKey<String>('job_off_${node.key}'),
        opacity: 0.3,
        child: drawn,
      );
    }
    final stage = _jobAt(node.key);
    if (stage == null) return drawn;
    final (String word, Color fill, IconData icon) = stage.isSkipped
        ? ('Left out', SoftErpTheme.textSecondary, Icons.remove_rounded)
        : stage.isDone
        ? ('Done', const Color(0xFF10B981), Icons.check_rounded)
        : stage.isCurrent
        ? ('Here', SoftErpTheme.accent, Icons.place_rounded)
        : ('', Colors.transparent, Icons.circle);
    if (word.isEmpty) return drawn;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Opacity(opacity: stage.isSkipped ? 0.5 : 1, child: drawn),
        Positioned(
          right: -8,
          top: -12,
          child: Container(
            key: ValueKey<String>('job_mark_${node.key}_$word'),
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: fill.withValues(alpha: 0.35),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 15, color: Colors.white),
                const SizedBox(width: 4),
                Text(
                  word,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // -- The floor (doc 21 P4) --------------------------------------------------

  /// The node whose pieces are being moved, on a job kept as lots, and the
  /// rework pass of those pieces (doc 22 S2; 0 their first go).
  String? _floorAt;
  int _floorPass = 0;

  /// An order shown as its run of steps, each rework listed (doc 22 S2),
  /// not as the drawing.
  bool _jobSteps = false;
  final TextEditingController _floorPieces = TextEditingController();
  final List<TextEditingController> _wayPieces = <TextEditingController>[];
  bool _floorBusy = false;

  /// A node pressed on a job kept as lots: one holding pieces shows what can
  /// be done with them, pressed again it closes.
  void _pressOnFloor(String? key, {int? pass}) {
    final lots = widget.lots;
    final graph = _graph;
    if (lots == null || widget.onLots == null || graph == null) return;
    final node = key == null ? null : graph.node(key);
    final on = pass ?? (key == null ? 0 : lots.passesAt(key).firstOrNull ?? 0);
    final movable =
        node != null &&
        (node.kind == PipelineNodeKind.operation || _divides(node)) &&
        lots.piecesAt(node.key, on) > 0;
    final same = _floorAt == key && _floorPass == on;
    setState(() {
      _floorAt = movable && !same ? key : null;
      _floorPass = on;
      if (_floorAt == null) return;
      _floorPieces.text = node!.kind == PipelineNodeKind.operation
          ? '${lots.freeAt(node.key, on)}'
          : '';
      for (final one in _wayPieces) {
        one.dispose();
      }
      _wayPieces
        ..clear()
        ..addAll([
          for (final _ in graph.allOut(node.key)) TextEditingController(),
        ]);
    });
  }

  /// Where pieces are divided by hand: a split, or a decision on the floor.
  static bool _divides(PipelineGraphNode node) =>
      node.kind == PipelineNodeKind.split ||
      (node.kind == PipelineNodeKind.decision &&
          node.decided != PipelineDecided.order);

  static String _count(int n) => formatIndianNumber(n);

  /// Pieces typed on the drawing; nothing typed is none.
  static int? _typedPieces(String text) =>
      text.trim().isEmpty ? 0 : piecesTyped(text);

  /// Pieces still to come into merge [key]: those at any node it is reached
  /// from (owner, 2026-12-19: pieces "go on as they arrive" and the merge
  /// shows how many are still out).
  int _stillOut(PipelineGraph graph, String key) {
    final lots = widget.lots!;
    final seen = <String>{};
    final todo = [key];
    var out = 0;
    while (todo.isNotEmpty) {
      final at = todo.removeLast();
      for (final line in graph.lines) {
        if (line.to != at || !seen.add(line.from)) continue;
        out += lots.piecesAll(line.from);
        todo.add(line.from);
      }
    }
    return out;
  }

  /// [drawn] with how many of the job's pieces are there.
  Widget _onTheLots(PipelineGraph graph, PipelineGraphNode node, Widget drawn) {
    if (_offTheWay(graph, node.key)) {
      return Opacity(
        key: ValueKey<String>('job_off_${node.key}'),
        opacity: 0.3,
        child: drawn,
      );
    }
    final lots = widget.lots!;
    final here = lots.piecesAll(node.key);
    final stage = _jobAt(node.key);
    final scrapped = lots.scrapped
        .where((one) => one.nodeKey == node.key)
        .fold<int>(0, (sum, one) => sum + one.pieces);
    const green = Color(0xFF10B981);
    final (String word, Color fill) = switch (node.kind) {
      PipelineNodeKind.start when lots.entered > 0 => (
        '${_count(lots.entered)} in',
        SoftErpTheme.textSecondary,
      ),
      PipelineNodeKind.end when here > 0 => ('${_count(here)} made', green),
      PipelineNodeKind.merge when _stillOut(graph, node.key) > 0 => (
        '${_count(_stillOut(graph, node.key))} still out',
        SoftErpTheme.textSecondary,
      ),
      PipelineNodeKind.split || PipelineNodeKind.decision when here > 0 => (
        '${_count(here)} to divide',
        const Color(0xFFF59E0B),
      ),
      PipelineNodeKind.operation when here > 0 => (
        '${_count(here)} here',
        SoftErpTheme.accent,
      ),
      PipelineNodeKind.operation when stage?.isSkipped ?? false => (
        'Left out',
        SoftErpTheme.textSecondary,
      ),
      PipelineNodeKind.operation when stage?.isDone ?? false => ('Done', green),
      _ => ('', Colors.transparent),
    };
    if (word.isEmpty) return drawn;
    final held = lots.places
        .where((one) => one.nodeKey == node.key)
        .fold<int>(0, (sum, one) => sum + one.onMachines);
    final tip = [
      for (final pass in lots.passesAt(node.key))
        if (pass > 0)
          '${_count(lots.piecesAt(node.key, pass))} on rework $pass',
      if (held > 0) '${_count(held)} on machines',
      if (scrapped > 0) '${_count(scrapped)} scrapped here',
    ].join(' · ');
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Opacity(opacity: stage?.isSkipped ?? false ? 0.5 : 1, child: drawn),
        Positioned(
          right: node.kind == PipelineNodeKind.merge ? null : -8,
          left: node.kind == PipelineNodeKind.merge ? 30 : null,
          top: -12,
          child: Tooltip(
            message: tip,
            child: Container(
              key: ValueKey<String>('job_count_${node.key}'),
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: BoxDecoration(
                color: fill,
                borderRadius: BorderRadius.circular(14),
                boxShadow: [
                  BoxShadow(
                    color: fill.withValues(alpha: 0.35),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Text(
                word,
                maxLines: 1,
                softWrap: false,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// On a node holding pieces on more than one pass, which of them are being
  /// moved: the first go, or a rework (doc 22 S2).
  Widget? _passChips(JobLots lots, String key) {
    final passes = lots.passesAt(key);
    if (passes.length < 2 && !passes.any((one) => one > 0)) return null;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Wrap(
        spacing: 4,
        children: [
          for (final pass in passes)
            ChoiceChip(
              key: ValueKey<String>('lots_pass_${key}_$pass'),
              selected: pass == _floorPass,
              onSelected: (_) => _pressOnFloor(key, pass: pass),
              label: Text(
                '${pass == 0 ? 'First go' : 'Rework $pass'} · ${_count(lots.piecesAt(key, pass))}',
                style: const TextStyle(fontSize: 13),
              ),
            ),
        ],
      ),
    );
  }

  /// What can be done with the pieces at [key] on [pass], under its card on
  /// an order's run of steps: as on the drawing, the ways one under another.
  Widget _floorStrip(String key, int pass) {
    final graph = _graph;
    final lots = widget.lots;
    final node = graph?.node(key);
    if (graph == null || lots == null || node == null) {
      return const SizedBox.shrink();
    }
    final here = lots.piecesAt(key, pass);
    final free = lots.freeAt(key, pass);
    final typed = _typedPieces(_floorPieces.text);
    final stage = node.kind == PipelineNodeKind.operation;
    final most = stage ? free : here;
    final wrong = typed == null || typed < 1
        ? 'Type how many pieces'
        : typed > most
        ? 'Only ${_count(most)} are here'
        : '';
    final scrap = Tooltip(
      message: wrong.isEmpty ? 'They came out bad and leave the order' : wrong,
      child: OutlinedButton(
        key: ValueKey<String>('lots_scrap_$key'),
        onPressed: wrong.isEmpty && !_floorBusy
            ? () => _moveLots(
                ScrapPieces(nodeKey: key, pieces: typed!, pass: pass),
              )
            : null,
        child: const Text('Scrap', style: TextStyle(fontSize: 14)),
      ),
    );
    final Widget body;
    if (stage) {
      body = Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _piecesField('lots_pieces_$key', _floorPieces),
          Tooltip(
            message: wrong.isEmpty ? 'Done here: they move on' : wrong,
            child: FilledButton(
              key: ValueKey<String>('lots_finish_$key'),
              onPressed: wrong.isEmpty && !_floorBusy
                  ? () => _moveLots(
                      FinishPieces(nodeKey: key, pieces: typed!, pass: pass),
                    )
                  : null,
              child: const Text('Done', style: TextStyle(fontSize: 14)),
            ),
          ),
          scrap,
        ],
      );
    } else {
      final ways = graph.allOut(key);
      final counts = [for (final one in _wayPieces) _typedPieces(one.text)];
      final total = counts.fold<int>(0, (sum, n) => sum + (n ?? 0));
      final why = counts.any((n) => n == null)
          ? 'Type a whole number on each way'
          : total != here
          ? 'The ways add up to ${_count(total)}; ${_count(here)} are waiting. Divide all of them.'
          : '';
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < ways.length && i < _wayPieces.length; i += 1)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 180,
                    child: Text(
                      'If ${ways[i].label}',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: SoftErpTheme.textSecondary,
                      ),
                    ),
                  ),
                  _piecesField('lots_way_${key}_$i', _wayPieces[i], hint: '0'),
                ],
              ),
            ),
          Tooltip(
            message: why.isEmpty ? 'Send them down their ways' : why,
            child: FilledButton(
              key: ValueKey<String>('lots_divide_$key'),
              onPressed: why.isEmpty && !_floorBusy
                  ? () => _moveLots(
                      DividePieces(
                        nodeKey: key,
                        ways: [for (final n in counts) n ?? 0],
                        pass: pass,
                      ),
                    )
                  : null,
              child: Text(
                'Divide ${_count(total)} of ${_count(here)}',
                style: const TextStyle(fontSize: 14),
              ),
            ),
          ),
        ],
      );
    }
    return Padding(
      key: ValueKey<String>('lots_strip_$key'),
      padding: const EdgeInsets.only(top: 10),
      child: body,
    );
  }

  /// Sends [action]; says on the screen why it was refused.
  Future<void> _moveLots(LotAction action) async {
    final send = widget.onLots;
    if (send == null || _floorBusy) return;
    setState(() => _floorBusy = true);
    final refused = await send(action);
    if (!mounted) return;
    setState(() {
      _floorBusy = false;
      if (refused == null) _floorAt = null;
    });
    if (refused != null) {
      showAppToast(context, refused, kind: AppToastKind.error);
    }
  }

  /// A small pieces field on the drawing.
  Widget _piecesField(
    String key,
    TextEditingController to, {
    String hint = '',
  }) => SizedBox(
    width: 104,
    height: 40,
    child: TextField(
      key: ValueKey<String>(key),
      controller: to,
      enabled: !_floorBusy,
      keyboardType: TextInputType.number,
      textAlign: TextAlign.right,
      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        isDense: true,
        hintText: hint,
        filled: true,
        fillColor: SoftErpTheme.cardSurface,
        suffixText: 'pcs',
        suffixStyle: TextStyle(fontSize: 13, color: SoftErpTheme.textSecondary),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 10,
          vertical: 10,
        ),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
  );

  /// What the pressed node's pieces can do, drawn by it: at a stage how
  /// many to move on or scrap; at a split or a floor decision how many go
  /// each way (on the ways themselves), and Divide once they add up.
  List<Widget> _floorControls(
    PipelineGraph graph,
    PipelineBuilderLayout layout,
  ) {
    final key = _floorAt;
    final node = key == null ? null : graph.node(key);
    final box = key == null ? null : layout.boxes[key];
    final lots = widget.lots!;
    final pass = _floorPass;
    if (node == null || box == null || lots.piecesAt(node.key, pass) == 0) {
      return const <Widget>[];
    }
    final here = lots.piecesAt(node.key, pass);
    final free = lots.freeAt(node.key, pass);
    final typed = _typedPieces(_floorPieces.text);
    final strip = BoxDecoration(
      color: SoftErpTheme.cardSurface,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: SoftErpTheme.border),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(
            alpha: SoftErpTheme.isDark ? 0.3 : 0.08,
          ),
          blurRadius: 12,
          offset: const Offset(0, 4),
        ),
      ],
    );
    Widget scrapButton(String why) => Tooltip(
      message: why.isEmpty ? 'They came out bad and leave the order' : why,
      child: OutlinedButton(
        key: ValueKey<String>('lots_scrap_${node.key}'),
        onPressed: why.isEmpty && !_floorBusy
            ? () => _moveLots(
                ScrapPieces(nodeKey: node.key, pieces: typed!, pass: pass),
              )
            : null,
        child: const Text('Scrap', style: TextStyle(fontSize: 14)),
      ),
    );
    final most = node.kind == PipelineNodeKind.operation ? free : here;
    final wrong = typed == null || typed < 1
        ? 'Type how many pieces'
        : typed > most
        ? (node.kind == PipelineNodeKind.operation && free < here
              ? 'Only ${_count(free)} are waiting here: ${_count(here - free)} are on machines and move on as they are made'
              : 'Only ${_count(most)} are here')
        : '';
    if (node.kind == PipelineNodeKind.operation) {
      final next = graph.out(node.key).firstOrNull?.to;
      final nextName = next == null ? '' : (graph.node(next)?.shown ?? '');
      // Beside the stage, on the outer side: below it would cover the line
      // out of it and what is counted there (a merge's "still out").
      final onLeft = box.center.dx < layout.size.width / 2 - 4;
      return [
        Positioned(
          left: onLeft ? box.left - 12 : box.right + 12,
          top: box.top + 8,
          child: FractionalTranslation(
            translation: Offset(onLeft ? -1 : 0, 0),
            child: Container(
              key: ValueKey<String>('lots_strip_${node.key}'),
              padding: const EdgeInsets.all(6),
              decoration: strip,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ?_passChips(lots, node.key),
                  _piecesField('lots_pieces_${node.key}', _floorPieces),
                  const SizedBox(width: 6),
                  Tooltip(
                    message: wrong.isNotEmpty
                        ? wrong
                        : nextName.isEmpty
                        ? 'Done here: they move on'
                        : 'Done here: they move on towards $nextName',
                    child: FilledButton(
                      key: ValueKey<String>('lots_finish_${node.key}'),
                      onPressed: wrong.isEmpty && !_floorBusy
                          ? () => _moveLots(
                              FinishPieces(
                                nodeKey: node.key,
                                pieces: typed!,
                                pass: pass,
                              ),
                            )
                          : null,
                      child: const Text('Done', style: TextStyle(fontSize: 14)),
                    ),
                  ),
                  const SizedBox(width: 6),
                  scrapButton(wrong),
                ],
              ),
            ),
          ),
        ),
      ];
    }
    // A split or a floor decision: a field on each way, Divide by the node.
    final ways = graph.allOut(node.key).toList();
    final counts = [for (final one in _wayPieces) _typedPieces(one.text)];
    final unreadable = counts.any((n) => n == null);
    final total = counts.fold<int>(0, (sum, n) => sum + (n ?? 0));
    final divideWhy = unreadable
        ? 'Type a whole number on each way'
        : total != here
        ? 'The ways add up to ${_count(total)}; ${_count(here)} are waiting. Divide all of them.'
        : '';
    final widgets = <Widget>[];
    for (var i = 0; i < ways.length && i < _wayPieces.length; i += 1) {
      final laid = layout.lines
          .where(
            (one) =>
                one.line.from == node.key &&
                one.line.to == ways[i].to &&
                one.line.label == ways[i].label,
          )
          .firstOrNull;
      if (laid == null) continue;
      final at = laid.labelAt;
      widgets.add(
        Positioned(
          left: at.dx - 52,
          top: at.dy + 18,
          child: _piecesField(
            'lots_way_${node.key}_$i',
            _wayPieces[i],
            hint: '0',
          ),
        ),
      );
    }
    widgets.add(
      Positioned(
        left: box.right + 12,
        top: box.top + 8,
        child: Container(
          key: ValueKey<String>('lots_strip_${node.key}'),
          padding: const EdgeInsets.all(6),
          decoration: strip,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ?_passChips(lots, node.key),
              Tooltip(
                message: divideWhy.isEmpty
                    ? 'Send them down their ways'
                    : divideWhy,
                child: FilledButton(
                  key: ValueKey<String>('lots_divide_${node.key}'),
                  onPressed: divideWhy.isEmpty && !_floorBusy
                      ? () => _moveLots(
                          DividePieces(
                            nodeKey: node.key,
                            ways: [for (final n in counts) n ?? 0],
                            pass: pass,
                          ),
                        )
                      : null,
                  child: Text(
                    'Divide ${_count(total)} of ${_count(here)}',
                    style: const TextStyle(fontSize: 14),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _piecesField('lots_pieces_${node.key}', _floorPieces, hint: '0'),
              const SizedBox(width: 6),
              scrapButton(wrong),
            ],
          ),
        ),
      ),
    );
    return widgets;
  }

  /// Takes back the last move that can be: drawn always, disabled with why
  /// when there is none.
  Widget _takeBackButton(PipelineGraph graph) {
    final last = widget.lots?.lastStanding;
    String name(String? key) =>
        key == null ? 'scrap' : (graph.node(key)?.shown ?? 'that node');
    final said = last == null
        ? 'Nothing to take back'
        : switch (last.kind) {
            'scrapped' =>
              'Take back: ${_count(last.standing)} scrapped at ${name(last.from)}',
            'split' ||
            'decided' => 'Take back the division at ${name(last.from)}',
            _ =>
              'Take back: ${_count(last.standing)} done at ${name(last.from)}',
          };
    return Tooltip(
      message: said,
      child: Material(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(12),
        child: TextButton.icon(
          key: const ValueKey<String>('lots_take_back'),
          onPressed: last == null || _floorBusy
              ? null
              : () => _moveLots(TakeBackMove(last.id)),
          icon: const Icon(Icons.undo_rounded, size: 18),
          label: const Text('Take Back', style: TextStyle(fontSize: 14)),
        ),
      ),
    );
  }

  Widget _pill(PipelineGraphNode node, Color hue, bool wrong) {
    final start = node.kind == PipelineNodeKind.start;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(30),
        gradient: LinearGradient(
          colors: [hue, Color.lerp(hue, Colors.black, 0.18)!],
        ),
        border: wrong
            ? Border.all(color: SoftErpTheme.dangerText, width: 2.4)
            : null,
        boxShadow: [
          BoxShadow(
            color: hue.withValues(alpha: 0.3),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            start ? Icons.play_arrow_rounded : Icons.flag_rounded,
            size: 20,
            color: Colors.white,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              node.shown,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _merge(Color hue, bool wrong) => Container(
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [hue, Color.lerp(hue, Colors.black, 0.2)!],
      ),
      border: wrong
          ? Border.all(color: SoftErpTheme.dangerText, width: 2.4)
          : null,
      boxShadow: [
        BoxShadow(
          color: hue.withValues(alpha: 0.3),
          blurRadius: 10,
          offset: const Offset(0, 4),
        ),
      ],
    ),
    child: const Icon(Icons.call_merge_rounded, size: 20, color: Colors.white),
  );

  Widget _card(
    PipelineGraph graph,
    PipelineGraphNode node,
    Color hue, {
    required bool chosen,
    required bool wrong,
  }) {
    final operation = node.kind == PipelineNodeKind.operation;
    final (icon, kind) = switch (node.kind) {
      PipelineNodeKind.split => (Icons.call_split_rounded, 'Split'),
      PipelineNodeKind.decision => (
        Icons.alt_route_rounded,
        node.decided == PipelineDecided.order
            ? 'Decision · at the order'
            : 'Decision · on the floor',
      ),
      _ when _offTheWay(graph, node.key) => (Icons.circle, 'Not taken'),
      _ => (Icons.circle, 'Stage ${_numberOf(graph, node)}'),
    };
    final card = Container(
      height: 68,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(
              hue.withValues(alpha: SoftErpTheme.isDark ? 0.28 : 0.14),
              SoftErpTheme.cardSurface,
            ),
            SoftErpTheme.cardSurface,
          ],
        ),
        border: Border.all(
          color: wrong
              ? SoftErpTheme.dangerText
              : chosen
              ? hue
              : hue.withValues(alpha: 0.45),
          width: wrong || chosen ? 2.4 : 1.3,
        ),
        boxShadow: [
          BoxShadow(
            color: hue.withValues(alpha: chosen ? 0.38 : 0.18),
            blurRadius: chosen ? 20 : 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [hue, Color.lerp(hue, Colors.black, 0.2)!],
              ),
            ),
            child: operation
                ? Text(
                    _numberOf(graph, node),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  )
                : Icon(icon, size: 19, color: Colors.white),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  kind,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Color.lerp(hue, SoftErpTheme.textPrimary, 0.35),
                  ),
                ),
                Text(
                  node.name.isEmpty ? node.kind.label : node.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w700,
                    color: node.name.isEmpty
                        ? SoftErpTheme.textSecondary
                        : SoftErpTheme.textPrimary,
                  ),
                ),
              ],
            ),
          ),
          if (wrong)
            Icon(Icons.error_rounded, size: 20, color: SoftErpTheme.dangerText),
        ],
      ),
    );
    if (node.uses.isEmpty) return card;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [card, for (final use in node.uses) _block(use)],
    );
  }

  /// A machine, a bench or anything else, snapped under its stage.
  Widget _block(StageUse use) {
    final (icon, hue, word) = switch (use.kind) {
      StageUseKind.machine => (
        Icons.precision_manufacturing_rounded,
        _machineHue,
        'machine',
      ),
      StageUseKind.bench => (
        Icons.table_restaurant_rounded,
        _benchHue,
        'bench',
      ),
      StageUseKind.other => (Icons.build_rounded, _otherHue, 'with'),
    };
    return Opacity(
      opacity: use.gone ? 0.55 : 1,
      child: Container(
        key: ValueKey<String>('builder_use_${use.name}'),
        height: PipelineBuilderLayout.usesHeight,
        margin: const EdgeInsets.symmetric(horizontal: 16),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: hue,
          borderRadius: const BorderRadius.vertical(
            bottom: Radius.circular(10),
          ),
          border: Border(
            top: BorderSide(
              color: Color.lerp(hue, Colors.black, 0.18)!,
              width: 1,
            ),
          ),
        ),
        child: Row(
          children: [
            Icon(icon, size: 16, color: Colors.white),
            const SizedBox(width: 6),
            Text(
              word,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                use.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                  decoration: use.gone ? TextDecoration.lineThrough : null,
                  decorationColor: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // -- the side panel ----------------------------------------------------------

  Widget _panel(PipelineGraph graph, PipelineGraphNode node) {
    final hue = _hueOf(graph, node);
    final editable = _editable;
    final problems = graph.problemsOf(node.key);
    final branch = node.kind.branches;
    return SizedBox(
      key: const ValueKey<String>('builder_panel'),
      width: 340,
      child: Material(
        color: SoftErpTheme.cardSurface,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 14, 14, 18),
          children: [
            Row(
              children: [
                Icon(
                  switch (node.kind) {
                    PipelineNodeKind.split => Icons.call_split_rounded,
                    PipelineNodeKind.decision => Icons.alt_route_rounded,
                    _ => Icons.circle,
                  },
                  size: 18,
                  color: hue,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    node.kind.label,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: SoftErpTheme.textPrimary,
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey<String>('builder_panel_close'),
                  tooltip: 'Close',
                  onPressed: () => _select(null),
                  icon: Icon(
                    Icons.close_rounded,
                    size: 20,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              ],
            ),
            for (final one in problems)
              Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 17,
                      color: SoftErpTheme.dangerText,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        one.message,
                        style: TextStyle(
                          fontSize: 14,
                          color: SoftErpTheme.dangerText,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            if (branch) ...[
              _kindToggle(graph, node, editable),
              const SizedBox(height: 14),
              if (node.kind == PipelineNodeKind.decision) ...[
                _decidedToggle(graph, node, editable),
                const SizedBox(height: 14),
              ],
            ],
            _nameField(graph, node, editable),
            const SizedBox(height: 14),
            _noteField(graph, node, editable),
            const SizedBox(height: 16),
            if (node.kind == PipelineNodeKind.operation)
              _usesSection(graph, node, editable),
            if (branch) _waysSection(graph, node, hue, editable),
            if (editable &&
                node.kind != PipelineNodeKind.start &&
                node.kind != PipelineNodeKind.end) ...[
              const SizedBox(height: 20),
              Align(
                alignment: Alignment.centerLeft,
                child: Tooltip(
                  message: branch
                      ? 'With every node on its ways'
                      : 'The line through it is joined again',
                  child: AppButton(
                    key: const ValueKey<String>('builder_delete'),
                    label: _sure == 'node:${node.key}'
                        ? 'Delete It?'
                        : 'Delete ${node.kind.label}',
                    variant: AppButtonVariant.secondary,
                    onPressed: () => _remove(node.key),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _toggle<T>({
    required String keyPrefix,
    required List<(T, String, String)> choices,
    required T value,
    required bool enabled,
    required ValueChanged<T> onChanged,
    String? Function(T choice)? why,
  }) => Row(
    children: [
      for (final (choice, word, tip) in choices)
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Tooltip(
              message: why?.call(choice) ?? tip,
              child: InkWell(
                key: ValueKey<String>('${keyPrefix}_$word'),
                borderRadius: BorderRadius.circular(12),
                onTap: enabled && choice != value && why?.call(choice) == null
                    ? () => onChanged(choice)
                    : null,
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: choice == value ? SoftErpTheme.accentSurface : null,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: choice == value
                          ? SoftErpTheme.accentInk
                          : SoftErpTheme.border,
                    ),
                  ),
                  child: Text(
                    word,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: choice == value
                          ? SoftErpTheme.accentInk
                          : SoftErpTheme.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
    ],
  );

  Widget _kindToggle(
    PipelineGraph graph,
    PipelineGraphNode node,
    bool editable,
  ) => _toggle<PipelineNodeKind>(
    keyPrefix: 'builder_kind',
    value: node.kind,
    enabled: editable,
    choices: const [
      (
        PipelineNodeKind.split,
        'Split',
        'The pieces are divided, and every way runs. How many go each way is typed on the floor',
      ),
      (
        PipelineNodeKind.decision,
        'Decision',
        'Each piece goes one of the ways',
      ),
    ],
    onChanged: (kind) =>
        _change(graph.changeNode(node.key, (one) => one.copyWith(kind: kind))),
  );

  Widget _decidedToggle(
    PipelineGraph graph,
    PipelineGraphNode node,
    bool editable,
  ) => _toggle<PipelineDecided>(
    keyPrefix: 'builder_decided',
    value: node.decided ?? PipelineDecided.floor,
    enabled: editable,
    why: (decided) => decided == PipelineDecided.order && node.name.isEmpty
        ? 'Name the stage it decides first'
        : null,
    choices: [
      (PipelineDecided.order, 'At the order', PipelineDecided.order.label),
      (PipelineDecided.floor, 'On the floor', PipelineDecided.floor.label),
    ],
    onChanged: (decided) => _change(
      graph.changeNode(
        node.key,
        (one) => one.copyWith(decided: decided, forgetStage: true),
      ),
    ),
  );

  Widget _nameField(
    PipelineGraph graph,
    PipelineGraphNode node,
    bool editable,
  ) {
    final stage = node.namesStage;
    return LabelledField(
      label: stage ? 'Stage' : 'Name',
      child: TextFormField(
        key: ValueKey<String>('builder_name_${node.key}_${node.name}'),
        initialValue: node.name,
        enabled: editable,
        style: const TextStyle(fontSize: 16),
        decoration: labelledFieldDecoration(
          hintText: switch (node.kind) {
            PipelineNodeKind.split => 'Batch split',
            PipelineNodeKind.decision when stage => 'The stage it decides',
            PipelineNodeKind.decision => 'Disposition',
            _ => 'Turning, Quality Hold…',
          },
        ),
        onFieldSubmitted: (typed) {
          final name = tidyPipelineName(typed);
          if (name == node.name) return;
          if (stage && name.isEmpty) return _say('Name the stage.');
          if (name.length > 60) return _say('Keep a name under 60 characters.');
          _change(
            graph.changeNode(
              node.key,
              (one) => one.copyWith(name: name, forgetStage: true),
            ),
          );
        },
      ),
    );
  }

  /// The line under a step's title in the list of steps (doc 22 S1).
  Widget _noteField(
    PipelineGraph graph,
    PipelineGraphNode node,
    bool editable,
  ) => LabelledField(
    label: 'Note',
    child: TextFormField(
      key: ValueKey<String>('builder_note_${node.key}_${node.note}'),
      initialValue: node.note,
      enabled: editable,
      style: const TextStyle(fontSize: 15),
      decoration: labelledFieldDecoration(
        hintText: switch (node.kind) {
          PipelineNodeKind.start => 'The order gets its own copy',
          PipelineNodeKind.end => 'Customer gets a shipping notice',
          _ => 'Material and quantity come from the order',
        },
      ),
      onFieldSubmitted: (typed) {
        final note = tidyPipelineName(typed);
        if (note == node.note) return;
        if (note.length > kMostPipelineNote) {
          return _say('Keep a note under $kMostPipelineNote characters.');
        }
        _change(graph.changeNode(node.key, (one) => one.copyWith(note: note)));
      },
    ),
  );

  Widget _usesSection(
    PipelineGraph graph,
    PipelineGraphNode node,
    bool editable,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        'Done With',
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          color: SoftErpTheme.textSecondary,
        ),
      ),
      const SizedBox(height: 8),
      for (final use in node.uses)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: _block(use),
                ),
              ),
              if (editable)
                IconButton(
                  key: ValueKey<String>('builder_use_off_${use.name}'),
                  tooltip: 'Take it off',
                  onPressed: () => _toggleUse(node.key, use),
                  icon: Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
            ],
          ),
        ),
      if (editable)
        Builder(
          builder: (at) => Align(
            alignment: Alignment.centerLeft,
            child: Tooltip(
              message: 'A machine, a bench or anything else',
              child: TextButton.icon(
                key: const ValueKey<String>('builder_use_add'),
                onPressed: () => _pickUses(at, node),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text(
                  'Add',
                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ),
        ),
    ],
  );

  Widget _waysSection(
    PipelineGraph graph,
    PipelineGraphNode node,
    Color hue,
    bool editable,
  ) {
    final ways = graph.out(node.key);
    final merge = graph.mergeOf(node.key);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Ways',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: SoftErpTheme.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < ways.length; i += 1)
          _wayRow(graph, node, ways[i], i, ways.length, merge, hue, editable),
        if (editable && ways.length < kMostPipelineWays && merge != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: TextField(
              key: const ValueKey<String>('builder_way_new'),
              style: const TextStyle(fontSize: 15),
              decoration: labelledFieldDecoration(
                hintText: 'Another way: its first stage',
                suffixIcon: Icons.add_rounded,
              ),
              onEditingComplete: () {},
              onSubmitted: (typed) {
                final name = tidyPipelineName(typed);
                if (name.isNotEmpty) _addWay(node.key, name);
              },
            ),
          ),
      ],
    );
  }

  /// What a way goes through, in order: a split or a decision on it by its
  /// name alone, not what is on its own ways.
  String _story(PipelineGraph graph, PipelineLine way) {
    final end = graph.mergeOf(way.from);
    final said = <String>[];
    String? at = way.to;
    for (var guard = 0; at != null && at != end && guard < 80; guard += 1) {
      final node = graph.node(at);
      if (node == null) break;
      said.add(node.shown);
      final next = node.kind.branches ? graph.mergeOf(at) : at;
      final out = next == null ? const <PipelineLine>[] : graph.out(next);
      at = out.length == 1 ? out.first.to : null;
    }
    return said.isEmpty ? 'Straight on' : said.join(' › ');
  }

  Widget _wayRow(
    PipelineGraph graph,
    PipelineGraphNode node,
    PipelineLine way,
    int i,
    int count,
    String? merge,
    Color hue,
    bool editable,
  ) {
    final through = _story(graph, way);
    final sure = _sure == 'way:${node.key}:$i';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: hue.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  key: ValueKey<String>('builder_way_label_${i}_${way.label}'),
                  initialValue: way.label,
                  enabled: editable,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                  decoration: const InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    hintText: 'Name the way',
                  ),
                  onFieldSubmitted: (typed) {
                    final label = tidyPipelineName(typed);
                    if (label == way.label) return;
                    if (label.length > 40) {
                      return _say('Keep a way name under 40 characters.');
                    }
                    _change(graph.nameWay(way, label));
                  },
                ),
                Text(
                  through,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (editable) ...[
            IconButton(
              key: ValueKey<String>('builder_way_up_$i'),
              tooltip: 'Move left',
              onPressed: i == 0 ? null : () => _change(graph.moveWay(way, -1)),
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.chevron_left_rounded, size: 20),
            ),
            IconButton(
              key: ValueKey<String>('builder_way_down_$i'),
              tooltip: 'Move right',
              onPressed: i == count - 1
                  ? null
                  : () => _change(graph.moveWay(way, 1)),
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.chevron_right_rounded, size: 20),
            ),
            IconButton(
              key: ValueKey<String>('builder_way_remove_$i'),
              tooltip: count == 1
                  ? 'It keeps one way: delete the ${node.kind.label.toLowerCase()} instead'
                  : sure
                  ? 'Press again to take it out, with what is on it'
                  : 'Take this way out',
              onPressed: count == 1
                  ? null
                  : () {
                      if (!sure) {
                        return setState(() => _sure = 'way:${node.key}:$i');
                      }
                      _change(graph.removeWay(way));
                    },
              visualDensity: VisualDensity.compact,
              icon: Icon(
                sure ? Icons.delete_outline_rounded : Icons.close_rounded,
                size: 19,
                color: sure ? SoftErpTheme.dangerText : null,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The dotted grid, the lines (dotted, curved, in the colour of the node
/// they leave; owner, 2026-12-19: "make those lines dotted … add some
/// color"), with a dot where ways part and meet and an arrow where they
/// arrive.
/// A dotted grid under the whole canvas, moving and growing with the
/// drawing as it is panned and zoomed.
class _GridPainter extends CustomPainter {
  _GridPainter(this.view, this.color);

  final Matrix4 view;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = view.getMaxScaleOnAxis();
    final step = 24 * scale;
    if (step < 6) return;
    final ox = view.getTranslation().x % step;
    final oy = view.getTranslation().y % step;
    final dot = Paint()..color = color;
    final r = (1.2 * scale).clamp(0.8, 1.6);
    for (var x = ox; x < size.width; x += step) {
      for (var y = oy; y < size.height; y += step) {
        canvas.drawCircle(Offset(x, y), r, dot);
      }
    }
  }

  @override
  bool shouldRepaint(_GridPainter old) =>
      old.view != view || old.color != color;
}

class _DrawingPainter extends CustomPainter {
  _DrawingPainter({required this.layout, required this.hueOf, this.faded});

  final PipelineBuilderLayout layout;
  final Color Function(String key) hueOf;

  /// A line an order does not go along, drawn faint.
  final bool Function(PipelineLine line)? faded;

  @override
  void paint(Canvas canvas, Size size) {
    for (final laid in layout.lines) {
      final full = hueOf(laid.line.from);
      final hue = (faded?.call(laid.line) ?? false)
          ? full.withValues(alpha: 0.22)
          : full;
      final ink = Paint()..color = hue.withValues(alpha: hue.a * 0.9);
      for (final metric in laid.path.computeMetrics()) {
        for (var along = 0.0; along <= metric.length - 6; along += 7) {
          final at = metric.getTangentForOffset(along);
          if (at != null) canvas.drawCircle(at.position, 1.8, ink);
        }
      }
      final to = laid.to;
      canvas.drawPath(
        laid.back
            // Into the right side of the stage it goes back to.
            ? (Path()
                ..moveTo(to.dx + 8, to.dy - 5.5)
                ..lineTo(to.dx + 2, to.dy)
                ..lineTo(to.dx + 8, to.dy + 5.5))
            : (Path()
                ..moveTo(to.dx - 5.5, to.dy - 8)
                ..lineTo(to.dx, to.dy - 2)
                ..lineTo(to.dx + 5.5, to.dy - 8)),
        Paint()
          ..color = hue
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
      if (laid.outOfBranch) {
        canvas.drawCircle(laid.from, 4, Paint()..color = hue);
      }
    }
  }

  @override
  bool shouldRepaint(_DrawingPainter old) => !identical(old.layout, layout);
}

/// A dashed rounded outline: "another way" is not drawn yet.
class _DashedPill extends CustomPainter {
  _DashedPill(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(16)),
      );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    for (final metric in path.computeMetrics()) {
      for (var along = 0.0; along < metric.length; along += 9) {
        canvas.drawPath(metric.extractPath(along, along + 5), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedPill old) => old.color != color;
}
