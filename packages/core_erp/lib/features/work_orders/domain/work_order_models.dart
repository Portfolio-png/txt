import 'package:flutter/foundation.dart';

enum WorkOrderStatus {
  queued('queued', 'Queued'),
  inProgress('in_progress', 'In Progress'),
  paused('paused', 'Paused'),
  done('done', 'Done'),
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
  final int? machineId;
  final String machineName;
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
  final String createdAt;
  final String updatedAt;
  final List<WorkOrderLog> logs;

  int get remainingQty => (targetQty - completedQty).clamp(0, targetQty);
  double get progressRatio =>
      targetQty <= 0 ? 0 : (completedQty / targetQty).clamp(0.0, 1.0);
  bool get isDispatched => status == WorkOrderStatus.dispatched;

  WorkOrderRecord copyWith({
    int? machineId,
    bool clearMachine = false,
    String? machineName,
    WorkOrderStatus? status,
    int? completedQty,
    int? scrapQty,
    int? dispatchedQty,
    int? challanId,
    String? challanNo,
    String? updatedAt,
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
