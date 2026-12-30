import 'package:flutter/foundation.dart';

import '../work_orders/data/pipeline_alerts.dart';
import '../work_orders/domain/work_order_models.dart';

/// How an order stands, said in one line on the owner's phone (owner,
/// 2026-12-26; Figma Mumbai screens 13–14): "Turning on Traub", "Time up:
/// Self procured", "Pick one: Material", "Every node is done".
enum OwnerOrderLook { now, timeUp, pick, done, waiting }

@immutable
class OwnerOrderNow {
  const OwnerOrderNow({
    required this.look,
    required this.line,
    required this.at,
    required this.of,
    this.atMaterial = false,
    this.since,
    this.node = '',
    this.stageKey = '',
  });

  /// The node it is at or to pick at, "Turning"; '' when none.
  final String node;

  /// The pipeline key of the stage its pieces are at (where a note goes);
  /// '' when they wait at a pick or have not started.
  final String stageKey;

  final OwnerOrderLook look;

  /// "Turning on Traub".
  final String line;

  /// Which node it is at, 1-based; [of] nodes in all (options of one node
  /// count once). 0 when it has not started.
  final int at;
  final int of;

  /// Its pieces are at the stage the material comes in at.
  final bool atMaterial;

  /// When its pieces came to where they are.
  final DateTime? since;

  bool get isOpen => look != OwnerOrderLook.done;
}

/// The nodes of [job] in order: one per main node, its options together.
List<List<JobStage>> ownerNodesOf(WorkOrderRecord job) {
  final nodes = <List<JobStage>>[];
  final at = <String, List<JobStage>>{};
  for (final stage in job.stages) {
    if (stage.isSkipped) continue;
    final name = stage.groupName.isEmpty ? stage.name : stage.groupName;
    final group = stage.groupName.isEmpty ? null : at[name];
    if (group != null) {
      group.add(stage);
      continue;
    }
    final made = <JobStage>[stage];
    nodes.add(made);
    if (stage.groupName.isNotEmpty) at[name] = made;
  }
  return nodes;
}

String _nodeName(List<JobStage> node) {
  final first = node.first;
  return first.groupName.isEmpty ? first.name : first.groupName;
}

/// Where [job] is now. A time-up alert on it (from [alerts]) makes it time
/// up.
OwnerOrderNow ownerNowOf(WorkOrderRecord job, List<PipelineAlert> alerts) {
  final nodes = ownerNodesOf(job);
  final total = nodes.length;
  final late = alerts
      .where(
        (alert) =>
            alert.workOrderId == job.id && alert.kind == PipelineAlertKind.late,
      )
      .firstOrNull;
  if (job.isClosed || job.status == WorkOrderStatus.done || job.isFinished) {
    return OwnerOrderNow(
      look: OwnerOrderLook.done,
      line: 'Every node is done',
      at: total,
      of: total,
    );
  }

  // Where its pieces are: a stage, or a node (a pick) that is none.
  JobStage? here;
  var pick = false;
  DateTime? since;
  final lots = job.lots;
  if (lots != null) {
    for (final place in lots.places) {
      if (place.pieces <= 0) continue;
      final stage = job.stages
          .where((one) => one.nodeKey == place.nodeKey)
          .firstOrNull;
      if (stage != null) {
        here ??= stage;
      } else {
        pick = true;
      }
    }
    for (final move in lots.moves) {
      if (move.takesBack || move.standing <= 0) continue;
      if (here != null && move.to != here.nodeKey) continue;
      since = DateTime.tryParse(move.occurredAt)?.toLocal();
      break;
    }
  } else {
    here = job.currentStage;
    since = DateTime.tryParse(here?.startedAt ?? '')?.toLocal();
  }

  int indexOf(bool Function(List<JobStage>) test) {
    for (final (i, node) in nodes.indexed) {
      if (test(node)) return i + 1;
    }
    return 0;
  }

  if (here != null) {
    final stage = here;
    final at = indexOf((node) => node.contains(stage));
    final named = stage.groupName.isEmpty
        ? stage.name
        : '${stage.groupName} on ${stage.name}';
    return OwnerOrderNow(
      look: late != null ? OwnerOrderLook.timeUp : OwnerOrderLook.now,
      line: late != null ? 'Time up: ${stage.name}' : named,
      at: at,
      of: total,
      atMaterial: stage.takesMaterial,
      since: since,
      node: stage.groupName.isEmpty ? stage.name : stage.groupName,
      stageKey: stage.nodeKey,
    );
  }

  // A pick: the first node none of whose stages its pieces reached.
  final reached = <String>{
    if (lots != null)
      for (final visit in lots.visits)
        if (visit.came > 0) visit.nodeKey,
  };
  final next = indexOf(
    (node) =>
        node.length > 1 &&
        node.every(
          (stage) => !stage.isDone && !reached.contains(stage.nodeKey),
        ),
  );
  if (pick || next > 0) {
    final node = next > 0 ? nodes[next - 1] : null;
    final name = node == null ? '' : _nodeName(node);
    return OwnerOrderNow(
      // Waiting at a pick past its time is still time up.
      look: late != null ? OwnerOrderLook.timeUp : OwnerOrderLook.pick,
      line: late != null
          ? (name.isEmpty ? 'Time up' : 'Time up: $name')
          : (name.isEmpty ? 'Pick one' : 'Pick one: $name'),
      at: next > 0 ? next - 1 : 0,
      of: total,
      atMaterial: node?.any((stage) => stage.takesMaterial) ?? false,
      node: name,
    );
  }
  return OwnerOrderNow(
    look: OwnerOrderLook.waiting,
    line: 'Not started',
    at: 0,
    of: total,
  );
}

/// How far an order's pieces have got, in pieces (owner, 2026-12-29: pieces
/// are the number that matters, Figma Mumbai "Owner phone · focus
/// redesign"): those made (out at the End), else those through the furthest
/// node any piece has left, with that node's name.
@immutable
class OwnerPieces {
  const OwnerPieces({required this.count, required this.of, this.past = ''});

  final int count;
  final int of;

  /// The node [count] pieces are through; '' when they are made, or none
  /// has moved on yet.
  final String past;

  /// "made", "past Turning", or '' before any piece moved on.
  String get word => past.isNotEmpty
      ? 'past $past'
      : count > 0
      ? 'made'
      : '';
}

OwnerPieces ownerPiecesOf(WorkOrderRecord job) {
  final of = job.targetQty;
  if (job.completedQty > 0) return OwnerPieces(count: job.completedQty, of: of);
  final lots = job.lots;
  if (lots == null) return OwnerPieces(count: 0, of: of);
  for (final node in ownerNodesOf(job).reversed) {
    final keys = {for (final stage in node) stage.nodeKey};
    final done = lots.visits
        .where((visit) => keys.contains(visit.nodeKey))
        .fold(0, (sum, visit) => sum + visit.done);
    if (done > 0) {
      return OwnerPieces(count: done, of: of, past: _nodeName(node));
    }
  }
  return OwnerPieces(count: 0, of: of);
}

/// "10,000": thousands kept apart, as the floor reads them.
String ownerCount(int n) {
  final s = '${n.abs()}';
  final out = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) out.write(',');
    out.write(s[i]);
  }
  return out.toString();
}
