import 'package:flutter/foundation.dart';

import 'stage_pipeline.dart';

/// A pipeline drawn as a graph (Docs/architecture/21-pipeline-builder.md;
/// owner, 2026-12-19: "This is something that I've intuitively wanted the
/// user to do and make for themselves"). The server's shape, read and sent
/// as it is: `backend/modules/process_routes/graphs.js` holds the rules, and
/// [checkPipelineGraph] repeats them here only to mark a node at once, before
/// the server's answer comes back.
enum PipelineNodeKind {
  start('Start'),
  operation('Stage'),
  split('Split'),
  decision('Decision'),
  merge('Merge'),
  end('End');

  const PipelineNodeKind(this.label);
  final String label;

  static PipelineNodeKind? fromApi(Object? value) =>
      values.where((one) => one.name == value).firstOrNull;

  /// Its ways out are named, and every one of them runs ([split]) or each
  /// piece goes one of them ([decision]).
  bool get branches => this == split || this == decision;
}

/// When a decision is made: when the order is taken (every piece goes the
/// way chosen in New Order) or on the floor (the operator says how many went
/// each way).
enum PipelineDecided {
  order('When the order is taken'),
  floor('On the floor');

  const PipelineDecided(this.label);
  final String label;

  static PipelineDecided? fromApi(Object? value) =>
      values.where((one) => one.name == value).firstOrNull;
}

/// Most ways out of a split or a decision (graphs.js MOST_WAYS).
const int kMostPipelineWays = 6;

/// Most nodes in one version (graphs.js MOST_NODES).
const int kMostPipelineNodes = 80;

/// The picture on a step's card in the steps list (doc 22 S1; the owner's
/// Figma bubbles), as graphs.js ICONS names them.
enum PipelineStepIcon {
  material('Material'),
  buying('Buying'),
  outside('Outside work'),
  shipping('Shipping'),
  machining('Machining'),
  quality('Quality check'),
  approval('Approval'),
  wait('Wait'),
  problem('Problem');

  const PipelineStepIcon(this.label);
  final String label;

  static PipelineStepIcon? fromApi(Object? value) =>
      values.where((one) => one.name == value).firstOrNull;
}

/// The longest a line under a step may be (graphs.js MOST_NOTE).
const int kMostPipelineNote = 120;

/// The longest pieces may be left at a step before the owner is told
/// (graphs.js MOST_NOTIFY_S).
const int kMostPipelineNotifyS = 90 * 24 * 3600;

/// The most times the same pieces go back down a way back (doc 22 S2).
const int kMostPipelineTimes = 9;

@immutable
class PipelineGraphNode {
  const PipelineGraphNode({
    required this.key,
    required this.kind,
    this.name = '',
    this.stageId,
    this.code = '',
    this.decided,
    this.uses = const <StageUse>[],
    this.icon,
    this.note = '',
    this.notifyAfterS,
  });

  /// Stable within a version; the lines name nodes by it.
  final String key;
  final PipelineNodeKind kind;

  /// The stage's name for a node that names one ([namesStage]); else the
  /// node's own label ("Batch split"), which may be empty.
  final String name;
  final int? stageId;
  final String code;

  /// Only for a decision.
  final PipelineDecided? decided;

  /// What a stage is done with; only an operation has any.
  final List<StageUse> uses;

  /// The picture on its card in the steps list; none chosen yet when null.
  final PipelineStepIcon? icon;

  /// The line under its title in the steps list ('' for none).
  final String note;

  /// How long pieces may wait here before the owner is told, in seconds;
  /// null for never (doc 22). Only where pieces wait ([holdsPieces]).
  final int? notifyAfterS;

  /// Pieces wait here: a stage, or a choice made on the floor (graphs.js
  /// holdsPieces). Only such a node can tell the owner about them.
  bool get holdsPieces =>
      kind == PipelineNodeKind.operation ||
      (kind == PipelineNodeKind.decision && decided == PipelineDecided.floor);

  /// An operation, or a decision made when the order is taken (a stage done
  /// one of several ways), names a stage of the stage master.
  bool get namesStage =>
      kind == PipelineNodeKind.operation ||
      (kind == PipelineNodeKind.decision && decided == PipelineDecided.order);

  /// What it is called on the drawing.
  String get shown => name.isNotEmpty
      ? name
      : switch (kind) {
          PipelineNodeKind.end => 'End product',
          _ => kind.label,
        };

  PipelineGraphNode copyWith({
    PipelineNodeKind? kind,
    String? name,
    PipelineDecided? decided,
    List<StageUse>? uses,
    bool forgetStage = false,
    PipelineStepIcon? icon,
    String? note,
    int? notifyAfterS,
    bool forgetNotify = false,
  }) {
    final next = PipelineGraphNode(
      key: key,
      kind: kind ?? this.kind,
      name: name ?? this.name,
      stageId: forgetStage ? null : stageId,
      code: forgetStage ? '' : code,
      decided: (kind ?? this.kind) == PipelineNodeKind.decision
          ? decided ?? this.decided ?? PipelineDecided.floor
          : null,
      uses: (kind ?? this.kind) == PipelineNodeKind.operation
          ? uses ?? this.uses
          : const <StageUse>[],
      icon: icon ?? this.icon,
      note: note ?? this.note,
      notifyAfterS: forgetNotify ? null : notifyAfterS ?? this.notifyAfterS,
    );
    // A node pieces no longer wait at has nothing to tell.
    return next.holdsPieces || next.notifyAfterS == null
        ? next
        : PipelineGraphNode(
            key: next.key,
            kind: next.kind,
            name: next.name,
            stageId: next.stageId,
            code: next.code,
            decided: next.decided,
            uses: next.uses,
            icon: next.icon,
            note: next.note,
          );
  }

  static PipelineGraphNode? fromJson(Map<String, dynamic> json) {
    final kind = PipelineNodeKind.fromApi(json['kind']);
    if (kind == null) return null;
    return PipelineGraphNode(
      key: '${json['key'] ?? ''}',
      kind: kind,
      name: '${json['name'] ?? ''}',
      stageId: (json['stageId'] as num?)?.toInt(),
      code: '${json['code'] ?? ''}',
      decided: kind == PipelineNodeKind.decision
          ? PipelineDecided.fromApi(json['decidedWhen']) ??
                PipelineDecided.floor
          : null,
      uses: [
        for (final entry in (json['uses'] as List?) ?? const [])
          if (entry is Map) ?StageUse.fromJson(entry.cast<String, dynamic>()),
      ],
      icon: PipelineStepIcon.fromApi(json['icon']),
      note: '${json['note'] ?? ''}',
      notifyAfterS: (json['notifyAfterS'] as num?)?.toInt(),
    );
  }

  /// As the server takes it. A machine or bench no longer in its list is
  /// left out: it goes at the next change.
  Map<String, dynamic> toJson() => <String, dynamic>{
    'key': key,
    'kind': kind.name,
    'name': name,
    if (decided != null) 'decidedWhen': decided!.name,
    if (kind == PipelineNodeKind.operation)
      'uses': [
        for (final use in uses)
          if (!use.gone) use.toJson(),
      ],
    if (icon != null) 'icon': icon!.name,
    if (note.isNotEmpty) 'note': note,
    if (holdsPieces && notifyAfterS != null) 'notifyAfterS': notifyAfterS,
  };

  @override
  bool operator ==(Object other) =>
      other is PipelineGraphNode &&
      other.key == key &&
      other.kind == kind &&
      other.name == name &&
      other.stageId == stageId &&
      other.decided == decided &&
      listEquals(other.uses, uses) &&
      other.icon == icon &&
      other.note == note &&
      other.notifyAfterS == notifyAfterS;

  @override
  int get hashCode => Object.hash(
    key,
    kind,
    name,
    stageId,
    decided,
    Object.hashAll(uses),
    icon,
    note,
    notifyAfterS,
  );
}

@immutable
class PipelineLine {
  const PipelineLine({
    required this.from,
    required this.to,
    this.label = '',
    this.back = false,
    this.mostTimes,
  });

  final String from;
  final String to;

  /// The way's name, on a line out of a split or a decision.
  final String label;

  /// A way back to an earlier stage (doc 22 S2; owner, 2026-12-22: "if it
  /// fails, rework and inspect again, up to 2 times"): pieces sent down it
  /// go round again, at most [mostTimes] times.
  final bool back;
  final int? mostTimes;

  PipelineLine copyWith({
    String? from,
    String? to,
    String? label,
    int? mostTimes,
  }) => PipelineLine(
    from: from ?? this.from,
    to: to ?? this.to,
    label: label ?? this.label,
    back: back,
    mostTimes: back ? (mostTimes ?? this.mostTimes) : null,
  );

  factory PipelineLine.fromJson(Map<String, dynamic> json) {
    final back = json['back'] == true;
    return PipelineLine(
      from: '${json['from'] ?? ''}',
      to: '${json['to'] ?? ''}',
      label: '${json['label'] ?? ''}',
      back: back,
      mostTimes: back ? (json['mostTimes'] as num?)?.toInt() : null,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'from': from,
    'to': to,
    'label': label,
    if (back) 'back': true,
    if (back) 'mostTimes': mostTimes,
  };

  @override
  bool operator ==(Object other) =>
      other is PipelineLine &&
      other.from == from &&
      other.to == to &&
      other.label == label &&
      other.back == back &&
      other.mostTimes == mostTimes;

  @override
  int get hashCode => Object.hash(from, to, label, back, mostTimes);
}

/// A rule a version breaks, about [node] (null: the pipeline as a whole).
@immutable
class PipelineProblem {
  const PipelineProblem({required this.code, this.node, required this.message});

  final String code;
  final String? node;
  final String message;

  factory PipelineProblem.fromJson(Map<String, dynamic> json) =>
      PipelineProblem(
        code: '${json['code'] ?? ''}',
        node: json['node'] == null ? null : '${json['node']}',
        message: '${json['message'] ?? ''}',
      );

  @override
  bool operator ==(Object other) =>
      other is PipelineProblem &&
      other.code == code &&
      other.node == node &&
      other.message == message;

  @override
  int get hashCode => Object.hash(code, node, message);
}

/// One version of a pipeline: a draft (changed), published (never changed)
/// or retired (the one published before).
@immutable
class PipelineGraph {
  const PipelineGraph({
    required this.pipelineId,
    required this.name,
    this.isDefault = false,
    this.versionId = 0,
    this.version = 0,
    this.status = 'draft',
    this.revision = 0,
    this.publishedAt,
    required this.nodes,
    required this.lines,
    this.problems = const <PipelineProblem>[],
  });

  final int pipelineId;
  final String name;
  final bool isDefault;
  final int versionId;
  final int version;
  final String status;

  /// Counted up by every save of a draft: a save names the one it changes,
  /// so two people never overwrite each other unseen.
  final int revision;
  final String? publishedAt;
  final List<PipelineGraphNode> nodes;

  /// In the order they leave a node: the ways of a split, left to right.
  final List<PipelineLine> lines;
  final List<PipelineProblem> problems;

  bool get isDraft => status == 'draft';
  bool get isPublished => status == 'published';

  /// Start then End: what a new pipeline is drawn from.
  static const List<PipelineGraphNode> blankNodes = <PipelineGraphNode>[
    PipelineGraphNode(
      key: 'start',
      kind: PipelineNodeKind.start,
      name: 'Start',
    ),
    PipelineGraphNode(
      key: 'end',
      kind: PipelineNodeKind.end,
      name: 'End product',
    ),
  ];
  static const List<PipelineLine> blankLines = <PipelineLine>[
    PipelineLine(from: 'start', to: 'end'),
  ];

  PipelineGraphNode? node(String key) =>
      nodes.where((one) => one.key == key).firstOrNull;

  /// The lines on out of [key]: a way back (doc 22 S2) is not one.
  List<PipelineLine> out(String key) => [
    for (final line in lines)
      if (line.from == key && !line.back) line,
  ];

  /// The lines on into [key]: a way back to it is not one.
  List<PipelineLine> into(String key) => [
    for (final line in lines)
      if (line.to == key && !line.back) line,
  ];

  /// Every line out of [key], ways back among them, in the order drawn.
  List<PipelineLine> allOut(String key) => [
    for (final line in lines)
      if (line.from == key) line,
  ];

  /// The way back out of [key], if it has one.
  PipelineLine? backFrom(String key) =>
      lines.where((line) => line.from == key && line.back).firstOrNull;

  List<PipelineProblem> problemsOf(String key) => [
    for (final one in problems)
      if (one.node == key) one,
  ];

  /// The same version drawn with [nodes] and [lines], its problems found
  /// again here (the server's answer replaces them).
  PipelineGraph drawn({
    List<PipelineGraphNode>? nodes,
    List<PipelineLine>? lines,
    Set<int> repeatable = const <int>{},
  }) {
    final n = List<PipelineGraphNode>.unmodifiable(nodes ?? this.nodes);
    final l = List<PipelineLine>.unmodifiable(lines ?? this.lines);
    return copyWith(
      nodes: n,
      lines: l,
      problems: checkPipelineGraph(n, l, repeatable: repeatable),
    );
  }

  PipelineGraph copyWith({
    String? name,
    bool? isDefault,
    int? versionId,
    int? version,
    String? status,
    int? revision,
    String? publishedAt,
    List<PipelineGraphNode>? nodes,
    List<PipelineLine>? lines,
    List<PipelineProblem>? problems,
  }) => PipelineGraph(
    pipelineId: pipelineId,
    name: name ?? this.name,
    isDefault: isDefault ?? this.isDefault,
    versionId: versionId ?? this.versionId,
    version: version ?? this.version,
    status: status ?? this.status,
    revision: revision ?? this.revision,
    publishedAt: publishedAt ?? this.publishedAt,
    nodes: nodes ?? this.nodes,
    lines: lines ?? this.lines,
    problems: problems ?? this.problems,
  );

  factory PipelineGraph.fromJson(Map<String, dynamic> json) => PipelineGraph(
    pipelineId: (json['pipelineId'] as num?)?.toInt() ?? 0,
    name: '${json['name'] ?? ''}',
    isDefault: json['isDefault'] == true,
    versionId: (json['versionId'] as num?)?.toInt() ?? 0,
    version: (json['version'] as num?)?.toInt() ?? 0,
    status: '${json['status'] ?? 'draft'}',
    revision: (json['revision'] as num?)?.toInt() ?? 0,
    publishedAt: json['publishedAt'] as String?,
    nodes: List.unmodifiable([
      for (final entry in (json['nodes'] as List?) ?? const [])
        if (entry is Map)
          ?PipelineGraphNode.fromJson(entry.cast<String, dynamic>()),
    ]),
    lines: List.unmodifiable([
      for (final entry in (json['lines'] as List?) ?? const [])
        if (entry is Map) PipelineLine.fromJson(entry.cast<String, dynamic>()),
    ]),
    problems: List.unmodifiable([
      for (final entry in (json['problems'] as List?) ?? const [])
        if (entry is Map)
          PipelineProblem.fromJson(entry.cast<String, dynamic>()),
    ]),
  );

  /// What a save sends: the nodes and the lines.
  Map<String, dynamic> drawingJson() => <String, dynamic>{
    'nodes': [for (final node in nodes) node.toJson()],
    'lines': [for (final line in lines) line.toJson()],
  };

  /// The same drawing: nodes, lines and their order.
  bool sameDrawing(PipelineGraph other) =>
      listEquals(nodes, other.nodes) && listEquals(lines, other.lines);
}

/// One stage an order goes through on a published graph (doc 21 P3), with
/// the name of the decision it was chosen under ('' for none).
typedef PipelineOrderStep = ({PipelineGraphNode node, String groupName});

/// A decision made when the order is taken, on the way an order goes: its
/// stage, the stage the chosen way starts with, and each way by the stage it
/// starts with and its label.
typedef PipelineOrderChoice = ({
  int decisionStageId,
  int chosenStageId,
  List<({int stageId, String label})> ways,
});

/// The way an order goes through a published graph (doc 21 P3), as the
/// server's orderPath walks it.
extension PipelineOrderPath on PipelineGraph {
  /// The stages, one after another, going at each decision made when the
  /// order is taken the way [choices] names (the decision's stage id to the
  /// stage id the way starts with), the first when none does; and those
  /// decisions. Null when the pieces are split or decided on the floor, or
  /// the graph cannot be walked.
  ({List<PipelineOrderStep> steps, List<PipelineOrderChoice> choices})?
  orderPath([Map<int, int> choices = const <int, int>{}]) {
    final starts = [
      for (final one in nodes)
        if (one.kind == PipelineNodeKind.start) one,
    ];
    if (starts.length != 1) return null;
    PipelineGraphNode? only(String key) {
      final ways = out(key);
      return ways.length == 1 ? node(ways.single.to) : null;
    }

    final steps = <PipelineOrderStep>[];
    final chosen = <PipelineOrderChoice>[];
    final under = <String>[];
    var at = only(starts.single.key);
    for (var guard = 0; at != null && guard <= nodes.length; guard++) {
      final here = at;
      switch (here.kind) {
        case PipelineNodeKind.end:
          return (steps: steps, choices: chosen);
        case PipelineNodeKind.operation:
          steps.add((node: here, groupName: under.lastOrNull ?? ''));
          at = only(here.key);
        case PipelineNodeKind.merge:
          if (under.isNotEmpty) under.removeLast();
          at = only(here.key);
        case PipelineNodeKind.decision
            when here.decided == PipelineDecided.order:
          final ways = [
            for (final line in out(here.key))
              if (node(line.to) case final first?)
                (stageId: first.stageId ?? 0, label: line.label, to: first),
          ];
          if (ways.isEmpty) return null;
          final wanted = choices[here.stageId];
          final way =
              ways.where((one) => one.stageId == wanted).firstOrNull ??
              ways.first;
          chosen.add((
            decisionStageId: here.stageId ?? 0,
            chosenStageId: way.stageId,
            ways: [
              for (final one in ways)
                (
                  stageId: one.stageId,
                  label: one.label.isEmpty ? one.to.shown : one.label,
                ),
            ],
          ));
          under.add(here.shown);
          at = way.to;
        default:
          return null;
      }
    }
    return null;
  }

  /// Whether an order's pieces are divided on the floor: it splits, or
  /// decides on the floor (doc 21 P4). They are kept as lots at each node.
  bool get hasLots => nodes.any(
    (one) =>
        one.kind == PipelineNodeKind.split ||
        (one.kind == PipelineNodeKind.decision &&
            one.decided != PipelineDecided.order),
  );

  /// The stages an order goes through on a graph with lots, as the server's
  /// lotPath: every way of a split or a floor decision, since its pieces may
  /// go down any of them, and at a decision made with the order only the way
  /// [choices] names (the first when none does). Each way whole, one after
  /// another; what follows a merge after all the ways into it. Null when it
  /// cannot be walked to the End.
  ({List<PipelineOrderStep> steps, List<PipelineOrderChoice> choices})?
  lotPath([Map<int, int> choices = const <int, int>{}]) {
    final starts = [
      for (final one in nodes)
        if (one.kind == PipelineNodeKind.start) one,
    ];
    if (starts.length != 1) return null;
    bool byOrder(PipelineGraphNode one) =>
        one.kind == PipelineNodeKind.decision &&
        one.decided == PipelineDecided.order;
    final chosen = <String, PipelineOrderChoice>{};
    List<PipelineLine> ahead(PipelineGraphNode one) {
      final lines = out(one.key).toList();
      if (!byOrder(one)) return lines;
      final ways = [
        for (final line in lines)
          if (node(line.to) case final first?)
            (
              stageId: first.stageId ?? 0,
              label: line.label,
              to: first,
              line: line,
            ),
      ];
      if (ways.isEmpty) return const <PipelineLine>[];
      final wanted = choices[one.stageId];
      final way =
          ways.where((w) => w.stageId == wanted).firstOrNull ?? ways.first;
      chosen[one.key] = (
        decisionStageId: one.stageId ?? 0,
        chosenStageId: way.stageId,
        ways: [
          for (final w in ways)
            (stageId: w.stageId, label: w.label.isEmpty ? w.to.shown : w.label),
        ],
      );
      return [way.line];
    }

    // The nodes pieces can reach, and how many reachable lines lead in.
    final reached = <String>{};
    final todo = [starts.single.key];
    while (todo.isNotEmpty) {
      final key = todo.removeLast();
      final here = node(key);
      if (here == null || !reached.add(key)) continue;
      for (final line in ahead(here)) {
        todo.add(line.to);
      }
    }
    if (!reached.any((key) => node(key)?.kind == PipelineNodeKind.end)) {
      return null;
    }
    final waiting = {for (final key in reached) key: 0};
    for (final key in reached) {
      for (final line in ahead(node(key)!)) {
        waiting[line.to] = (waiting[line.to] ?? 0) + 1;
      }
    }
    // Ready nodes on a stack, so each way is walked whole before the next.
    final group = <String, List<String>>{};
    final steps = <PipelineOrderStep>[];
    final stack = [starts.single.key];
    while (stack.isNotEmpty) {
      final here = node(stack.removeLast())!;
      final under = group[here.key] ?? const <String>[];
      if (here.kind == PipelineNodeKind.operation) {
        steps.add((
          node: here,
          groupName: under.where((one) => one.isNotEmpty).lastOrNull ?? '',
        ));
      }
      final opened = byOrder(here)
          ? [...under, here.shown]
          : here.kind == PipelineNodeKind.split ||
                here.kind == PipelineNodeKind.decision
          ? [...under, '']
          : here.kind == PipelineNodeKind.merge && under.isNotEmpty
          ? under.sublist(0, under.length - 1)
          : under;
      final ways = ahead(here);
      for (var i = ways.length - 1; i >= 0; i--) {
        final to = ways[i].to;
        group.putIfAbsent(to, () => opened);
        waiting[to] = (waiting[to] ?? 1) - 1;
        if (waiting[to] == 0) stack.add(to);
      }
    }
    return (steps: steps, choices: [for (final one in nodes) ?chosen[one.key]]);
  }

  /// Whether an order can go through it, as the server's takesOrders: from
  /// its Start, and down every way of every decision made with the order, to
  /// the End. One that splits or decides on the floor keeps lots (doc 21 P4).
  bool get takesOrders {
    final walk = hasLots ? lotPath : orderPath;
    for (final decision in nodes) {
      if (decision.kind != PipelineNodeKind.decision ||
          decision.decided != PipelineDecided.order) {
        continue;
      }
      for (final line in out(decision.key)) {
        final first = node(line.to);
        if (first == null || !first.namesStage) return false;
        if (walk({decision.stageId ?? 0: first.stageId ?? 0}) == null) {
          return false;
        }
      }
    }
    final walked = walk();
    return walked != null && walked.steps.isNotEmpty;
  }
}

/// One entry of a pipeline's versions, newest first.
@immutable
class PipelineVersionInfo {
  const PipelineVersionInfo({
    required this.versionId,
    required this.version,
    required this.status,
    this.revision = 0,
    this.createdAt,
    this.publishedAt,
  });

  final int versionId;
  final int version;
  final String status;
  final int revision;
  final String? createdAt;
  final String? publishedAt;

  factory PipelineVersionInfo.fromJson(Map<String, dynamic> json) =>
      PipelineVersionInfo(
        versionId: (json['versionId'] as num?)?.toInt() ?? 0,
        version: (json['version'] as num?)?.toInt() ?? 0,
        status: '${json['status'] ?? ''}',
        revision: (json['revision'] as num?)?.toInt() ?? 0,
        createdAt: json['createdAt'] as String?,
        publishedAt: json['publishedAt'] as String?,
      );
}

// -- the rules (graphs.js check, the same codes and words) -------------------

const Map<PipelineNodeKind, (int, int, int, int)> _shape = {
  // in least, in most, out least, out most
  PipelineNodeKind.start: (0, 0, 1, 1),
  PipelineNodeKind.operation: (1, 1, 1, 1),
  PipelineNodeKind.split: (1, 1, 2, kMostPipelineWays),
  PipelineNodeKind.decision: (1, 1, 2, kMostPipelineWays),
  PipelineNodeKind.merge: (2, 12, 1, 1),
  PipelineNodeKind.end: (1, 1, 0, 0),
};

String _word(PipelineGraphNode node) => node.name.isNotEmpty
    ? node.name
    : switch (node.kind) {
        PipelineNodeKind.start => 'Start',
        PipelineNodeKind.operation => 'A stage',
        PipelineNodeKind.split => 'A split',
        PipelineNodeKind.decision => 'A decision',
        PipelineNodeKind.merge => 'A merge',
        PipelineNodeKind.end => 'End',
      };

String _linesSaid(String name, String way, int count, int least, int most) {
  final wanted = least == most
      ? '$least'
      : most >= 12
      ? 'at least $least'
      : '$least to $most';
  String lines(int n) => '$n line${n == 1 ? '' : 's'}';
  if (least == 0 && most == 0) return 'No line goes $way $name.';
  return '$name takes $wanted line${least == 1 && most == 1 ? '' : 's'} '
      '$way it, not ${lines(count)}.';
}

/// Every rule [nodes] and [lines] break, as the server says them. A stage
/// is found by its id, or by its name while it has none yet; [repeatable]
/// stages may come twice.
List<PipelineProblem> checkPipelineGraph(
  List<PipelineGraphNode> nodes,
  List<PipelineLine> lines, {
  Set<int> repeatable = const <int>{},
}) {
  final problems = <PipelineProblem>[];
  void say(String code, String? node, String message) =>
      problems.add(PipelineProblem(code: code, node: node, message: message));

  final starts = [
    for (final node in nodes)
      if (node.kind == PipelineNodeKind.start) node,
  ];
  final ends = [
    for (final node in nodes)
      if (node.kind == PipelineNodeKind.end) node,
  ];
  if (starts.length != 1) {
    say(
      'start_count',
      starts.length > 1 ? starts[1].key : null,
      starts.isNotEmpty
          ? 'A pipeline has one Start.'
          : 'A pipeline needs a Start.',
    );
  }
  if (ends.length != 1) {
    say(
      'end_count',
      ends.length > 1 ? ends[1].key : null,
      ends.isNotEmpty ? 'A pipeline has one End.' : 'A pipeline needs an End.',
    );
  }

  // A way back (doc 22 S2) is one of its node's lines out, but no line on
  // into the stage it goes back to.
  final out = {for (final node in nodes) node.key: <PipelineLine>[]};
  final into = {for (final node in nodes) node.key: <PipelineLine>[]};
  final intoAll = {for (final node in nodes) node.key: <PipelineLine>[]};
  final ahead = {for (final node in nodes) node.key: <PipelineLine>[]};
  for (final line in lines) {
    out[line.from]?.add(line);
    intoAll[line.to]?.add(line);
    if (line.back) continue;
    into[line.to]?.add(line);
    ahead[line.from]?.add(line);
  }

  for (final node in nodes) {
    final (inLeast, inMost, outLeast, outMost) = _shape[node.kind]!;
    final ins = into[node.key]!.length;
    final outs = out[node.key]!.length;
    if (ins < inLeast || ins > inMost) {
      say(
        'node_lines_in',
        node.key,
        _linesSaid(_word(node), 'into', ins, inLeast, inMost),
      );
    }
    if (outs < outLeast || outs > outMost) {
      say(
        'node_lines_out',
        node.key,
        _linesSaid(_word(node), 'out of', outs, outLeast, outMost),
      );
    }
    if (node.kind.branches) {
      final labels = <String>{};
      for (final line in out[node.key]!) {
        if (line.label.isEmpty) {
          say(
            'line_label_missing',
            node.key,
            'Name each way out of ${_word(node)}.',
          );
          break;
        }
        if (!labels.add(line.label.toLowerCase())) {
          say(
            'line_label_twice',
            node.key,
            'Two ways out of ${_word(node)} are called ${line.label}.',
          );
          break;
        }
      }
    }
    // An order chooses the way of a decision made when it is taken by the
    // stage the way starts with (doc 21 P3), so every way starts with one.
    if (node.kind == PipelineNodeKind.decision &&
        node.decided == PipelineDecided.order &&
        out[node.key]!.any(
          (line) =>
              !(nodes
                      .where((one) => one.key == line.to)
                      .firstOrNull
                      ?.namesStage ??
                  false),
        )) {
      say(
        'decision_way_stage',
        node.key,
        'Each way out of ${_word(node)} starts with a stage: an order '
            'chooses the way by it.',
      );
    }
  }

  Set<String> walk(String from, Iterable<String> Function(String) next) {
    final reached = <String>{};
    final todo = [from];
    while (todo.isNotEmpty) {
      final key = todo.removeLast();
      if (!reached.add(key)) continue;
      todo.addAll(next(key));
    }
    return reached;
  }

  if (starts.length == 1) {
    final reached = walk(
      starts.first.key,
      (key) => [for (final line in out[key] ?? const []) line.to],
    );
    for (final node in nodes) {
      if (!reached.contains(node.key)) {
        say(
          'node_unreachable',
          node.key,
          'Nothing leads to ${_word(node)} from the Start.',
        );
      }
    }
  }
  if (ends.length == 1) {
    final reaches = walk(
      ends.first.key,
      (key) => [for (final line in intoAll[key] ?? const []) line.from],
    );
    for (final node in nodes) {
      if (!reaches.contains(node.key)) {
        say(
          'node_dead_end',
          node.key,
          '${_word(node)} does not lead to the End.',
        );
      }
    }
  }

  final left = {for (final node in nodes) node.key: into[node.key]!.length};
  final ready = [
    for (final node in nodes)
      if (left[node.key] == 0) node.key,
  ];
  var done = 0;
  while (ready.isNotEmpty) {
    final key = ready.removeLast();
    done += 1;
    for (final line in ahead[key]!) {
      left[line.to] = left[line.to]! - 1;
      if (left[line.to] == 0) ready.add(line.to);
    }
  }
  if (done < nodes.length) {
    final inLoop = nodes.firstWhere((node) => left[node.key]! > 0);
    say(
      'pipeline_loop',
      inLoop.key,
      '${_word(inLoop)} leads back round to itself. Pieces only go forward.',
    );
  }

  // A way back goes from a stage, or a decision made on the floor, to an
  // earlier stage, once someone on the floor has decided which pieces go.
  final byKey = {for (final node in nodes) node.key: node};
  Set<String> forwardFrom(String key) =>
      walk(key, (at) => [for (final line in ahead[at] ?? const []) line.to]);
  for (final line in lines.where((one) => one.back)) {
    final from = byKey[line.from];
    final to = byKey[line.to];
    if (from == null || to == null) continue;
    final floor =
        from.kind == PipelineNodeKind.decision &&
        from.decided != PipelineDecided.order;
    if (from.kind != PipelineNodeKind.operation && !floor) {
      say(
        'back_from',
        from.key,
        'Pieces go back from a stage, or from a decision made on the '
            'floor: ${_word(from)} is neither.',
      );
      continue;
    }
    if (to.kind != PipelineNodeKind.operation) {
      say(
        'back_to',
        from.key,
        'Pieces go back to a stage, not to ${_word(to)}.',
      );
      continue;
    }
    final after = forwardFrom(to.key);
    if (!after.contains(from.key)) {
      say(
        'back_not_back',
        from.key,
        '${_word(to)} does not come before ${_word(from)}: a way back goes '
            'to an earlier step.',
      );
      continue;
    }
    final decided = nodes.any(
      (node) =>
          node.kind == PipelineNodeKind.decision &&
          node.decided != PipelineDecided.order &&
          after.contains(node.key) &&
          forwardFrom(node.key).contains(from.key),
    );
    if (!decided) {
      say(
        'back_undecided',
        from.key,
        'Pieces would always go back from ${_word(from)}: decide on the '
            'floor which ones go back, before it.',
      );
    }
  }

  final seen = <Object>{};
  for (final node in nodes) {
    if (!node.namesStage || node.name.isEmpty) continue;
    final Object id = node.stageId ?? node.name.toLowerCase();
    if (!seen.add(id) && !repeatable.contains(node.stageId)) {
      say(
        'route_stage_repeated',
        node.key,
        '${node.name} is already in this pipeline.',
      );
    }
  }
  return problems;
}

// -- today's list as a graph, and back (graphs.js listToGraph/graphToList) ---

/// [stages] (each main node with the nodes under it) as a graph: Start, each
/// stage, each main node a decision made when the order is taken whose ways
/// meet at a merge, End.
({List<PipelineGraphNode> nodes, List<PipelineLine> lines}) pipelineListToGraph(
  List<PipelineStage> stages,
) {
  final nodes = <PipelineGraphNode>[PipelineGraph.blankNodes.first];
  final lines = <PipelineLine>[];
  var last = 'start';
  var place = 0;
  for (final stage in stages) {
    place += 1;
    final key = 'n$place';
    if (!stage.isMain) {
      nodes.add(
        PipelineGraphNode(
          key: key,
          kind: PipelineNodeKind.operation,
          name: stage.name,
          stageId: stage.stageId,
          code: stage.code,
          uses: stage.uses,
        ),
      );
      lines.add(PipelineLine(from: last, to: key));
      last = key;
      continue;
    }
    nodes.add(
      PipelineGraphNode(
        key: key,
        kind: PipelineNodeKind.decision,
        name: stage.name,
        stageId: stage.stageId,
        code: stage.code,
        decided: PipelineDecided.order,
      ),
    );
    lines.add(PipelineLine(from: last, to: key));
    final merge = 'm$place';
    for (final option in stage.options) {
      place += 1;
      final way = 'n$place';
      nodes.add(
        PipelineGraphNode(
          key: way,
          kind: PipelineNodeKind.operation,
          name: option.name,
          stageId: option.stageId,
          code: option.code,
          uses: option.uses,
        ),
      );
      lines
        ..add(PipelineLine(from: key, to: way, label: option.name))
        ..add(PipelineLine(from: way, to: merge));
    }
    nodes.add(PipelineGraphNode(key: merge, kind: PipelineNodeKind.merge));
    last = merge;
  }
  nodes.add(PipelineGraph.blankNodes.last);
  lines.add(PipelineLine(from: last, to: 'end'));
  return (nodes: nodes, lines: lines);
}

/// [graph] as today's list of stages, for New Order until orders go through
/// graphs (doc 21 P3): null when it splits, decides on the floor, or is not
/// one line from Start to End.
List<PipelineStage>? pipelineGraphToList(PipelineGraph graph) {
  final starts = [
    for (final node in graph.nodes)
      if (node.kind == PipelineNodeKind.start) node,
  ];
  if (starts.length != 1) return null;
  PipelineGraphNode? only(String key) {
    final out = graph.out(key);
    return out.length == 1 ? graph.node(out.first.to) : null;
  }

  var seq = 0;
  PipelineStage stageOf(PipelineGraphNode node, [List<PipelineStage>? under]) {
    seq += 1;
    return PipelineStage(
      seq: seq,
      stageId: node.stageId ?? 0,
      code: node.code,
      name: node.name,
      uses: node.uses,
      options: under ?? const <PipelineStage>[],
    );
  }

  final stages = <PipelineStage>[];
  var at = only(starts.first.key);
  for (var guard = 0; at != null && guard <= graph.nodes.length; guard += 1) {
    final here = at;
    if (here.kind == PipelineNodeKind.end) return stages;
    if (here.kind == PipelineNodeKind.operation) {
      stages.add(stageOf(here));
      at = only(here.key);
      continue;
    }
    if (here.kind != PipelineNodeKind.decision ||
        here.decided != PipelineDecided.order) {
      return null;
    }
    seq += 1;
    final mainSeq = seq;
    final options = <PipelineStage>[];
    PipelineGraphNode? merge;
    for (final line in graph.out(here.key)) {
      final way = graph.node(line.to);
      final next = way?.kind == PipelineNodeKind.operation
          ? only(way!.key)
          : null;
      if (next == null ||
          next.kind != PipelineNodeKind.merge ||
          (merge != null && merge.key != next.key)) {
        return null;
      }
      merge = next;
      options.add(stageOf(way!));
    }
    if (merge == null ||
        graph.out(here.key).length != graph.into(merge.key).length) {
      return null;
    }
    stages.add(
      PipelineStage(
        seq: mainSeq,
        stageId: here.stageId ?? 0,
        code: here.code,
        name: here.name,
        options: List.unmodifiable(options),
      ),
    );
    at = only(merge.key);
  }
  return null;
}

// -- changes the builder makes -----------------------------------------------
//
// Each answers a new drawing, never changes the one it is given. They keep a
// pipeline drawn the way the builder lays it out: a split or a decision with
// its ways side by side, meeting again at its merge.

extension PipelineGraphEdits on PipelineGraph {
  /// A key no node of this version has.
  String freshKey([Set<String> taken = const <String>{}]) {
    var most = 0;
    for (final node in nodes) {
      final match = RegExp(r'^k(\d+)$').firstMatch(node.key);
      if (match != null) {
        final n = int.parse(match.group(1)!);
        if (n > most) most = n;
      }
    }
    var n = most + 1;
    while (taken.contains('k$n') || node('k$n') != null) {
      n += 1;
    }
    return 'k$n';
  }

  /// Whether the way that starts with [way] ends by going back to an
  /// earlier stage (doc 22 S2): it is a way back, or its stages run on to
  /// one with a way back and nothing after it.
  bool goesBack(PipelineLine way) {
    if (way.back) return true;
    final seen = <String>{way.from};
    String? at = way.to;
    while (at != null && seen.add(at)) {
      final here = node(at);
      if (here == null || here.kind != PipelineNodeKind.operation) return false;
      final on = out(at);
      if (on.isEmpty) return backFrom(at) != null;
      if (on.length != 1) return false;
      at = on.single.to;
    }
    return false;
  }

  /// The one way on out of [key] when every other way goes back (doc 22
  /// S2): the run goes on down it, with no merge. Null otherwise.
  PipelineLine? onwardOf(String key) {
    final ways = allOut(key);
    if (!ways.any(goesBack)) return null;
    final on = [
      for (final way in ways)
        if (!goesBack(way)) way,
    ];
    return on.length == 1 ? on.single : null;
  }

  /// The earlier stages a way back out of [key] can go to: those [key] is
  /// reached from, nearest last.
  List<PipelineGraphNode> backTargets(String key) {
    final found = <PipelineGraphNode>[];
    final seen = <String>{};
    final todo = [key];
    while (todo.isNotEmpty) {
      final at = todo.removeLast();
      for (final line in into(at)) {
        if (!seen.add(line.from)) continue;
        final from = node(line.from);
        if (from != null && from.kind == PipelineNodeKind.operation) {
          found.add(from);
        }
        todo.add(line.from);
      }
    }
    final order = {for (var i = 0; i < nodes.length; i += 1) nodes[i].key: i};
    return found..sort((a, b) => order[a.key]!.compareTo(order[b.key]!));
  }

  /// The nodes pieces go round again, way back by way back: from the stage
  /// it goes to on to the node it leaves from, both included.
  Set<String> get loopNodes {
    Set<String> ahead(String from) {
      final seen = <String>{};
      final todo = [from];
      while (todo.isNotEmpty) {
        final at = todo.removeLast();
        if (!seen.add(at)) continue;
        for (final line in out(at)) {
          todo.add(line.to);
        }
      }
      return seen;
    }

    final found = <String>{};
    for (final line in lines.where((one) => one.back)) {
      for (final key in ahead(line.to)) {
        if (ahead(key).contains(line.from)) found.add(key);
      }
    }
    return found;
  }

  /// Where the ways out of [key] meet again: the first node every one of
  /// them reaches. Null when they never meet, or when all but one go back.
  String? mergeOf(String key) {
    final all = allOut(key);
    final ways = [
      for (final way in all)
        if (!goesBack(way)) way,
    ];
    if (ways.length < all.length && ways.length < 2) return null;
    if (ways.isEmpty) return null;
    Set<String> reach(String from) {
      final seen = <String>{};
      final todo = [from];
      while (todo.isNotEmpty) {
        final at = todo.removeLast();
        if (!seen.add(at)) continue;
        for (final line in out(at)) {
          todo.add(line.to);
        }
      }
      return seen;
    }

    Set<String>? common;
    for (final way in ways) {
      final reached = reach(way.to);
      common = common == null ? reached : common.intersection(reached);
    }
    if (common == null || common.isEmpty) return null;
    // Nearest first: breadth first from [key].
    final seen = <String>{key};
    final queue = [for (final way in ways) way.to];
    while (queue.isNotEmpty) {
      final at = queue.removeAt(0);
      if (!seen.add(at)) continue;
      if (common.contains(at)) return at;
      for (final line in out(at)) {
        queue.add(line.to);
      }
    }
    return null;
  }

  /// Every node between [key] and its merge, neither included; with no
  /// merge, those on the ways that go back.
  Set<String> inside(String key) {
    final merge = mergeOf(key);
    final found = <String>{};
    final todo = [
      for (final line in out(key))
        if (merge != null || goesBack(line)) line.to,
    ];
    while (todo.isNotEmpty) {
      final at = todo.removeLast();
      if (at == merge || at == key || !found.add(at)) continue;
      for (final line in out(at)) {
        todo.add(line.to);
      }
    }
    return found;
  }

  /// [node] put on [line] (from → to): an operation in its place on it; a
  /// split or a decision with its merge, the line running through its one
  /// way until another is added.
  PipelineGraph insertOn(
    PipelineLine line,
    PipelineGraphNode node, {
    String? firstWay,
  }) {
    final at = lines.indexOf(line);
    if (at < 0) return this;
    final next = [...lines]..removeAt(at);
    final added = <PipelineLine>[
      PipelineLine(from: line.from, to: node.key, label: line.label),
    ];
    final newNodes = [...nodes];
    final before = nodes.indexWhere((one) => one.key == line.to);
    if (node.kind.branches) {
      final merge = freshKey({node.key});
      added
        ..add(
          PipelineLine(from: node.key, to: merge, label: firstWay ?? 'Way 1'),
        )
        ..add(PipelineLine(from: merge, to: line.to));
      newNodes.insertAll(before < 0 ? newNodes.length : before, [
        node,
        PipelineGraphNode(key: merge, kind: PipelineNodeKind.merge),
      ]);
    } else {
      added.add(
        PipelineLine(
          from: node.key,
          to: line.to,
          back: line.back,
          mostTimes: line.mostTimes,
        ),
      );
      final from = nodes.indexWhere((one) => one.key == line.from);
      final place = line.back ? from + 1 : before;
      newNodes.insert(place < 0 ? newNodes.length : place, node);
    }
    next.insertAll(at, added);
    return drawn(nodes: newNodes, lines: next);
  }

  /// The way back [line] taken at most [times] times.
  PipelineGraph backTimes(PipelineLine line, int times) => drawn(
    lines: [
      for (final one in lines)
        one == line ? one.copyWith(mostTimes: times) : one,
    ],
  );

  /// A new way out of floor decision [branch], called [label], that goes
  /// back to stage [to] at most [times] times: through [first] when given,
  /// else straight back. Its merge goes when only one way is left to meet
  /// there: the rest of the run carries on down that way.
  PipelineGraph addBackWay(
    String branch,
    PipelineGraphNode? first,
    String label,
    String to,
    int times,
  ) {
    final next = [...lines];
    final lastOut = next.lastIndexWhere((one) => one.from == branch);
    final newNodes = [...nodes];
    if (first == null) {
      next.insert(
        lastOut + 1,
        PipelineLine(
          from: branch,
          to: to,
          label: label,
          back: true,
          mostTimes: times,
        ),
      );
    } else {
      next.insertAll(lastOut + 1, [
        PipelineLine(from: branch, to: first.key, label: label),
        PipelineLine(from: first.key, to: to, back: true, mostTimes: times),
      ]);
      final at = newNodes.indexWhere((one) => one.key == branch);
      newNodes.insert(at < 0 ? newNodes.length : at + 1, first);
    }
    return drawn(nodes: newNodes, lines: next).withoutLoneMerges();
  }

  /// Every merge only one line comes into taken out, that line joined on to
  /// what follows it, its way's name kept.
  PipelineGraph withoutLoneMerges() {
    var graph = this;
    for (final merge in nodes.where(
      (one) => one.kind == PipelineNodeKind.merge,
    )) {
      final ins = graph.into(merge.key);
      final outs = graph.out(merge.key);
      if (ins.length != 1 || outs.length != 1) continue;
      final joined = PipelineLine(
        from: ins.single.from,
        to: outs.single.to,
        label: ins.single.label,
      );
      if (graph.lines.any(
        (one) => one.from == joined.from && one.to == joined.to,
      )) {
        continue;
      }
      graph = graph.drawn(
        nodes: [
          for (final one in graph.nodes)
            if (one.key != merge.key) one,
        ],
        lines: [
          for (final one in graph.lines)
            if (one == ins.single) joined else if (one != outs.single) one,
        ],
      );
    }
    return graph;
  }

  /// A new way out of [branch], called [label], through [first] to the
  /// merge. Null when the ways out of it do not meet.
  PipelineGraph? addWay(String branch, PipelineGraphNode first, String label) {
    final onward = onwardOf(branch);
    if (onward != null && mergeOf(branch) == null) {
      // The ways that go on meet again before the rest of the run.
      final merge = freshKey({first.key});
      final at = nodes.indexWhere((one) => one.key == onward.to);
      final made = drawn(
        nodes: [...nodes]
          ..insert(
            at < 0 ? nodes.length : at,
            PipelineGraphNode(key: merge, kind: PipelineNodeKind.merge),
          ),
        lines: [
          for (final one in lines)
            if (one == onward) ...[
              PipelineLine(from: branch, to: merge, label: onward.label),
              PipelineLine(from: merge, to: onward.to),
            ] else
              one,
        ],
      );
      return made._addWayTo(branch, merge, first, label);
    }
    final merge = mergeOf(branch);
    if (merge == null) return null;
    return _addWayTo(branch, merge, first, label);
  }

  PipelineGraph _addWayTo(
    String branch,
    String merge,
    PipelineGraphNode first,
    String label,
  ) {
    final next = [...lines];
    final lastOut = next.lastIndexWhere((one) => one.from == branch);
    next.insert(
      lastOut + 1,
      PipelineLine(from: branch, to: first.key, label: label),
    );
    final lastIn = next.lastIndexWhere((one) => one.to == merge);
    next.insert(lastIn + 1, PipelineLine(from: first.key, to: merge));
    final newNodes = [...nodes];
    final mergeAt = newNodes.indexWhere((one) => one.key == merge);
    newNodes.insert(mergeAt < 0 ? newNodes.length : mergeAt, first);
    return drawn(nodes: newNodes, lines: next);
  }

  /// The way out of a split or a decision, [line], moved [by] places.
  PipelineGraph moveWay(PipelineLine line, int by) {
    final at = [
      for (var i = 0; i < lines.length; i += 1)
        if (lines[i].from == line.from) i,
    ];
    final ways = [for (final i in at) lines[i]];
    final from = ways.indexOf(line);
    final to = from + by;
    if (from < 0 || to < 0 || to >= ways.length) return this;
    ways.insert(to, ways.removeAt(from));
    final next = [...lines];
    for (var k = 0; k < at.length; k += 1) {
      next[at[k]] = ways[k];
    }
    return drawn(lines: next);
  }

  /// The nodes on the way out of a split or a decision that starts with
  /// [line], in order; empty when it runs straight to the merge, is a way
  /// back, or is the one way on (doc 22 S2).
  List<String> wayNodes(PipelineLine line) {
    if (line.back || onwardOf(line.from) == line) return const <String>[];
    final merge = mergeOf(line.from);
    final found = <String>[];
    final todo = [line.to];
    while (todo.isNotEmpty) {
      final at = todo.removeAt(0);
      if (at == merge || at == line.from || found.contains(at)) continue;
      found.add(at);
      for (final next in out(at)) {
        todo.add(next.to);
      }
    }
    return found;
  }

  /// The way that starts with [line] taken out, with every node on it. The
  /// one way on is not taken out: it is the rest of the run.
  PipelineGraph removeWay(PipelineLine line) {
    if (onwardOf(line.from) == line) return this;
    final gone = wayNodes(line).toSet();
    return drawn(
      nodes: [
        for (final one in nodes)
          if (!gone.contains(one.key)) one,
      ],
      lines: [
        for (final one in lines)
          if (one != line && !gone.contains(one.from) && !gone.contains(one.to))
            one,
      ],
    );
  }

  /// [line] given the name [label].
  PipelineGraph nameWay(PipelineLine line, String label) => drawn(
    lines: [
      for (final one in lines) one == line ? one.copyWith(label: label) : one,
    ],
  );

  /// The stage [key] swapped with the stage just before it ([by] = -1) or
  /// just after it ([by] = 1) on the same run, the lines between them turned
  /// round and each way's name kept where it was. Unchanged when that one is
  /// not a stage (a split, a decision, a merge, the Start or the End).
  PipelineGraph moveStep(String key, int by) {
    final here = node(key);
    if (here == null || here.kind != PipelineNodeKind.operation) return this;
    final ins = into(key);
    final outs = out(key);
    if (ins.length != 1 || outs.length != 1) return this;
    final String first;
    final String second;
    if (by < 0) {
      first = ins.single.from;
      second = key;
    } else {
      first = key;
      second = outs.single.to;
    }
    final a = node(first);
    final b = node(second);
    if (a == null ||
        b == null ||
        a.kind != PipelineNodeKind.operation ||
        b.kind != PipelineNodeKind.operation) {
      return this;
    }
    // before → a → b → after becomes before → b → a → after.
    final intoA = into(first).single;
    final between = out(first).single;
    final outOfB = out(second).single;
    final next = [
      for (final line in lines)
        if (line == intoA)
          PipelineLine(from: line.from, to: second, label: line.label)
        else if (line == between)
          PipelineLine(from: second, to: first, label: line.label)
        else if (line == outOfB)
          PipelineLine(from: first, to: line.to, label: line.label)
        else
          line,
    ];
    final order = [...nodes];
    final i = order.indexWhere((one) => one.key == first);
    final j = order.indexWhere((one) => one.key == second);
    order[i] = b;
    order[j] = a;
    return drawn(nodes: order, lines: next);
  }

  /// The node [key] changed by [change].
  PipelineGraph changeNode(
    String key,
    PipelineGraphNode Function(PipelineGraphNode node) change,
  ) => drawn(
    nodes: [for (final one in nodes) one.key == key ? change(one) : one],
  );

  /// The node [key] taken out, the line through it joined again. A split or
  /// a decision goes with every node on its ways and its merge. The only
  /// node on a way takes the way with it while another way runs straight to
  /// the merge (two lines cannot join the same nodes).
  PipelineGraph remove(String key) {
    final node = this.node(key);
    if (node == null ||
        node.kind == PipelineNodeKind.start ||
        node.kind == PipelineNodeKind.end ||
        node.kind == PipelineNodeKind.merge) {
      return this;
    }
    var last = key;
    final gone = <String>{key};
    if (node.kind.branches) {
      final merge = mergeOf(key);
      if (merge != null) {
        gone
          ..addAll(inside(key))
          ..add(merge);
        last = merge;
      } else {
        gone.addAll(inside(key));
      }
    }
    final ins = into(key);
    final outs = out(last);
    final next = <PipelineLine>[];
    final joinFrom = ins.length == 1 ? ins.first : null;
    final joinTo = outs.length == 1 ? outs.first.to : null;
    final joined = joinFrom != null && joinTo != null
        ? PipelineLine(from: joinFrom.from, to: joinTo, label: joinFrom.label)
        : null;
    final twice =
        joined != null &&
        lines.any((one) => one.from == joined.from && one.to == joined.to);
    for (final one in lines) {
      if (one == joinFrom) {
        if (joined != null && !twice) next.add(joined);
        continue;
      }
      if (gone.contains(one.from) || gone.contains(one.to)) continue;
      next.add(one);
    }
    return drawn(
      nodes: [
        for (final one in nodes)
          if (!gone.contains(one.key)) one,
      ],
      lines: next,
    );
  }
}
