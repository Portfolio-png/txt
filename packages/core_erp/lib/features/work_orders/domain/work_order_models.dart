import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../process_routes/domain/stage_pipeline.dart';

enum WorkOrderStatus {
  queued('queued', 'Queued'),
  inProgress('in_progress', 'In Progress'),
  paused('paused', 'Paused'),
  /// Every piece is made. It may still be inspected, packed and sent: that
  /// is its pipeline's to say.
  done('done', 'All made'),
  dispatched('dispatched', 'Dispatched'),
  cancelled('cancelled', 'Cancelled');

  const WorkOrderStatus(this.apiValue, this.label);

  final String apiValue;
  final String label;

  static WorkOrderStatus fromApi(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    return WorkOrderStatus.values.firstWhere(
      (s) => s.apiValue == normalized,
      orElse: () => WorkOrderStatus.queued,
    );
  }
}

@immutable
class WorkOrderLog {
  const WorkOrderLog({
    required this.id,
    required this.workOrderId,
    required this.eventType,
    this.deltaCompleted = 0,
    this.deltaScrap = 0,
    this.note = '',
    this.createdAt = '',
    this.payload = const <String, dynamic>{},
    this.actorName = '',
  });

  final int id;
  final int workOrderId;
  final String eventType;
  final int deltaCompleted;
  final int deltaScrap;
  final String note;
  final String createdAt;

  /// What the entry is about, as the server keeps it: the node pieces left
  /// and the ways they went, the stage entered or left.
  final Map<String, dynamic> payload;

  /// Who did it ('' for the server itself, or a person since removed).
  final String actorName;

  factory WorkOrderLog.fromJson(Map<String, dynamic> json) => WorkOrderLog(
    id: _int(json['id']) ?? 0,
    workOrderId: _int(json['workOrderId'] ?? json['work_order_id']) ?? 0,
    eventType: '${json['eventType'] ?? json['event_type'] ?? ''}',
    deltaCompleted: _int(json['deltaCompleted'] ?? json['delta_completed']) ?? 0,
    deltaScrap: _int(json['deltaScrap'] ?? json['delta_scrap']) ?? 0,
    note: '${json['note'] ?? ''}',
    createdAt: '${json['createdAt'] ?? json['created_at'] ?? ''}',
    payload: json['payload'] is Map
        ? (json['payload'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{},
    actorName: '${json['actorName'] ?? ''}',
  );
}

/// How many pieces of one part a machine has been given, and how far it has
/// got. A part can be shared between machines, so there is one of these for
/// each (server: `work_order_machines`).
@immutable
class HeldPieces {
  const HeldPieces({
    required this.machineId,
    required this.machineName,
    required this.quantity,
    this.completedQty = 0,
    this.scrapQty = 0,
    this.status = WorkOrderStatus.queued,
    this.nodeKey = '',
    this.pass = 0,
  });

  final int machineId;
  final String machineName;

  /// The stage of its pipeline the pieces were handed out at, on a job kept
  /// as lots (doc 21 P4); '' for a job that goes one stage at a time.
  final String nodeKey;

  /// The rework pass of the pieces it holds there (doc 22 S2): 0 the first
  /// time they are at that stage.
  final int pass;

  /// Pieces: a count, always whole.
  final int quantity;
  final int completedQty;
  final int scrapQty;

  /// Queued, in progress, paused, or done once its pieces are made.
  final WorkOrderStatus status;

  int get remainingQty => (quantity - completedQty).clamp(0, quantity);

  /// Pieces it holds and has neither made nor scrapped: what a job kept as
  /// lots counts as still on the machine.
  int get openQty => (quantity - completedQty - scrapQty).clamp(0, quantity);
  double get progressRatio =>
      quantity <= 0 ? 1 : (completedQty / quantity).clamp(0.0, 1.0);
  bool get isDone => status == WorkOrderStatus.done;
  bool get isRunning => status == WorkOrderStatus.inProgress;

  HeldPieces copyWith({
    int? quantity,
    int? completedQty,
    int? scrapQty,
    WorkOrderStatus? status,
  }) => HeldPieces(
    machineId: machineId,
    machineName: machineName,
    quantity: quantity ?? this.quantity,
    completedQty: completedQty ?? this.completedQty,
    scrapQty: scrapQty ?? this.scrapQty,
    status: status ?? this.status,
    nodeKey: nodeKey,
    pass: pass,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'machineId': machineId,
    'machineName': machineName,
    'quantity': quantity,
    'completedQty': completedQty,
    'scrapQty': scrapQty,
    'status': status.apiValue,
    if (nodeKey.isNotEmpty) 'nodeKey': nodeKey,
    if (pass > 0) 'pass': pass,
  };

  factory HeldPieces.fromJson(Map<String, dynamic> json) => HeldPieces(
    machineId: _int(json['machineId']) ?? 0,
    machineName: '${json['machineName'] ?? ''}',
    quantity: _int(json['quantity']) ?? 0,
    completedQty: _int(json['completedQty']) ?? 0,
    scrapQty: _int(json['scrapQty']) ?? 0,
    status: WorkOrderStatus.fromApi(json['status'] as String?),
    nodeKey: '${json['nodeKey'] ?? ''}',
    pass: _int(json['pass']) ?? 0,
  );
}

/// Pieces of a job waiting at one node of its pipeline, and how many of
/// them machines hold (doc 21 P4).
@immutable
class LotPlace {
  const LotPlace({required this.nodeKey, required this.pieces, this.onMachines = 0, this.pass = 0});

  final String nodeKey;
  final int pieces;
  final int onMachines;

  /// How many times these pieces have been sent back (doc 22 S2): 0 on their
  /// first go, 1 on the first rework.
  final int pass;

  /// Pieces there no machine holds: what can be handed out, finished or
  /// scrapped by hand.
  int get free => (pieces - onMachines).clamp(0, pieces);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'nodeKey': nodeKey,
    'pass': pass,
    'pieces': pieces,
    'onMachines': onMachines,
  };

  factory LotPlace.fromJson(Map<String, dynamic> json) => LotPlace(
    nodeKey: '${json['nodeKey'] ?? ''}',
    pass: _int(json['pass']) ?? 0,
    pieces: _int(json['pieces']) ?? 0,
    onMachines: _int(json['onMachines']) ?? 0,
  );
}

/// What came to one node of a job on one pass, as its moves stand: how many
/// came, left and were scrapped there (doc 22 S2). An order's run shows each
/// rework pass as steps of its own, after its pieces have moved on too.
@immutable
class LotVisit {
  const LotVisit({
    required this.nodeKey,
    this.pass = 0,
    this.came = 0,
    this.left = 0,
    this.scrapped = 0,
    this.waiting = 0,
  });

  final String nodeKey;
  final int pass;
  final int came;
  final int left;
  final int scrapped;

  /// Pieces done at the stage before that wait here until the manager
  /// takes them (owner, 2026-12-28).
  final int waiting;

  /// Pieces that left done, not scrapped.
  int get done => (left - scrapped).clamp(0, left);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'nodeKey': nodeKey,
    'pass': pass,
    'came': came,
    'left': left,
    'scrapped': scrapped,
    'waiting': waiting,
  };

  factory LotVisit.fromJson(Map<String, dynamic> json) => LotVisit(
    nodeKey: '${json['nodeKey'] ?? ''}',
    pass: _int(json['pass']) ?? 0,
    came: _int(json['came']) ?? 0,
    left: _int(json['left']) ?? 0,
    scrapped: _int(json['scrapped']) ?? 0,
    waiting: _int(json['waiting']) ?? 0,
  );
}

/// A lot done at a stage, with when and who: a stage's days are made of
/// them (owner, 2026-12-28: "10 pieces were done on this date").
@immutable
class LotFinished {
  const LotFinished({
    required this.nodeKey,
    this.pass = 0,
    required this.pieces,
    this.occurredAt = '',
    this.by = '',
  });

  final String nodeKey;
  final int pass;
  final int pieces;
  final String occurredAt;
  final String by;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'nodeKey': nodeKey,
    'pass': pass,
    'pieces': pieces,
    'occurredAt': occurredAt,
    'by': by,
  };

  factory LotFinished.fromJson(Map<String, dynamic> json) => LotFinished(
    nodeKey: '${json['nodeKey'] ?? ''}',
    pass: _int(json['pass']) ?? 0,
    pieces: _int(json['pieces']) ?? 0,
    occurredAt: '${json['occurredAt'] ?? ''}',
    by: '${json['by'] ?? ''}',
  );
}

/// One move of a job's pieces: from a node (null = came in at the Start) to
/// a node (null = scrapped). `standing` is how many of them have not been
/// taken back; a move that takes another back names it in `cancelsId`.
@immutable
class LotMove {
  const LotMove({
    required this.id,
    required this.kind,
    this.from,
    this.to,
    required this.pieces,
    this.standing = 0,
    this.machineId,
    required this.actionId,
    this.cancelsId,
    this.occurredAt = '',
    this.fromPass = 0,
    this.toPass = 0,
  });

  final int id;

  /// The rework pass the pieces were on when they left, and when they came
  /// (doc 22 S2): one more down a way back.
  final int fromPass;
  final int toPass;

  /// entered, finished, split, decided or scrapped.
  final String kind;
  final String? from;
  final String? to;
  final int pieces;
  final int standing;
  final int? machineId;
  final int actionId;
  final int? cancelsId;
  final String occurredAt;

  bool get takesBack => cancelsId != null;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'kind': kind,
    'from': from,
    'to': to,
    'pieces': pieces,
    'standing': standing,
    'machineId': machineId,
    'actionId': actionId,
    'cancelsId': cancelsId,
    'occurredAt': occurredAt,
    'fromPass': fromPass,
    'toPass': toPass,
  };

  factory LotMove.fromJson(Map<String, dynamic> json) {
    final id = _int(json['id']) ?? 0;
    final from = json['from'];
    final to = json['to'];
    return LotMove(
      id: id,
      kind: '${json['kind'] ?? ''}',
      from: from == null ? null : '$from',
      to: to == null ? null : '$to',
      pieces: _int(json['pieces']) ?? 0,
      standing: _int(json['standing']) ?? 0,
      machineId: _int(json['machineId']),
      actionId: _int(json['actionId']) ?? id,
      cancelsId: _int(json['cancelsId']),
      occurredAt: '${json['occurredAt'] ?? ''}',
      fromPass: _int(json['fromPass']) ?? 0,
      toPass: _int(json['toPass']) ?? 0,
    );
  }
}

/// Where a job's pieces are when its pipeline splits or decides on the floor
/// (doc 21 P4): kept by the server as moves, sent as the pieces at each node.
@immutable
class JobLots {
  const JobLots({
    this.entered = 0,
    this.places = const <LotPlace>[],
    this.scrapped = const <LotPlace>[],
    this.moves = const <LotMove>[],
    this.visits = const <LotVisit>[],
    this.finished = const <LotFinished>[],
  });

  final int entered;

  /// Every lot done at a stage, oldest first.
  final List<LotFinished> finished;

  /// Pieces waiting before [nodeKey] to be taken.
  int waitingAt(String nodeKey, [int pass = 0]) => visitAt(nodeKey, pass)?.waiting ?? 0;

  /// The nodes holding pieces, the End among them.
  final List<LotPlace> places;

  /// Pieces scrapped at each node.
  final List<LotPlace> scrapped;

  /// The latest moves, newest first.
  final List<LotMove> moves;

  /// What came to each node on each pass (doc 22 S2).
  final List<LotVisit> visits;

  /// The pieces at [nodeKey] on rework [pass] (0: their first go).
  LotPlace? placeAt(String nodeKey, [int pass = 0]) {
    for (final one in places) {
      if (one.nodeKey == nodeKey && one.pass == pass) return one;
    }
    return null;
  }

  int piecesAt(String nodeKey, [int pass = 0]) => placeAt(nodeKey, pass)?.pieces ?? 0;
  int freeAt(String nodeKey, [int pass = 0]) => placeAt(nodeKey, pass)?.free ?? 0;
  int scrappedAt(String nodeKey, [int pass = 0]) {
    for (final one in scrapped) {
      if (one.nodeKey == nodeKey && one.pass == pass) return one.pieces;
    }
    return 0;
  }

  /// Pieces at [nodeKey] on every pass.
  int piecesAll(String nodeKey) =>
      places.where((one) => one.nodeKey == nodeKey).fold(0, (sum, one) => sum + one.pieces);

  /// The passes pieces wait at [nodeKey] on, first go first.
  List<int> passesAt(String nodeKey) =>
      [for (final one in places) if (one.nodeKey == nodeKey && one.pieces > 0) one.pass]..sort();

  LotVisit? visitAt(String nodeKey, [int pass = 0]) {
    for (final one in visits) {
      if (one.nodeKey == nodeKey && one.pass == pass) return one;
    }
    return null;
  }

  /// The last action that can still be taken back: its newest move that
  /// stands, did not bring pieces in and takes nothing back.
  LotMove? get lastStanding {
    for (final one in moves) {
      if (!one.takesBack && one.kind != 'entered' && one.standing > 0) {
        return one;
      }
    }
    return null;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'entered': entered,
    'places': places.map((one) => one.toJson()).toList(growable: false),
    'scrapped': scrapped.map((one) => one.toJson()).toList(growable: false),
    'moves': moves.map((one) => one.toJson()).toList(growable: false),
    'visits': visits.map((one) => one.toJson()).toList(growable: false),
    'finished': finished.map((one) => one.toJson()).toList(growable: false),
  };

  static JobLots? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final json = raw.cast<String, dynamic>();
    List<T> listOf<T>(String key, T Function(Map<String, dynamic>) read) => [
      for (final one in (json[key] as List?) ?? const [])
        if (one is Map) read(one.cast<String, dynamic>()),
    ];
    return JobLots(
      entered: _int(json['entered']) ?? 0,
      places: listOf('places', LotPlace.fromJson),
      scrapped: listOf('scrapped', LotPlace.fromJson),
      moves: listOf('moves', LotMove.fromJson),
      visits: listOf('visits', LotVisit.fromJson),
      finished: listOf('finished', LotFinished.fromJson),
    );
  }
}

/// A change to a job's pieces on the floor (doc 21 P4). The server keeps
/// where they are, so each is sent and answered; none is queued.
sealed class LotAction {
  const LotAction();
}

/// [pieces] done at stage [nodeKey] move on; off [machineId] when it names
/// the machine that made them.
class FinishPieces extends LotAction {
  const FinishPieces({required this.nodeKey, required this.pieces, this.machineId, this.pass = 0});
  final String nodeKey;
  final int pieces;
  final int? machineId;

  /// The rework pass of the pieces (doc 22 S2); 0 their first go.
  final int pass;
}

/// [pieces] at [nodeKey] came out bad and leave the job.
class ScrapPieces extends LotAction {
  const ScrapPieces({required this.nodeKey, required this.pieces, this.machineId, this.pass = 0});
  final String nodeKey;
  final int pieces;
  final int? machineId;
  final int pass;
}

/// [pieces] of those waiting before stage [nodeKey] are taken there (owner,
/// 2026-12-28); the rest keep waiting.
class TakePieces extends LotAction {
  const TakePieces({required this.nodeKey, required this.pieces, this.pass = 0, this.requestKey = ''});
  final String nodeKey;
  final int pieces;
  final int pass;
  final String requestKey;
}

/// Every piece waiting at split or floor decision [nodeKey] goes down its
/// ways: [ways] says how many down each, in the order they are drawn.
class DividePieces extends LotAction {
  const DividePieces({required this.nodeKey, required this.ways, this.pass = 0});
  final String nodeKey;
  final List<int> ways;
  final int pass;
}

/// How a stage stands in a report on it.
enum NodeReportState {
  working('working', 'Still working'),
  done('done', 'Done');

  const NodeReportState(this.wire, this.label);
  final String wire;
  final String label;
}

/// Where a report on a stage was sent from.
enum NodeReportSource { desktop, phone }

/// A report on stage [nodeKey] (owner, 2026-12-23; skill cnc-owner-manager):
/// how it stands, its [pieces] and [weightMg] side by side, a [note] and a
/// photo. Sent from the manager's phone, or from the desktop when the
/// manager is away. Done moves [pieces] on, as [FinishPieces] does.
class ReportNode extends LotAction {
  const ReportNode({
    required this.nodeKey,
    required this.state,
    required this.pieces,
    required this.requestKey,
    this.weightMg,
    this.note = '',
    this.photoKeys = const <String>[],
    this.pass = 0,
    this.source = NodeReportSource.desktop,
  });
  final String nodeKey;
  final NodeReportState state;
  final int pieces;

  /// Whole milligrams; null when it was not weighed.
  final int? weightMg;
  final String note;

  /// The stored photos, in the order they were taken (owner, 2026-12-28).
  final List<String> photoKeys;

  /// The first photo: what a server that keeps one photo reads.
  String get photoKey => photoKeys.isEmpty ? '' : photoKeys.first;
  final int pass;
  final NodeReportSource source;

  /// The same report sent twice is kept once.
  final String requestKey;
}

/// The owner's note on stage [nodeKey] (owner, 2026-12-26; skill
/// cnc-owner-manager §0.5): text only, never pieces or weight, and it moves
/// nothing. Shown in What happened and on the manager's phone. Sent with the
/// lots' actions so every job, kept as lots or not, takes it the same way.
class NoteNode extends LotAction {
  const NoteNode({
    required this.nodeKey,
    required this.text,
    required this.requestKey,
    this.pass = 0,
  });
  final String nodeKey;
  final String text;
  final int pass;

  /// The same note sent twice is kept once.
  final String requestKey;
}

/// Takes back the action move [moveId] was part of.
class TakeBackMove extends LotAction {
  const TakeBackMove(this.moveId);
  final int moveId;
}

/// Who brings the material of an order (owner, 2026-12-15: "one is self and
/// second is client procured").
enum MaterialFrom {
  self('Self'),
  client('Client Procured');

  const MaterialFrom(this.label);
  final String label;

  static MaterialFrom? fromApi(Object? value) =>
      values.where((one) => one.name == value).firstOrNull;
}

/// Where a stage is done: a machine, a bench, both or neither (owner,
/// 2026-12-15: "first … is to assign a machine … second is assigning a
/// bench"). Called what they were when the order was taken. The stage the
/// material comes in at says instead who brings it.
@immutable
class StagePlace {
  const StagePlace({
    this.machineId,
    this.machineName = '',
    this.benchId,
    this.benchName = '',
    this.material,
  });

  factory StagePlace.fromJson(Map<String, dynamic> json) => StagePlace(
    machineId: _int(json['machineId']),
    machineName: '${json['machineName'] ?? ''}',
    benchId: _int(json['benchId']),
    benchName: '${json['benchName'] ?? ''}',
    material: MaterialFrom.fromApi(json['materialFrom']),
  );

  final int? machineId;
  final String machineName;
  final int? benchId;
  final String benchName;
  final MaterialFrom? material;

  bool get isEmpty => machineId == null && benchId == null && material == null;

  /// "VMC 1 · Deburr bench" or "Client Procured"; empty when nothing is said.
  String get label => [
    machineName,
    benchName,
    material?.label ?? '',
  ].where((name) => name.isNotEmpty).join(' · ');

  StagePlace onMachine(int? id, String name) => StagePlace(
    machineId: id,
    machineName: name,
    benchId: benchId,
    benchName: benchName,
  );

  StagePlace atBench(int? id, String name) => StagePlace(
    machineId: machineId,
    machineName: machineName,
    benchId: id,
    benchName: name,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'machineId': machineId,
    'machineName': machineName,
    'benchId': benchId,
    'benchName': benchName,
    'materialFrom': material?.name ?? '',
  };
}

/// One stage of the pipeline a job goes through, and how far it has got
/// (server: `work_order_stages`). The job's own copy: changing the pipeline
/// later leaves it as it was.
@immutable
class JobStage {
  const JobStage({
    required this.seq,
    required this.stageId,
    required this.name,
    this.code = '',
    this.isDone = false,
    this.isCurrent = false,
    this.isSkipped = false,
    this.startedAt,
    this.completedAt,
    this.place = const StagePlace(),
    this.groupName = '',
    this.nodeKey = '',
  });

  final StagePlace place;

  /// Its node in the pipeline's version the order was taken on (doc 21 P3);
  /// '' for a job taken before.
  final String nodeKey;

  /// The main node it is the chosen one under, or '' for a stage of its own
  /// (owner, 2026-12-18: an order goes through "any one of them").
  final String groupName;

  /// The material comes in here: it is asked who brings it, not a machine or a
  /// bench (server: `MATERIAL` in pipeline.js).
  bool get takesMaterial => code == 'material-processing';
  final int seq;
  final int stageId;
  final String code;
  final String name;
  final bool isDone;
  final bool isCurrent;

  /// Left out of this order. It keeps its place, so it can be put back.
  final bool isSkipped;

  /// ISO-8601 UTC. Both null on a stage that was passed without being
  /// entered.
  final String? startedAt;
  final String? completedAt;

  String get _status => isDone
      ? 'done'
      : isCurrent
      ? 'in_progress'
      : isSkipped
      ? 'skipped'
      : 'waiting';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'seq': seq,
    'stageId': stageId,
    'code': code,
    'name': name,
    'status': _status,
    'startedAt': startedAt,
    'completedAt': completedAt,
    if (groupName.isNotEmpty) 'groupName': groupName,
    if (nodeKey.isNotEmpty) 'nodeKey': nodeKey,
    ...place.toJson(),
  };

  factory JobStage.fromJson(Map<String, dynamic> json) => JobStage(
    seq: _int(json['seq']) ?? 0,
    stageId: _int(json['stageId']) ?? 0,
    code: '${json['code'] ?? ''}',
    name: '${json['name'] ?? ''}',
    isDone: json['status'] == 'done',
    isCurrent: json['status'] == 'in_progress',
    isSkipped: json['status'] == 'skipped',
    startedAt: json['startedAt'] as String?,
    completedAt: json['completedAt'] as String?,
    place: StagePlace.fromJson(json),
    groupName: '${json['groupName'] ?? ''}',
    nodeKey: '${json['nodeKey'] ?? ''}',
  );

  /// [pipeline]'s stages as a job is given them, none started, without the
  /// ones in [skip] (stage ids), each done where [places] says. A main node
  /// is the node under it [choices] names, its first when none (as the
  /// server's pathOf).
  static List<JobStage> of(
    StagePipeline pipeline, {
    Set<int> skip = const <int>{},
    Map<int, StagePlace> places = const <int, StagePlace>{},
    Map<int, int> choices = const <int, int>{},
  }) => [
    // A graph is walked by the ways chosen (doc 21 P3), as the server walks it.
    for (final one in pipeline.orderStages(choices))
      JobStage(
        seq: one.seq,
        stageId: one.stage.stageId,
        code: one.stage.code,
        name: one.stage.name,
        isSkipped: skip.contains(one.stage.stageId),
        place: places[one.stage.stageId] ?? const StagePlace(),
        groupName: one.groupName,
        nodeKey: one.nodeKey,
      ),
  ];

  /// The stage an order goes through for [main]: itself, or the node under
  /// it [choices] names, the first when none does.
  static PipelineStage chosenUnder(PipelineStage main, Map<int, int> choices) {
    if (!main.isMain) return main;
    final wanted = choices[main.stageId];
    return main.options.where((one) => one.stageId == wanted).firstOrNull ??
        main.options.first;
  }

  /// 'Main · Node' for a node chosen under a main node, else its name.
  String get fullName => groupName.isEmpty ? name : '$groupName · $name';

  /// The number of the stage a job with [stages] is at: 0 before the first,
  /// one past the last once every stage it goes through is finished.
  static int at(List<JobStage> stages) {
    for (final stage in stages) {
      if (stage.isCurrent) return stage.seq;
    }
    return stages.isNotEmpty && stages.every((s) => s.isDone || s.isSkipped)
        ? stages.length + 1
        : 0;
  }
}

/// Scrap weighed for a job: the metal it left behind, not the pieces that came
/// out bad (server: `work_order_scrap`). [weightMg] is whole milligrams.
@immutable
class ScrapEntry {
  const ScrapEntry({
    required this.id,
    required this.weightMg,
    this.stageId,
    this.stageName = '',
    this.machineId,
    this.machineName = '',
    this.occurredAt = '',
  });

  /// 0 while it waits on this computer to be sent.
  final int id;
  final int weightMg;
  final int? stageId;
  final String stageName;
  final int? machineId;
  final String machineName;
  final String occurredAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'weightMg': weightMg,
    'stageId': stageId,
    'stageName': stageName,
    'machineId': machineId,
    'machineName': machineName,
    'occurredAt': occurredAt,
  };

  factory ScrapEntry.fromJson(Map<String, dynamic> json) => ScrapEntry(
    id: _int(json['id']) ?? 0,
    weightMg: _int(json['weightMg']) ?? 0,
    stageId: _int(json['stageId']),
    stageName: '${json['stageName'] ?? ''}',
    machineId: _int(json['machineId']),
    machineName: '${json['machineName'] ?? ''}',
    occurredAt: '${json['occurredAt'] ?? ''}',
  );

  static int totalMg(Iterable<ScrapEntry> entries) =>
      entries.fold(0, (sum, one) => sum + one.weightMg);
}

@immutable
class WorkOrderRecord {
  const WorkOrderRecord({
    required this.id,
    required this.woNo,
    required this.orderItemId,
    required this.orderNo,
    this.quoteId,
    this.quoteLineId,
    required this.itemId,
    required this.itemName,
    this.cadFileKey = '',
    this.cadFileName = '',
    this.clientId,
    this.clientName = '',
    this.machineId,
    this.machineName = '',
    this.machines = const <HeldPieces>[],
    this.pipelineId,
    this.pipelineName = '',
    this.pipelineVersion,
    this.pipelineVersionId,
    this.lots,
    this.stages = const <JobStage>[],
    this.scrap = const <ScrapEntry>[],
    this.stepSeq = 1,
    this.stageName = 'CNC Machining',
    this.status = WorkOrderStatus.queued,
    this.targetQty = 1,
    this.completedQty = 0,
    this.scrapQty = 0,
    this.dispatchedQty = 0,
    this.priority = 0,
    this.challanId,
    this.challanNo = '',
    this.notes = '',
    this.programFileKey = '',
    this.programFileName = '',
    this.poNumber = '',
    this.poDate,
    this.createdAt = '',
    this.updatedAt = '',
    this.logs = const <WorkOrderLog>[],
  });

  final int id;
  final String woNo;
  final int orderItemId;
  final String orderNo;
  final int? quoteId;
  final int? quoteLineId;
  final int itemId;
  final String itemName;
  final String cadFileKey;
  final String cadFileName;
  final int? clientId;
  final String clientName;

  /// The one machine the whole part is on, or null when it is on none or
  /// shared; [machineName] then names them all. Read [machines] for who
  /// holds what.
  final int? machineId;
  final String machineName;

  /// The machines holding pieces of this part, first handed first.
  final List<HeldPieces> machines;

  /// The pipeline the job was given, and its own copy of the stages, in
  /// order. Empty for a job with none.
  final int? pipelineId;
  final String pipelineName;

  /// The published version of it the order was taken on (doc 21 P3), and
  /// that version's id; null for a job taken before versions.
  final int? pipelineVersion;
  final int? pipelineVersionId;

  /// Where the pieces are, when its pipeline splits or decides on the floor
  /// (doc 21 P4); null for a job that goes one stage at a time.
  final JobLots? lots;

  /// Whether its pieces are kept as lots at each node of its pipeline.
  bool get keptAsLots => lots != null;
  final List<JobStage> stages;

  /// The scrap weighed for this job, oldest first.
  final List<ScrapEntry> scrap;
  final int stepSeq;
  final String stageName;
  final WorkOrderStatus status;
  final int targetQty;
  final int completedQty;
  final int scrapQty;
  final int dispatchedQty;
  final int priority;
  final int? challanId;
  final String challanNo;
  final String notes;

  /// The CNC program the machine runs for this job (G-code), as stored.
  final String programFileKey;
  final String programFileName;

  /// The customer's purchase order: its number, and its date as YYYY-MM-DD.
  final String poNumber;
  final String? poDate;
  final String createdAt;
  final String updatedAt;
  final List<WorkOrderLog> logs;

  /// All its scrap, and what came off one machine or at one stage, in
  /// milligrams.
  int get scrapMg => ScrapEntry.totalMg(scrap);
  int scrapMgOn(int machineId) =>
      ScrapEntry.totalMg(scrap.where((one) => one.machineId == machineId));
  int scrapMgAt(int stageId) =>
      ScrapEntry.totalMg(scrap.where((one) => one.stageId == stageId));

  int get remainingQty => (targetQty - completedQty).clamp(0, targetQty);
  double get progressRatio =>
      targetQty <= 0 ? 0 : (completedQty / targetQty).clamp(0.0, 1.0);
  bool get isDispatched => status == WorkOrderStatus.dispatched;

  /// Dispatched or cancelled: nothing about it moves any more.
  bool get isClosed => isDispatched || status == WorkOrderStatus.cancelled;

  /// The stage the job is at; null before its pipeline starts, once it is
  /// finished, or with none.
  JobStage? get currentStage {
    for (final stage in stages) {
      if (stage.isCurrent) return stage;
    }
    return null;
  }

  bool get pipelineFinished => _stageAt > stages.length;

  int get _stageAt => JobStage.at(stages);

  /// Where this job put at stage [seq] comes to be: that stage, or the next
  /// one it goes through; one past the last when there is none.
  int _landingAt(int seq) {
    for (final s in stages) {
      if (s.seq >= seq && !s.isSkipped) return s.seq;
    }
    return stages.length + 1;
  }

  /// Whether anything has begun on it, and whether all of it is over: what
  /// its order's status is read from (server: orderItemJobStatusSql).
  bool get hasStarted =>
      _stageAt > 0 ||
      completedQty > 0 ||
      status == WorkOrderStatus.inProgress ||
      isFinished;
  bool get isFinished =>
      isDispatched ||
      (stages.isEmpty ? status == WorkOrderStatus.done : pipelineFinished);

  /// The stages whose work the machines do, by code: the first of them a job
  /// goes through follows its machines (server: pipeline.js CUTTING).
  static const Set<String> cuttingCodes = <String>{
    'machining',
    'turning',
    'milling',
    'drilling',
  };

  /// This job at stage [seq] of its pipeline; one past the last finishes it.
  /// Going back is allowed. Throws a [StateError] in the server's words for
  /// what the server would refuse.
  WorkOrderRecord withStage(int seq, {String? updatedAt}) {
    if (isClosed) {
      throw StateError('Cannot move a ${status.label.toLowerCase()} work order.');
    }
    if (stages.isEmpty) {
      throw StateError(
        '${itemName.isEmpty ? 'This part' : itemName} has no pipeline. '
        'Choose one for it first.',
      );
    }
    if (seq < 1 || seq > stages.length + 1) {
      throw StateError('$pipelineName has ${stages.length} stages.');
    }
    return _atStage(seq, updatedAt);
  }

  WorkOrderRecord _atStage(int seq, String? at) {
    final to = _landingAt(seq);
    if (stages.isEmpty || to == _stageAt) return this;
    return copyWith(
      stages: [
        for (final s in stages)
          if (s.isSkipped)
            s
          else
            JobStage(
              seq: s.seq,
              stageId: s.stageId,
              code: s.code,
              name: s.name,
              place: s.place,
              groupName: s.groupName,
              nodeKey: s.nodeKey,
              isDone: s.seq < to,
              isCurrent: s.seq == to,
              startedAt: s.seq < to
                  ? s.startedAt
                  : s.seq == to
                  ? at
                  : null,
              completedAt: s.seq < to && s.startedAt != null
                  ? s.completedAt ?? at
                  : null,
            ),
      ],
      updatedAt: at,
    );
  }

  /// This job without the stages in [stageIds], and with every other one.
  /// Only a stage it has not come to yet can be left out or put back. Throws
  /// a [StateError] in the server's words for what the server would refuse.
  WorkOrderRecord withSkipped(Set<int> stageIds, {String? updatedAt}) {
    final part = itemName.isEmpty ? 'This part' : itemName;
    if (isClosed) {
      throw StateError(
        'Cannot change the stages of a ${status.label.toLowerCase()} work '
        'order.',
      );
    }
    if (stages.isEmpty) {
      throw StateError('$part has no pipeline. Choose one for it first.');
    }
    if (stages.every((s) => stageIds.contains(s.stageId))) {
      throw StateError('Keep at least one stage.');
    }
    for (final s in stages) {
      if (s.seq > _stageAt) break;
      if (stageIds.contains(s.stageId) == s.isSkipped) continue;
      throw StateError(
        '$part is already at or past ${s.name}, so that stage cannot be '
        'changed.',
      );
    }
    return copyWith(
      stages: [
        for (final s in stages)
          if (stageIds.contains(s.stageId) == s.isSkipped)
            s
          else
            JobStage(
              seq: s.seq,
              stageId: s.stageId,
              code: s.code,
              name: s.name,
              place: s.place,
              groupName: s.groupName,
              nodeKey: s.nodeKey,
              isSkipped: !s.isSkipped,
            ),
      ],
      updatedAt: updatedAt,
    );
  }

  /// The floor moves the pipeline too, only ever forward: work starting on a
  /// machine puts the job at the first cutting stage it goes through, its last
  /// piece made puts it past that one.
  WorkOrderRecord _followingFloor(String? at) {
    for (final s in stages) {
      if (s.isSkipped || !cuttingCodes.contains(s.code)) continue;
      final to = switch (status) {
        WorkOrderStatus.done => _landingAt(s.seq + 1),
        WorkOrderStatus.inProgress => s.seq,
        _ => 0,
      };
      return to > _stageAt ? _atStage(to, at) : this;
    }
    return this;
  }

  /// This job with [pipeline]'s stages, without the ones in [skip], from the
  /// first: the server starts it with its order, unless that is a draft.
  WorkOrderRecord withPipeline(
    StagePipeline pipeline, {
    Set<int> skip = const <int>{},
    Map<int, int> choices = const <int, int>{},
    bool start = true,
    String? updatedAt,
  }) {
    final given = copyWith(
      pipelineId: pipeline.id,
      pipelineName: pipeline.name,
      pipelineVersion: pipeline.version,
      pipelineVersionId: pipeline.versionId,
      stages: JobStage.of(pipeline, skip: skip, choices: choices),
      updatedAt: updatedAt,
    );
    return (start ? given._atStage(1, updatedAt) : given)._followingFloor(
      updatedAt,
    );
  }

  /// This job once it has gone out on a challan: its pipeline is over,
  /// whatever stage it was at.
  WorkOrderRecord withPipelineOver({String? updatedAt}) =>
      _atStage(stages.length + 1, updatedAt);

  /// The stages of a job kept as lots with pieces waiting that no machine
  /// holds, each with how many: one card each in "to hand out" (owner,
  /// 2026-12-19: "hand out per stage").
  List<({JobStage stage, int free})> get handOutStages {
    final kept = lots;
    if (kept == null) return const [];
    return [
      for (final stage in stages)
        if (!stage.isSkipped && stage.nodeKey.isNotEmpty && kept.freeAt(stage.nodeKey) > 0)
          (stage: stage, free: kept.freeAt(stage.nodeKey)),
    ];
  }

  /// The job's stage at node [nodeKey], or null.
  JobStage? stageAt(String nodeKey) {
    for (final stage in stages) {
      if (stage.nodeKey == nodeKey) return stage;
    }
    return null;
  }

  /// What [machineId] holds of this part at stage [nodeKey], on rework
  /// [pass] (0: the pieces' first go; doc 22 S2).
  HeldPieces? heldAt(int machineId, String nodeKey, [int pass = 0]) {
    for (final one in machines) {
      if (one.machineId == machineId && one.nodeKey == nodeKey && one.pass == pass) return one;
    }
    return null;
  }

  /// Pieces no machine holds and nobody has made (the server's own sum). On
  /// a job kept as lots: the pieces waiting at its stages no machine holds.
  int get leftToHandOut {
    if (keptAsLots) {
      return handOutStages.fold(0, (sum, one) => sum + one.free);
    }
    var held = 0;
    var madeOnMachines = 0;
    for (final one in machines) {
      held += one.quantity;
      madeOnMachines += one.completedQty;
    }
    final madeElsewhere = math.max(0, completedQty - madeOnMachines);
    return math.max(0, targetQty - held - madeElsewhere);
  }

  /// What [machineId] holds of this part, or null for nothing.
  HeldPieces? heldBy(int? machineId) {
    for (final one in machines) {
      if (one.machineId == machineId) return one;
    }
    return null;
  }

  /// This part with [machineId] holding [quantity] of its pieces, 0 for
  /// none. Throws a [StateError] in the server's own words for what the
  /// server would refuse, so a change made with no connection is not queued
  /// only to be turned down later.
  WorkOrderRecord withMachinePieces(
    int machineId, {
    required String machineName,
    required int quantity,
    String? updatedAt,
  }) {
    final part = itemName.isEmpty ? 'this part' : itemName;
    if (isClosed) {
      throw StateError(
        'Cannot hand out a ${status.label.toLowerCase()} work order.',
      );
    }
    final mine = heldBy(machineId);
    final holds = mine?.quantity ?? 0;
    final made = mine?.completedQty ?? 0;
    if (quantity < made) {
      throw StateError(
        '$machineName has already made $made pieces of $part, so it cannot '
        'hold fewer than $made.',
      );
    }
    final left = leftToHandOut;
    if (quantity > holds + left) {
      throw StateError(
        left == 0
            ? 'Every piece of $part is already handed out.'
            : 'Only $left more pieces of $part are left to hand out.',
      );
    }
    final WorkOrderStatus next;
    if (made >= quantity) {
      next = WorkOrderStatus.done;
    } else if (mine != null && !mine.isDone) {
      next = mine.status;
    } else {
      next = made > 0 ? WorkOrderStatus.inProgress : WorkOrderStatus.queued;
    }
    final held = <HeldPieces>[
      for (final one in machines)
        if (one.machineId != machineId)
          one
        else if (quantity > 0)
          one.copyWith(quantity: quantity, status: next),
      if (mine == null && quantity > 0)
        HeldPieces(
          machineId: machineId,
          machineName: machineName,
          quantity: quantity,
        ),
    ];
    return _holding(held, updatedAt: updatedAt);
  }

  /// This part after pieces were made or a machine was started or paused, as
  /// the server works it out.
  WorkOrderRecord withProgress({
    int? machineId,
    int? completedDelta,
    int? scrapDelta,
    int? completedQty,
    int? scrapQty,
    WorkOrderStatus? status,
    String? updatedAt,
  }) {
    final counting =
        completedDelta != null ||
        scrapDelta != null ||
        completedQty != null ||
        scrapQty != null;
    final part = itemName.isEmpty ? 'This part' : itemName;
    HeldPieces? mine;
    if (machineId != null) {
      mine = heldBy(machineId);
      if (mine == null) {
        throw StateError('That machine holds no pieces of $part.');
      }
    } else if (machines.length == 1) {
      mine = machines.single;
    } else if (machines.length > 1 && counting) {
      throw StateError(
        '$part is shared between '
        '${machines.map((m) => m.machineName).join(' and ')}: say which '
        'machine made the pieces.',
      );
    }
    final madeBase = machineId == null ? this.completedQty : mine!.completedQty;
    final scrapBase = machineId == null ? this.scrapQty : mine!.scrapQty;
    final made =
        math.max(0, completedQty ?? madeBase + (completedDelta ?? 0)) -
        madeBase;
    final scrapped =
        math.max(0, scrapQty ?? scrapBase + (scrapDelta ?? 0)) - scrapBase;

    HeldPieces? mineNext;
    if (mine != null) {
      final good = math.max(0, mine.completedQty + made);
      final bad = math.max(0, mine.scrapQty + scrapped);
      final asked = switch (status) {
        WorkOrderStatus.queued ||
        WorkOrderStatus.inProgress ||
        WorkOrderStatus.paused => status,
        _ => null,
      };
      mineNext = mine.copyWith(
        completedQty: good,
        scrapQty: bad,
        status: good >= mine.quantity
            ? WorkOrderStatus.done
            : asked ??
                  (made != 0 || scrapped != 0
                      ? (good > 0 || bad > 0
                            ? WorkOrderStatus.inProgress
                            : WorkOrderStatus.queued)
                      : mine.status),
      );
    }
    final held = <HeldPieces>[
      for (final one in machines)
        one.machineId == mineNext?.machineId ? mineNext! : one,
    ];
    final allMade = math.max(0, this.completedQty + made);
    final allScrap = math.max(0, this.scrapQty + scrapped);
    var next = machineId == null ? status : null;
    if (next == null) {
      if (allMade >= targetQty) {
        next = WorkOrderStatus.done;
      } else if (allMade > 0 ||
          allScrap > 0 ||
          held.any((one) => one.isRunning)) {
        next = WorkOrderStatus.inProgress;
      } else {
        next =
            machineId != null &&
                (status == WorkOrderStatus.queued ||
                    status == WorkOrderStatus.paused)
            ? WorkOrderStatus.queued
            : this.status;
      }
    }
    return copyWith(
      machines: held,
      completedQty: allMade,
      scrapQty: allScrap,
      status: next,
      updatedAt: updatedAt,
    )._followingFloor(updatedAt);
  }

  WorkOrderRecord _holding(List<HeldPieces> held, {String? updatedAt}) =>
      copyWith(
        machines: held,
        machineId: held.length == 1 ? held.single.machineId : null,
        clearMachine: held.length != 1,
        machineName: held.map((m) => m.machineName).join(', '),
        updatedAt: updatedAt,
      );

  WorkOrderRecord copyWith({
    int? machineId,
    bool clearMachine = false,
    String? machineName,
    List<HeldPieces>? machines,
    int? pipelineId,
    String? pipelineName,
    int? pipelineVersion,
    int? pipelineVersionId,
    JobLots? lots,
    List<JobStage>? stages,
    List<ScrapEntry>? scrap,
    WorkOrderStatus? status,
    int? completedQty,
    int? scrapQty,
    int? dispatchedQty,
    int? challanId,
    String? challanNo,
    String? updatedAt,
    String? programFileKey,
    String? programFileName,
    String? cadFileKey,
    String? cadFileName,
    String? poNumber,
    String? poDate,
  }) => WorkOrderRecord(
    id: id,
    woNo: woNo,
    orderItemId: orderItemId,
    orderNo: orderNo,
    quoteId: quoteId,
    quoteLineId: quoteLineId,
    itemId: itemId,
    itemName: itemName,
    cadFileKey: cadFileKey ?? this.cadFileKey,
    cadFileName: cadFileName ?? this.cadFileName,
    clientId: clientId,
    clientName: clientName,
    machineId: clearMachine ? null : (machineId ?? this.machineId),
    machineName: machineName ?? this.machineName,
    machines: machines ?? this.machines,
    pipelineId: pipelineId ?? this.pipelineId,
    pipelineName: pipelineName ?? this.pipelineName,
    pipelineVersion: pipelineVersion ?? this.pipelineVersion,
    pipelineVersionId: pipelineVersionId ?? this.pipelineVersionId,
    lots: lots ?? this.lots,
    stages: stages ?? this.stages,
    scrap: scrap ?? this.scrap,
    stepSeq: stepSeq,
    stageName: stageName,
    status: status ?? this.status,
    targetQty: targetQty,
    completedQty: completedQty ?? this.completedQty,
    scrapQty: scrapQty ?? this.scrapQty,
    dispatchedQty: dispatchedQty ?? this.dispatchedQty,
    priority: priority,
    challanId: challanId ?? this.challanId,
    challanNo: challanNo ?? this.challanNo,
    notes: notes,
    programFileKey: programFileKey ?? this.programFileKey,
    programFileName: programFileName ?? this.programFileName,
    poNumber: poNumber ?? this.poNumber,
    poDate: poDate ?? this.poDate,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    logs: logs,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'woNo': woNo,
    'orderItemId': orderItemId,
    'orderNo': orderNo,
    'quoteId': quoteId,
    'quoteLineId': quoteLineId,
    'itemId': itemId,
    'itemName': itemName,
    'cadFileKey': cadFileKey,
    'cadFileName': cadFileName,
    'clientId': clientId,
    'clientName': clientName,
    'machineId': machineId,
    'machineName': machineName,
    'machines': machines.map((m) => m.toJson()).toList(growable: false),
    'pipelineId': pipelineId,
    'pipelineName': pipelineName,
    'pipelineVersion': pipelineVersion,
    'pipelineVersionId': pipelineVersionId,
    'lots': lots?.toJson(),
    'stages': stages.map((s) => s.toJson()).toList(growable: false),
    'scrap': scrap.map((s) => s.toJson()).toList(growable: false),
    'stepSeq': stepSeq,
    'stageName': stageName,
    'status': status.apiValue,
    'targetQty': targetQty,
    'completedQty': completedQty,
    'scrapQty': scrapQty,
    'dispatchedQty': dispatchedQty,
    'priority': priority,
    'challanId': challanId,
    'challanNo': challanNo,
    'notes': notes,
    'programFileKey': programFileKey,
    'programFileName': programFileName,
    'poNumber': poNumber,
    'poDate': poDate,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };

  factory WorkOrderRecord.fromJson(Map<String, dynamic> json) {
    final rawLogs = json['logs'];
    return WorkOrderRecord(
      id: _int(json['id']) ?? 0,
      woNo: '${json['woNo'] ?? json['wo_no'] ?? ''}',
      orderItemId: _int(json['orderItemId'] ?? json['order_item_id']) ?? 0,
      orderNo: '${json['orderNo'] ?? json['order_no'] ?? ''}',
      quoteId: _int(json['quoteId'] ?? json['quote_id']),
      quoteLineId: _int(json['quoteLineId'] ?? json['quote_line_id']),
      itemId: _int(json['itemId'] ?? json['item_id']) ?? 0,
      itemName: '${json['itemName'] ?? json['item_name'] ?? ''}',
      cadFileKey: '${json['cadFileKey'] ?? json['cad_file_key'] ?? ''}',
      cadFileName: '${json['cadFileName'] ?? json['cad_file_name'] ?? ''}',
      clientId: _int(json['clientId'] ?? json['client_id']),
      clientName: '${json['clientName'] ?? json['client_name'] ?? ''}',
      machineId: _int(json['machineId'] ?? json['machine_id']),
      machineName: '${json['machineName'] ?? json['machine_name'] ?? ''}',
      machines: _machinesIn(json),
      pipelineId: _int(json['pipelineId']),
      pipelineName: '${json['pipelineName'] ?? ''}',
      pipelineVersion: _int(json['pipelineVersion']),
      pipelineVersionId: _int(json['pipelineVersionId']),
      lots: JobLots.fromJson(json['lots']),
      stages: [
        for (final stage in (json['stages'] as List?) ?? const [])
          if (stage is Map) JobStage.fromJson(stage.cast<String, dynamic>()),
      ],
      scrap: [
        for (final one in (json['scrap'] as List?) ?? const [])
          if (one is Map) ScrapEntry.fromJson(one.cast<String, dynamic>()),
      ],
      stepSeq: _int(json['stepSeq'] ?? json['step_seq']) ?? 1,
      stageName: '${json['stageName'] ?? json['stage_name'] ?? 'CNC Machining'}',
      status: WorkOrderStatus.fromApi(json['status'] as String?),
      targetQty: (_int(json['targetQty'] ?? json['target_qty']) ?? 1).clamp(1, 10000000),
      completedQty: _int(json['completedQty'] ?? json['completed_qty']) ?? 0,
      scrapQty: _int(json['scrapQty'] ?? json['scrap_qty']) ?? 0,
      dispatchedQty: _int(json['dispatchedQty'] ?? json['dispatched_qty']) ?? 0,
      priority: _int(json['priority']) ?? 0,
      challanId: _int(json['challanId'] ?? json['challan_id']),
      challanNo: '${json['challanNo'] ?? json['challan_no'] ?? ''}',
      notes: '${json['notes'] ?? ''}',
      programFileKey:
          '${json['programFileKey'] ?? json['program_file_key'] ?? ''}',
      programFileName:
          '${json['programFileName'] ?? json['program_file_name'] ?? ''}',
      poNumber: '${json['poNumber'] ?? json['po_number'] ?? ''}',
      poDate: () {
        final raw = '${json['poDate'] ?? json['po_date'] ?? ''}'.trim();
        return raw.isEmpty ? null : raw;
      }(),
      createdAt: '${json['createdAt'] ?? json['created_at'] ?? ''}',
      updatedAt: '${json['updatedAt'] ?? json['updated_at'] ?? ''}',
      logs: rawLogs is List
          ? rawLogs
              .whereType<Map>()
              .map((e) => WorkOrderLog.fromJson(e.cast<String, dynamic>()))
              .toList(growable: false)
          : const <WorkOrderLog>[],
    );
  }
}

/// Who holds what, from a job's JSON. A job kept on this computer from before
/// pieces could be shared names one machine: it holds every piece.
List<HeldPieces> _machinesIn(Map<String, dynamic> json) {
  final raw = json['machines'];
  if (raw is List) {
    return raw
        .whereType<Map>()
        .map((e) => HeldPieces.fromJson(e.cast<String, dynamic>()))
        .toList(growable: false);
  }
  final id = _int(json['machineId'] ?? json['machine_id']);
  if (id == null) return const <HeldPieces>[];
  final target = _int(json['targetQty'] ?? json['target_qty']) ?? 1;
  final made = _int(json['completedQty'] ?? json['completed_qty']) ?? 0;
  return <HeldPieces>[
    HeldPieces(
      machineId: id,
      machineName: '${json['machineName'] ?? json['machine_name'] ?? ''}',
      quantity: target,
      completedQty: made,
      scrapQty: _int(json['scrapQty'] ?? json['scrap_qty']) ?? 0,
      status: made >= target
          ? WorkOrderStatus.done
          : made > 0
          ? WorkOrderStatus.inProgress
          : WorkOrderStatus.queued,
    ),
  ];
}

/// A machine as the order screen lists it: what it is, and whether it can
/// be given work now.
@immutable
class OrderMachine {
  const OrderMachine({
    required this.id,
    required this.name,
    this.kind = '',
    this.statusLabel = 'Active',
    this.takesWork = true,
  });

  final int id;
  final String name;

  /// "VMC", "CNC lathe" — the machine's type as its master names it.
  final String kind;

  /// "Active", "Under maintenance".
  final String statusLabel;

  /// False for a machine that is down: listed, and not offered.
  final bool takesWork;
}

/// A section the shop keeps its orders' files in: 3D files, 2D files, G code,
/// or one of its own (owner, 2026-12-15).
@immutable
class OrderFileSection {
  const OrderFileSection({required this.id, required this.name});

  factory OrderFileSection.fromJson(Map<String, dynamic> json) =>
      OrderFileSection(
        id: (json['id'] as num?)?.toInt() ?? 0,
        name: '${json['name'] ?? ''}',
      );

  final int id;
  final String name;
}

/// A bench a stage is done at by hand. Not a machine: it holds no pieces.
@immutable
class OrderBench {
  const OrderBench({required this.id, required this.name});

  factory OrderBench.fromJson(Map<String, dynamic> json) =>
      OrderBench(id: _int(json['id']) ?? 0, name: '${json['name'] ?? ''}');

  final int id;
  final String name;
}

/// One of the customer's files on an order, kept as it came.
@immutable
class OrderFileRecord {
  const OrderFileRecord({
    required this.sectionId,
    required this.fileKey,
    required this.fileName,
    this.id = 0,
    this.sectionName = '',
    this.sizeBytes = 0,
  });

  factory OrderFileRecord.fromJson(Map<String, dynamic> json) =>
      OrderFileRecord(
        id: (json['id'] as num?)?.toInt() ?? 0,
        sectionId: (json['sectionId'] as num?)?.toInt() ?? 0,
        sectionName: '${json['sectionName'] ?? ''}',
        fileKey: '${json['fileKey'] ?? ''}',
        fileName: '${json['fileName'] ?? ''}',
        sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      );

  /// 0 until the order it is on is taken.
  final int id;
  final int sectionId;
  final String sectionName;
  final String fileKey;
  final String fileName;
  final int sizeBytes;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'sectionId': sectionId,
    'fileKey': fileKey,
    'fileName': fileName,
    'sizeBytes': sizeBytes,
  };
}

/// One part of an order taken in from files: each 3D file the customer sent
/// is its own part, with its own program, pieces and machine.
@immutable
class WorkOrderIntakePart {
  const WorkOrderIntakePart({
    required this.quantity,
    this.partName = '',
    this.cadFileKey = '',
    this.cadFileName = '',
    this.programFileKey = '',
    this.programFileName = '',
    this.pipeline,
    this.skipStageIds = const <int>{},
    this.stageChoices = const <int, int>{},
    this.stagePlaces = const <int, StagePlace>{},
    this.pipelineFromJob,
  });

  /// Pieces: a count, always whole.
  final int quantity;
  final String partName;
  final String cadFileKey;
  final String cadFileName;
  final String programFileKey;
  final String programFileName;

  /// What this part goes through (owner, 2026-12-16: each part "can have its
  /// own pipeline attached"); the order's when null.
  final StagePipeline? pipeline;
  final Set<int> skipStageIds;

  /// The node under each main node it goes through: the node's stage id by
  /// the main node's. A main node not in it goes through its first.
  final Map<int, int> stageChoices;
  final Map<int, StagePlace> stagePlaces;
  final int? pipelineFromJob;

  /// The same part with its files under the keys [keyOf] gives.
  WorkOrderIntakePart withFileKeys(String Function(String key) keyOf) =>
      WorkOrderIntakePart(
        quantity: quantity,
        partName: partName,
        cadFileKey: keyOf(cadFileKey),
        cadFileName: cadFileName,
        programFileKey: keyOf(programFileKey),
        programFileName: programFileName,
        pipeline: pipeline,
        skipStageIds: skipStageIds,
        stageChoices: stageChoices,
        stagePlaces: stagePlaces,
        pipelineFromJob: pipelineFromJob,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'quantity': quantity,
    if (partName.trim().isNotEmpty) 'partName': partName.trim(),
    if (cadFileKey.isNotEmpty) 'cadFileKey': cadFileKey,
    if (cadFileName.isNotEmpty) 'cadFileName': cadFileName,
    if (programFileKey.isNotEmpty) 'programFileKey': programFileKey,
    if (programFileName.isNotEmpty) 'programFileName': programFileName,
    ..._pipelineJson(
      pipeline,
      skipStageIds,
      stagePlaces,
      pipelineFromJob,
      stageChoices,
    ),
  };
}

/// How an order, or one part of it, says the way it goes: an earlier order's
/// or one of the pipelines, what it leaves out and where its stages are done.
Map<String, dynamic> _pipelineJson(
  StagePipeline? pipeline,
  Set<int> skipStageIds,
  Map<int, StagePlace> stagePlaces,
  int? pipelineFromJob, [
  Map<int, int> stageChoices = const <int, int>{},
]) => <String, dynamic>{
  if (pipelineFromJob != null)
    'pipelineFromWorkOrderId': pipelineFromJob
  else if (pipeline != null) ...{
    'pipelineId': pipeline.id,
    // The version it was written on: one published since is refused, not
    // taken unseen (doc 21 P3).
    'pipelineVersionId': ?pipeline.versionId,
  },
  // Said even when empty for an earlier order's: nothing said is what that
  // order leaves out.
  if (pipeline != null && (skipStageIds.isNotEmpty || pipelineFromJob != null))
    'skipStageIds': skipStageIds.toList(growable: false),
  // An earlier order's stages are the way it already chose.
  if (pipelineFromJob == null && pipeline != null && stageChoices.isNotEmpty)
    'stageChoices': [
      for (final MapEntry(key: main, value: stageId) in stageChoices.entries)
        <String, dynamic>{'groupStageId': main, 'stageId': stageId},
    ],
  if (stagePlaces.isNotEmpty)
    'stagePlaces': [
      for (final MapEntry(key: stageId, value: place) in stagePlaces.entries)
        <String, dynamic>{
          'stageId': stageId,
          'machineId': ?place.machineId,
          'benchId': ?place.benchId,
          'materialFrom': ?place.material?.name,
        },
    ],
};

/// The pipeline an earlier order goes through, to give another order the same
/// (owner, 2026-12-14: it is kept "according to the order ID", to be selected
/// "rather than manually unchecking every node"). Read off the order's own
/// jobs, which keep their copy whatever happens to the pipeline later.
@immutable
class OrderPipeline {
  const OrderPipeline({
    required this.jobId,
    required this.orderNo,
    required this.pipeline,
    this.clientName = '',
    this.parts = const <String>[],
    this.machines = const <int, String>{},
    this.skipped = const <int>{},
  });

  /// The job it is read off; the server copies it from there.
  final int jobId;
  final String orderNo;
  final String clientName;

  /// The parts of the order that go this way, by name. An order whose parts go
  /// different ways is here once for each way.
  final List<String> parts;

  /// The machines those parts have been handed out to, by id, called what they
  /// were then. Empty until they are.
  final Map<int, String> machines;

  /// The stages as the order has them, all of them.
  final StagePipeline pipeline;

  /// The ones it leaves out, by id.
  final Set<int> skipped;

  /// What it is called in a list.
  String get label => [
    orderNo,
    clientName,
  ].where((part) => part.trim().isNotEmpty).join(' · ');

  /// What was made, and on which machines.
  String get made => [
    parts.join(', '),
    machines.values.join(', '),
  ].where((part) => part.isNotEmpty).join(' · ');

  /// All it can be found by (owner, 2026-12-14: "through the part name, or …
  /// the order ID, or … by the machine he has entered for it").
  String get searchText =>
      [orderNo, clientName, ...parts, ...machines.values].join(' ');

  /// Which stages those are, said by the shorter list.
  String get summary {
    final out = [
      for (final s in pipeline.stages)
        if (skipped.contains(s.stageId)) s.name,
    ];
    if (out.isEmpty) {
      return '${pipeline.name}, all ${pipeline.stages.length} stages';
    }
    final going = [
      for (final s in pipeline.stages)
        if (!skipped.contains(s.stageId)) s.name,
    ];
    return going.length < out.length
        ? '${pipeline.name}, only ${going.join(', ')}'
        : '${pipeline.name} without ${out.join(', ')}';
  }

  /// One for each order among [jobs], newest first; more than one for an
  /// order whose parts were set apart after it was taken.
  static List<OrderPipeline> of(Iterable<WorkOrderRecord> jobs) {
    final byOrder = <String, Map<String, List<WorkOrderRecord>>>{};
    final inOrder = [
      for (final job in jobs)
        if (job.stages.isNotEmpty && job.orderNo.trim().isNotEmpty) job,
    ]..sort((a, b) => a.id.compareTo(b.id));
    for (final job in inOrder) {
      final way = [
        for (final s in job.stages) '${s.stageId}${s.isSkipped ? '-' : ''}',
      ].join(',');
      ((byOrder[job.orderNo] ??= {})[way] ??= []).add(job);
    }
    final out = <OrderPipeline>[
      for (final ways in byOrder.values)
        for (final jobs in ways.values)
          OrderPipeline(
            jobId: jobs.first.id,
            orderNo: jobs.first.orderNo,
            clientName: jobs.first.clientName,
            parts: {
              for (final job in jobs)
                if (job.itemName.trim().isNotEmpty) job.itemName.trim(),
            }.toList(),
            machines: {
              for (final job in jobs)
                for (final held in job.machines)
                  if (held.machineName.trim().isNotEmpty)
                    held.machineId: held.machineName.trim(),
            },
            pipeline: StagePipeline(
              id: jobs.first.pipelineId ?? 0,
              name: jobs.first.pipelineName,
              stages: [
                for (final s in jobs.first.stages)
                  PipelineStage(
                    seq: s.seq,
                    stageId: s.stageId,
                    code: s.code,
                    name: s.name,
                  ),
              ],
            ),
            skipped: {
              for (final s in jobs.first.stages)
                if (s.isSkipped) s.stageId,
            },
          ),
    ];
    return out..sort((a, b) => b.jobId.compareTo(a.jobId));
  }
}

/// An order taken in straight from a customer's files. No item is made in a
/// master first: the server keeps the order's own record of each part.
@immutable
class WorkOrderIntake {
  const WorkOrderIntake({
    required this.clientId,
    required this.quantity,
    this.partName = '',
    this.poNumber = '',
    this.poDate,
    this.cadFileKey = '',
    this.cadFileName = '',
    this.programFileKey = '',
    this.programFileName = '',
    this.parts = const <WorkOrderIntakePart>[],
    this.pipeline,
    this.skipStageIds = const <int>{},
    this.stageChoices = const <int, int>{},
    this.stagePlaces = const <int, StagePlace>{},
    this.pipelineFromJob,
    this.orderNo = '',
    this.draft = false,
    this.startDate,
    this.endDate,
    this.poDocumentIds = const <int>[],
    this.files = const <OrderFileRecord>[],
  });

  /// The customer's files, kept on the order by section.
  final List<OrderFileRecord> files;

  /// The order's parts, each its own line and job. When not empty they are
  /// sent in place of the single part's fields ([quantity], [cadFileKey] …).
  final List<WorkOrderIntakePart> parts;

  /// What every part of the order goes through; the default one when null.
  final StagePipeline? pipeline;

  /// The stages of [pipeline] this order does without.
  final Set<int> skipStageIds;

  /// The node under each main node it goes through: the node's stage id by
  /// the main node's. A main node not in it goes through its first.
  final Map<int, int> stageChoices;

  /// Where the stages are done, by stage id.
  final Map<int, StagePlace> stagePlaces;

  /// The job of an earlier order that [pipeline] is the copy of, or null when
  /// it is one of the pipelines.
  final int? pipelineFromJob;

  /// The order form's own order code; the server numbers it when blank.
  final String orderNo;

  /// Saved as a draft order rather than one not yet started.
  final bool draft;

  /// YYYY-MM-DD.
  final String? startDate;
  final String? endDate;
  final List<int> poDocumentIds;

  final int clientId;

  /// Pieces: a count, always whole.
  final int quantity;
  final String partName;
  final String poNumber;

  /// YYYY-MM-DD.
  final String? poDate;
  final String cadFileKey;
  final String cadFileName;
  final String programFileKey;
  final String programFileName;

  /// The keys every file of the order is under.
  Iterable<(String key, String name)> get fileKeys => [
    (cadFileKey, cadFileName),
    (programFileKey, programFileName),
    for (final p in parts) ...[
      (p.cadFileKey, p.cadFileName),
      (p.programFileKey, p.programFileName),
    ],
    for (final f in files) (f.fileKey, f.fileName),
  ].where((f) => f.$1.isNotEmpty);

  /// The same order with its files under the keys [keyOf] gives.
  WorkOrderIntake withFileKeys(String Function(String key) keyOf) =>
      WorkOrderIntake(
        clientId: clientId,
        quantity: quantity,
        partName: partName,
        poNumber: poNumber,
        poDate: poDate,
        cadFileKey: keyOf(cadFileKey),
        cadFileName: cadFileName,
        programFileKey: keyOf(programFileKey),
        programFileName: programFileName,
        parts: [for (final p in parts) p.withFileKeys(keyOf)],
        pipeline: pipeline,
        skipStageIds: skipStageIds,
        stageChoices: stageChoices,
        stagePlaces: stagePlaces,
        pipelineFromJob: pipelineFromJob,
        orderNo: orderNo,
        draft: draft,
        startDate: startDate,
        endDate: endDate,
        poDocumentIds: poDocumentIds,
        files: [
          for (final f in files)
            OrderFileRecord(
              sectionId: f.sectionId,
              sectionName: f.sectionName,
              fileKey: keyOf(f.fileKey),
              fileName: f.fileName,
              sizeBytes: f.sizeBytes,
            ),
        ],
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'clientId': clientId,
    'quantity': quantity,
    if (partName.trim().isNotEmpty) 'partName': partName.trim(),
    if (poNumber.trim().isNotEmpty) 'poNumber': poNumber.trim(),
    if (poDate != null) 'poDate': poDate,
    if (cadFileKey.isNotEmpty) 'cadFileKey': cadFileKey,
    if (cadFileName.isNotEmpty) 'cadFileName': cadFileName,
    if (programFileKey.isNotEmpty) 'programFileKey': programFileKey,
    if (programFileName.isNotEmpty) 'programFileName': programFileName,
    if (parts.isNotEmpty)
      'parts': parts.map((p) => p.toJson()).toList(growable: false),
    if (files.isNotEmpty)
      'files': files.map((f) => f.toJson()).toList(growable: false),
    ..._pipelineJson(
      pipeline,
      skipStageIds,
      stagePlaces,
      pipelineFromJob,
      stageChoices,
    ),
    if (orderNo.trim().isNotEmpty) 'orderNo': orderNo.trim(),
    if (draft) 'status': 'draft',
    if (startDate != null) 'startDate': startDate,
    if (endDate != null) 'endDate': endDate,
    if (poDocumentIds.isNotEmpty) 'poDocumentIds': poDocumentIds,
  };
}

/// What "Save as item" did: the part is now [itemName] in the Items master.
@immutable
class SavedItem {
  const SavedItem({
    required this.itemId,
    required this.itemName,
    this.alreadySaved = false,
  });

  final int itemId;
  final String itemName;

  /// It was in the master already, under [itemName].
  final bool alreadySaved;
}

@immutable
class WorkOrderDispatchResult {
  const WorkOrderDispatchResult({
    required this.workOrder,
    required this.challanId,
    required this.challanNo,
    required this.alreadyDispatched,
  });

  final WorkOrderRecord workOrder;
  final int? challanId;
  final String challanNo;
  final bool alreadyDispatched;
}

int? _int(Object? raw) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  if (raw is String && raw.trim().isNotEmpty) return int.tryParse(raw.trim());
  return null;
}
