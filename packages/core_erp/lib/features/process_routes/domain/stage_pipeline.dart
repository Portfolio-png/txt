import 'package:flutter/foundation.dart';

import 'pipeline_graph.dart';

/// What a stage can be done with (owner, 2026-12-17: "the thing itself with
/// Machine, Bench, Other").
enum StageUseKind {
  machine('Machine'),
  bench('Bench'),
  other('Other');

  const StageUseKind(this.label);
  final String label;

  static StageUseKind? fromApi(Object? value) =>
      values.where((one) => one.name == value).firstOrNull;
}

/// A machine, a bench or anything else a stage of a pipeline is done with.
/// A machine or a bench is the one in its list, by [id]; anything else is
/// only its [name].
@immutable
class StageUse {
  const StageUse({
    required this.kind,
    required this.name,
    this.id,
    this.gone = false,
  });

  factory StageUse.machine(int id, String name) =>
      StageUse(kind: StageUseKind.machine, id: id, name: name);
  factory StageUse.bench(int id, String name) =>
      StageUse(kind: StageUseKind.bench, id: id, name: name);
  factory StageUse.other(String name) =>
      StageUse(kind: StageUseKind.other, name: name);

  /// Null for a kind this app does not know: left out, never guessed.
  static StageUse? fromJson(Map<String, dynamic> json) {
    final kind = StageUseKind.fromApi(json['kind']);
    if (kind == null) return null;
    return StageUse(
      kind: kind,
      id: (json['id'] as num?)?.toInt(),
      name: '${json['name'] ?? ''}',
      gone: json['gone'] == true,
    );
  }

  final StageUseKind kind;
  final int? id;
  final String name;

  /// The machine or bench is no longer in its list (or the machine is
  /// decommissioned). It goes when the pipeline is saved.
  final bool gone;

  /// The same machine, bench or named thing.
  bool sameAs(StageUse other) =>
      kind == other.kind &&
      (kind == StageUseKind.other
          ? name.toLowerCase() == other.name.toLowerCase()
          : id == other.id);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'kind': kind.name,
    if (kind != StageUseKind.other) 'id': id,
    'name': name,
  };

  @override
  bool operator ==(Object other) =>
      other is StageUse &&
      other.kind == kind &&
      other.id == id &&
      other.name == name &&
      other.gone == gone;

  @override
  int get hashCode => Object.hash(kind, id, name, gone);
}

/// One stage of a [StagePipeline], in its place, with what it is done with.
///
/// A main node holds [options] under it, and an order goes through one of
/// them (owner, 2026-12-18: "the main node can act as a placeholder, and we
/// can attach 2 to 3 more nodes below it"; "any one of them"). It is then
/// done with nothing itself: its options are.
@immutable
class PipelineStage {
  const PipelineStage({
    required this.seq,
    required this.stageId,
    required this.name,
    this.code = '',
    this.uses = const <StageUse>[],
    this.options = const <PipelineStage>[],
  });

  final int seq;
  final int stageId;
  final String code;
  final String name;

  /// In the order they were added.
  final List<StageUse> uses;

  /// The stages under a main node, the first the one an order goes through
  /// when nobody chooses. Empty for a stage of its own.
  final List<PipelineStage> options;

  bool get isMain => options.isNotEmpty;

  factory PipelineStage.fromJson(Map<String, dynamic> json) => PipelineStage(
    seq: (json['seq'] as num?)?.toInt() ?? 0,
    stageId: (json['stageId'] as num?)?.toInt() ?? 0,
    code: '${json['code'] ?? ''}',
    name: '${json['name'] ?? ''}',
    uses: [
      for (final entry in (json['uses'] as List?) ?? const [])
        if (entry is Map) ?StageUse.fromJson(entry.cast<String, dynamic>()),
    ],
    options: [
      for (final entry in (json['options'] as List?) ?? const [])
        if (entry is Map) PipelineStage.fromJson(entry.cast<String, dynamic>()),
    ],
  );
}

/// A named, ordered list of stages an order goes through (owner, 2026-12-14:
/// "there will be a standard or a default pipeline that will be used").
///
/// Not a [PartRoute]: that belongs to one part. An order is given one of
/// these, and its jobs keep their own copy of the stages, so changing a
/// pipeline never changes an order already running.
@immutable
class StagePipeline {
  const StagePipeline({
    required this.id,
    required this.name,
    required this.stages,
    this.isDefault = false,
    this.version,
    this.versionId,
    this.hasDraft = false,
    this.shape = 'list',
    bool? forOrders,
    this.graph,
  }) : _forOrders = forOrders;

  final int id;
  final String name;

  /// What an order gets when nobody chooses.
  final bool isDefault;

  /// The published version's stages as a list; empty when it splits,
  /// decides on the floor, or nothing is published yet ([shape]).
  final List<PipelineStage> stages;

  /// The published version's number (doc 21); null while only a draft.
  final int? version;

  /// A draft is being drawn, not yet published.
  final bool hasDraft;

  /// 'list' (an order can go through it today), 'graph' (it splits or
  /// decides on the floor: orders go through it from doc 21 P3) or 'none'
  /// (nothing published). A server from before versions says nothing: a
  /// list.
  final String shape;

  /// The published version's id: an order says the one it was written on,
  /// and is refused when another has been published since (doc 21 P3).
  final int? versionId;

  /// The published version as drawn, for one its [stages] cannot say
  /// ([shape] 'graph'); null for a list.
  final PipelineGraph? graph;

  final bool? _forOrders;

  /// New Order can give it to an order: as the server says (a list, or a
  /// graph whose only branches are decided with the order); a server from
  /// before doc 21 P3 says nothing, and then only a list can.
  bool get forOrders => _forOrders ?? (shape == 'list' && stages.isNotEmpty);

  /// Whether an order's pieces are divided on the floor (doc 21 P4): its
  /// published version splits or decides on the floor. An order on it gets
  /// every stage its pieces may go to.
  bool get lots => graph?.hasLots ?? false;

  /// The stages an order goes through, one after another: at each decision
  /// made when the order is taken (a main node, for a list), the way
  /// [choices] names by the decision's stage id, the first when none does.
  List<OrderStage> orderStages([Map<int, int> choices = const <int, int>{}]) {
    final drawn = graph;
    if (drawn == null) {
      return [
        for (final (i, main) in stages.indexed)
          if (main.isMain)
            OrderStage(
              seq: i + 1,
              stage:
                  main.options
                      .where((one) => one.stageId == choices[main.stageId])
                      .firstOrNull ??
                  main.options.first,
              groupName: main.name,
              ways: (mainStageId: main.stageId, options: main.options),
            )
          else
            OrderStage(seq: i + 1, stage: main),
      ];
    }
    final walked = drawn.hasLots
        ? drawn.lotPath(choices)
        : drawn.orderPath(choices);
    if (walked == null) return const <OrderStage>[];
    return [
      for (final (i, step) in walked.steps.indexed)
        OrderStage(
          seq: i + 1,
          stage: PipelineStage(
            seq: i + 1,
            stageId: step.node.stageId ?? 0,
            code: step.node.code,
            name: step.node.shown,
            uses: step.node.uses,
          ),
          groupName: step.groupName,
          nodeKey: step.node.key,
          ways: switch (walked.choices
              .where((one) => one.chosenStageId == step.node.stageId)
              .firstOrNull) {
            final decided? => (
              mainStageId: decided.decisionStageId,
              options: [
                for (final way in decided.ways)
                  PipelineStage(seq: 0, stageId: way.stageId, name: way.label),
              ],
            ),
            null => null,
          },
        ),
    ];
  }

  /// Every stage an order on it can go through, whichever ways it takes.
  Set<int> get allStageIds => {
    for (final s in stages) ...[
      s.stageId,
      for (final option in s.options) option.stageId,
    ],
    for (final node in graph?.nodes ?? const <PipelineGraphNode>[])
      if (node.kind == PipelineNodeKind.operation) ?node.stageId,
  };

  factory StagePipeline.fromJson(Map<String, dynamic> json) => StagePipeline(
    id: (json['id'] as num?)?.toInt() ?? 0,
    name: '${json['name'] ?? ''}',
    isDefault: json['isDefault'] == true,
    version: (json['version'] as num?)?.toInt(),
    versionId: (json['versionId'] as num?)?.toInt(),
    hasDraft: json['hasDraft'] == true,
    shape: switch (json['shape']) {
      final String said when said.isNotEmpty => said,
      _ => 'list',
    },
    forOrders: switch (json['forOrders']) {
      final bool said => said,
      _ => null,
    },
    graph: json['nodes'] is List
        ? PipelineGraph.fromJson({
            'pipelineId': json['id'],
            'name': json['name'],
            'versionId': json['versionId'],
            'version': json['version'],
            'status': 'published',
            'nodes': json['nodes'],
            'lines': json['lines'],
          })
        : null,
    stages: [
      for (final entry in (json['stages'] as List?) ?? const [])
        if (entry is Map) PipelineStage.fromJson(entry.cast<String, dynamic>()),
    ],
  );
}

/// One stage an order goes through ([StagePipeline.orderStages]), in its
/// place, with the decision it was chosen under and, when a way starts with
/// it, the ways it could have been.
@immutable
class OrderStage {
  const OrderStage({
    required this.seq,
    required this.stage,
    this.groupName = '',
    this.nodeKey = '',
    this.ways,
  });

  final int seq;
  final PipelineStage stage;

  /// The decision (or main node) it was chosen under; '' for none.
  final String groupName;

  /// Its node in the published version; '' for a list.
  final String nodeKey;

  /// The decision whose chosen way starts with it, and each of its ways by
  /// the stage it starts with.
  final ({int mainStageId, List<PipelineStage> options})? ways;
}
