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
  });

  final int id;
  final int workOrderId;
  final String eventType;
  final int deltaCompleted;
  final int deltaScrap;
  final String note;
  final String createdAt;

  factory WorkOrderLog.fromJson(Map<String, dynamic> json) => WorkOrderLog(
    id: _int(json['id']) ?? 0,
    workOrderId: _int(json['workOrderId'] ?? json['work_order_id']) ?? 0,
    eventType: '${json['eventType'] ?? json['event_type'] ?? ''}',
    deltaCompleted: _int(json['deltaCompleted'] ?? json['delta_completed']) ?? 0,
    deltaScrap: _int(json['deltaScrap'] ?? json['delta_scrap']) ?? 0,
    note: '${json['note'] ?? ''}',
    createdAt: '${json['createdAt'] ?? json['created_at'] ?? ''}',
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
  });

  final int machineId;
  final String machineName;

  /// Pieces: a count, always whole.
  final int quantity;
  final int completedQty;
  final int scrapQty;

  /// Queued, in progress, paused, or done once its pieces are made.
  final WorkOrderStatus status;

  int get remainingQty => (quantity - completedQty).clamp(0, quantity);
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
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'machineId': machineId,
    'machineName': machineName,
    'quantity': quantity,
    'completedQty': completedQty,
    'scrapQty': scrapQty,
    'status': status.apiValue,
  };

  factory HeldPieces.fromJson(Map<String, dynamic> json) => HeldPieces(
    machineId: _int(json['machineId']) ?? 0,
    machineName: '${json['machineName'] ?? ''}',
    quantity: _int(json['quantity']) ?? 0,
    completedQty: _int(json['completedQty']) ?? 0,
    scrapQty: _int(json['scrapQty']) ?? 0,
    status: WorkOrderStatus.fromApi(json['status'] as String?),
  );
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
  });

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
  );

  /// [pipeline]'s stages as a job is given them, none started, without the
  /// ones in [skip] (stage ids).
  static List<JobStage> of(
    StagePipeline pipeline, {
    Set<int> skip = const <int>{},
  }) => [
    for (final s in pipeline.stages)
      JobStage(
        seq: s.seq,
        stageId: s.stageId,
        code: s.code,
        name: s.name,
        isSkipped: skip.contains(s.stageId),
      ),
  ];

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
    this.stages = const <JobStage>[],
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
  final List<JobStage> stages;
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
    bool start = true,
    String? updatedAt,
  }) {
    final given = copyWith(
      pipelineId: pipeline.id,
      pipelineName: pipeline.name,
      stages: JobStage.of(pipeline, skip: skip),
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

  /// Pieces no machine holds and nobody has made (the server's own sum).
  int get leftToHandOut {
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
    List<JobStage>? stages,
    WorkOrderStatus? status,
    int? completedQty,
    int? scrapQty,
    int? dispatchedQty,
    int? challanId,
    String? challanNo,
    String? updatedAt,
    String? programFileKey,
    String? programFileName,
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
    cadFileKey: cadFileKey,
    cadFileName: cadFileName,
    clientId: clientId,
    clientName: clientName,
    machineId: clearMachine ? null : (machineId ?? this.machineId),
    machineName: machineName ?? this.machineName,
    machines: machines ?? this.machines,
    pipelineId: pipelineId ?? this.pipelineId,
    pipelineName: pipelineName ?? this.pipelineName,
    stages: stages ?? this.stages,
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
    'stages': stages.map((s) => s.toJson()).toList(growable: false),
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
      stages: [
        for (final stage in (json['stages'] as List?) ?? const [])
          if (stage is Map) JobStage.fromJson(stage.cast<String, dynamic>()),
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
  });

  /// Pieces: a count, always whole.
  final int quantity;
  final String partName;
  final String cadFileKey;
  final String cadFileName;
  final String programFileKey;
  final String programFileName;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'quantity': quantity,
    if (partName.trim().isNotEmpty) 'partName': partName.trim(),
    if (cadFileKey.isNotEmpty) 'cadFileKey': cadFileKey,
    if (cadFileName.isNotEmpty) 'cadFileName': cadFileName,
    if (programFileKey.isNotEmpty) 'programFileKey': programFileKey,
    if (programFileName.isNotEmpty) 'programFileName': programFileName,
  };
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
    this.orderNo = '',
    this.draft = false,
    this.startDate,
    this.endDate,
    this.poDocumentIds = const <int>[],
  });

  /// The order's parts, each its own line and job. When not empty they are
  /// sent in place of the single part's fields ([quantity], [cadFileKey] …).
  final List<WorkOrderIntakePart> parts;

  /// What every part of the order goes through; the default one when null.
  final StagePipeline? pipeline;

  /// The stages of [pipeline] this order does without.
  final Set<int> skipStageIds;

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
    if (pipeline != null) 'pipelineId': pipeline!.id,
    if (pipeline != null && skipStageIds.isNotEmpty)
      'skipStageIds': skipStageIds.toList(growable: false),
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
