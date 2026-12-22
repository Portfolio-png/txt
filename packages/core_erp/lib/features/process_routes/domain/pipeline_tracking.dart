import 'package:flutter/foundation.dart';

/// The floor's numbers for one published version of a pipeline (doc 21 P5),
/// as the server reads them off what the floor recorded: pieces waiting at
/// each node now, the time a piece spends there, scrap there, and how the
/// pieces (or the orders) went at each split and decision. Times are whole
/// seconds.
@immutable
class PipelineTracking {
  const PipelineTracking({
    required this.versionId,
    this.orders = 0,
    this.open = 0,
    this.pieces = 0,
    this.made = 0,
    this.scrapped = 0,
    this.leadS = 0,
    this.leadOrders = 0,
    this.nodes = const <String, NodeTracking>{},
    this.ways = const <WayTracking>[],
  });

  factory PipelineTracking.fromJson(Map<String, dynamic> json) {
    int n(Object? value) => (value as num?)?.toInt() ?? 0;
    return PipelineTracking(
      versionId: n(json['versionId']),
      orders: n(json['orders']),
      open: n(json['open']),
      pieces: n(json['pieces']),
      made: n(json['made']),
      scrapped: n(json['scrapped']),
      leadS: n(json['leadS']),
      leadOrders: n(json['leadOrders']),
      nodes: {
        for (final entry in (json['nodes'] as List?) ?? const [])
          if (entry is Map<String, dynamic>)
            '${entry['nodeKey']}': NodeTracking.fromJson(entry),
      },
      ways: [
        for (final entry in (json['ways'] as List?) ?? const [])
          if (entry is Map<String, dynamic>) WayTracking.fromJson(entry),
      ],
    );
  }

  final int versionId;

  /// Orders taken on this version, and how many of them are not done.
  final int orders;
  final int open;

  /// Pieces the orders asked for, made, and scrapped.
  final int pieces;
  final int made;
  final int scrapped;

  /// How long an order takes from its Start to its End, on average, over the
  /// [leadOrders] that got there.
  final int leadS;
  final int leadOrders;

  final Map<String, NodeTracking> nodes;
  final List<WayTracking> ways;

  NodeTracking? at(String key) => nodes[key];

  WayTracking? way(String from, String to) =>
      ways.where((one) => one.from == from && one.to == to).firstOrNull;

  /// The pieces and the orders that went down any way out of [from].
  ({int pieces, int orders}) outOf(String from) {
    var pieces = 0;
    var orders = 0;
    for (final one in ways) {
      if (one.from != from) continue;
      pieces += one.pieces;
      orders += one.orders;
    }
    return (pieces: pieces, orders: orders);
  }
}

@immutable
class NodeTracking {
  const NodeTracking({
    required this.nodeKey,
    this.waiting = 0,
    this.orders = 0,
    this.oldestS = 0,
    this.averageS = 0,
    this.timedPieces = 0,
    this.left = 0,
    this.scrapped = 0,
  });

  factory NodeTracking.fromJson(Map<String, dynamic> json) {
    int n(Object? value) => (value as num?)?.toInt() ?? 0;
    return NodeTracking(
      nodeKey: '${json['nodeKey'] ?? ''}',
      waiting: n(json['waiting']),
      orders: n(json['orders']),
      oldestS: n(json['oldestS']),
      averageS: n(json['averageS']),
      timedPieces: n(json['timedPieces']),
      left: n(json['left']),
      scrapped: n(json['scrapped']),
    );
  }

  final String nodeKey;

  /// Pieces here now, of [orders] orders; the longest has waited [oldestS].
  final int waiting;
  final int orders;
  final int oldestS;

  /// The time a piece spends here on average, over [timedPieces] that left.
  final int averageS;
  final int timedPieces;

  /// Pieces that went on from here, and that were scrapped here.
  final int left;
  final int scrapped;

  /// Of the pieces that were done with here, the share scrapped; null when
  /// none were.
  double? get scrapShare {
    final through = left + scrapped;
    return through == 0 ? null : scrapped / through;
  }
}

@immutable
class WayTracking {
  const WayTracking({
    required this.from,
    required this.to,
    this.pieces = 0,
    this.orders = 0,
  });

  factory WayTracking.fromJson(Map<String, dynamic> json) => WayTracking(
    from: '${json['from'] ?? ''}',
    to: '${json['to'] ?? ''}',
    pieces: (json['pieces'] as num?)?.toInt() ?? 0,
    orders: (json['orders'] as num?)?.toInt() ?? 0,
  );

  /// The line it is: from a split or a decision to the node it goes to.
  final String from;
  final String to;
  final int pieces;
  final int orders;
}

/// [seconds] said the short way: "45m", "2h 10m", "3d 4h"; "under 1m".
String spanText(int seconds) {
  if (seconds < 60) return 'under 1m';
  final minutes = seconds ~/ 60;
  if (minutes < 60) return '${minutes}m';
  final hours = minutes ~/ 60;
  if (hours < 24) {
    final rest = minutes % 60;
    return rest == 0 ? '${hours}h' : '${hours}h ${rest}m';
  }
  final days = hours ~/ 24;
  final rest = hours % 24;
  return rest == 0 ? '${days}d' : '${days}d ${rest}h';
}

/// A share as a percentage: one decimal under 10%, whole above.
String shareText(double share) {
  final percent = share * 100;
  if (percent > 0 && percent < 10) {
    final text = percent.toStringAsFixed(1);
    return '${text.endsWith('.0') ? text.substring(0, text.length - 2) : text}%';
  }
  return '${percent.round()}%';
}
