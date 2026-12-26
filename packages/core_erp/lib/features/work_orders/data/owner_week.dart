import 'package:flutter/foundation.dart';

import '../domain/work_order_models.dart';

/// The owner's week on his phone (owner, 2026-12-26; skill cnc-owner-manager
/// §0.5): where orders waited longest, the time-ups, and what got done since
/// Monday. Computed by the server at every ask (`GET /api/work-orders/week`).
@immutable
class OwnerWeek {
  const OwnerWeek({
    required this.weekStart,
    this.waits = const <OwnerWeekWait>[],
    this.timeUps = const <OwnerWeekTimeUp>[],
    this.ordersDone = 0,
    this.nodesDone = 0,
    this.notes = 0,
    this.latest = const <OwnerFloorSaid>[],
  });

  factory OwnerWeek.fromJson(Map<String, dynamic> json) {
    final done = json['done'] is Map
        ? (json['done'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    List<Map<String, dynamic>> rows(Object? raw) => [
      if (raw is List)
        for (final one in raw)
          if (one is Map) one.cast<String, dynamic>(),
    ];
    return OwnerWeek(
      weekStart:
          DateTime.tryParse('${json['weekStart'] ?? ''}')?.toLocal() ??
          DateTime.now(),
      waits: rows(json['waits']).map(OwnerWeekWait.fromJson).toList(),
      timeUps: rows(json['timeUps']).map(OwnerWeekTimeUp.fromJson).toList(),
      ordersDone: _whole(done['orders']),
      nodesDone: _whole(done['nodes']),
      notes: _whole(done['notes']),
      latest: rows(json['latest']).map(OwnerFloorSaid.fromJson).toList(),
    );
  }

  final DateTime weekStart;

  /// Longest first.
  final List<OwnerWeekWait> waits;
  final List<OwnerWeekTimeUp> timeUps;
  final int ordersDone;
  final int nodesDone;
  final int notes;

  /// What the floor said last (reports and notes), newest first.
  final List<OwnerFloorSaid> latest;

  int get timeUpCount => timeUps.fold(0, (sum, one) => sum + one.times);
}

/// One stage name across every pipeline.
@immutable
class OwnerWeekWait {
  const OwnerWeekWait({
    required this.name,
    required this.average,
    this.pieces = 0,
    this.ordersNow = 0,
  });

  factory OwnerWeekWait.fromJson(Map<String, dynamic> json) => OwnerWeekWait(
    name: '${json['name'] ?? ''}',
    average: Duration(seconds: _whole(json['averageS'])),
    pieces: _whole(json['pieces']),
    ordersNow: _whole(json['ordersNow']),
  );

  final String name;

  /// What a piece spent there, among those that left it this week.
  final Duration average;
  final int pieces;

  /// Orders with pieces waiting there now.
  final int ordersNow;
}

/// Time-ups at one stage on one machine (the option picked).
@immutable
class OwnerWeekTimeUp {
  const OwnerWeekTimeUp({
    required this.stepName,
    this.machineNames = '',
    this.times = 0,
  });

  factory OwnerWeekTimeUp.fromJson(Map<String, dynamic> json) =>
      OwnerWeekTimeUp(
        stepName: '${json['stepName'] ?? ''}',
        machineNames: '${json['machineNames'] ?? ''}',
        times: _whole(json['times']),
      );

  final String stepName;
  final String machineNames;
  final int times;

  /// "Turning · Traub".
  String get label =>
      machineNames.isEmpty ? stepName : '$stepName · $machineNames';
}

/// One report or note, with the order it is on.
@immutable
class OwnerFloorSaid {
  const OwnerFloorSaid({
    required this.log,
    this.orderNo = '',
    this.itemName = '',
  });

  factory OwnerFloorSaid.fromJson(Map<String, dynamic> json) => OwnerFloorSaid(
    log: WorkOrderLog.fromJson(json),
    orderNo: '${json['orderNo'] ?? ''}',
    itemName: '${json['itemName'] ?? ''}',
  );

  final WorkOrderLog log;
  final String orderNo;
  final String itemName;
}

int _whole(Object? raw) => raw is num ? raw.toInt() : 0;
