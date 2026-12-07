import 'package:flutter/material.dart';

import 'barcode_input.dart';
import 'pipeline_item_endpoint.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';

const Object _unset = Object();

/// A scrap destination item (from the "Scrap" item group) for a stage.
class ScrapItemRef {
  const ScrapItemRef({required this.id, required this.name});

  final int id;
  final String name;

  factory ScrapItemRef.fromJson(Map<String, dynamic> json) => ScrapItemRef(
        id: (json['id'] as num?)?.toInt() ?? 0,
        name: json['name'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {'id': id, 'name': name};
}

class ProcessNode {
  const ProcessNode({
    required this.id,
    required this.name,
    required this.processType,
    required this.stageIndex,
    required this.laneIndex,
    required this.inputs,
    required this.outputs,
    required this.machine,
    required this.dieId,
    required this.durationHours,
    required this.status,
    required this.isIntermediate,
    this.scannedInputs = const [],
    this.machineGroupId,
    this.machineGroupName,
    this.inputItem,
    this.outputItem,
    this.unitConversionMultiplier,
    this.scrapItems = const [],
  });

  final String id;
  final String name;
  final String processType;
  final int stageIndex;
  final int laneIndex;
  final List<String> inputs;
  final List<String> outputs;
  final String machine;
  final String dieId;
  final double durationHours;
  final String status;
  final bool isIntermediate;
  final List<BarcodeInput> scannedInputs;
  final int? machineGroupId;
  final String? machineGroupName;
  final PipelineItemEndpoint? inputItem;
  final PipelineItemEndpoint? outputItem;
  final double? unitConversionMultiplier;

  /// Items from the "Scrap" item group that this stage's scrap ships to
  /// (e.g. brass + aluminium off the same cut).
  final List<ScrapItemRef> scrapItems;

  // ponytail: reconciliation still routes all scrap to the first item; per-item
  // scrap split in the reconcile dialog is the upgrade path.
  int? get scrapItemId => scrapItems.isEmpty ? null : scrapItems.first.id;

  String? get scrapItemName {
    if (scrapItems.isEmpty) return null;
    final name = scrapItems.first.name;
    return name.isEmpty ? null : name;
  }

  String get machineId => machine;

  bool get hasMachineAssignment =>
      machine.trim().isNotEmpty || machineGroupId != null;

  String get machineAssignmentLabel {
    final machineLabel = machine.trim();
    if (machineLabel.isNotEmpty) {
      return machineLabel;
    }
    final groupLabel = machineGroupName?.trim() ?? '';
    if (groupLabel.isNotEmpty) {
      return groupLabel;
    }
    if (machineGroupId != null) {
      return 'Group #$machineGroupId';
    }
    return '';
  }

  factory ProcessNode.fromJson(Map<String, dynamic> json) {
    return ProcessNode(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      processType: json['processType'] as String? ?? '',
      stageIndex: json['stageIndex'] as int? ?? 0,
      laneIndex: json['laneIndex'] as int? ?? 0,
      inputs: List<String>.from(json['inputs'] as List<dynamic>? ?? const []),
      outputs: List<String>.from(json['outputs'] as List<dynamic>? ?? const []),
      machine: json['machine'] as String? ?? '',
      dieId: json['dieId'] as String? ?? '',
      durationHours: (json['durationHours'] as num?)?.toDouble() ?? 0,
      status: json['status'] as String? ?? 'Queued',
      isIntermediate: json['isIntermediate'] as bool? ?? false,
      scannedInputs: (json['scannedInputs'] as List<dynamic>? ?? const [])
          .map((item) => BarcodeInput.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      machineGroupId: (json['machineGroupId'] as num?)?.toInt(),
      machineGroupName: json['machineGroupName'] as String?,
      inputItem: _endpointFromJson(json['inputItem']),
      outputItem: _endpointFromJson(json['outputItem']),
      unitConversionMultiplier: (json['unitConversionMultiplier'] as num?)
          ?.toDouble(),
      scrapItems: _scrapItemsFromJson(json),
    );
  }

  static List<ScrapItemRef> _scrapItemsFromJson(Map<String, dynamic> json) {
    final list = json['scrapItems'] as List<dynamic>?;
    if (list != null) {
      return list
          .whereType<Map>()
          .map((e) => ScrapItemRef.fromJson(Map<String, dynamic>.from(e)))
          .toList(growable: false);
    }
    // Legacy templates stored a single scrap destination.
    final legacyId = (json['scrapItemId'] as num?)?.toInt();
    if (legacyId == null) return const [];
    return [
      ScrapItemRef(id: legacyId, name: json['scrapItemName'] as String? ?? ''),
    ];
  }

  ProcessNode copyWith({
    String? id,
    String? name,
    String? processType,
    int? stageIndex,
    int? laneIndex,
    List<String>? inputs,
    List<String>? outputs,
    String? machine,
    String? dieId,
    double? durationHours,
    String? status,
    bool? isIntermediate,
    List<BarcodeInput>? scannedInputs,
    Object? machineGroupId = _unset,
    Object? machineGroupName = _unset,
    Object? inputItem = _unset,
    Object? outputItem = _unset,
    Object? unitConversionMultiplier = _unset,
    Object? scrapItems = _unset,
  }) {
    return ProcessNode(
      id: id ?? this.id,
      name: name ?? this.name,
      processType: processType ?? this.processType,
      stageIndex: stageIndex ?? this.stageIndex,
      laneIndex: laneIndex ?? this.laneIndex,
      inputs: inputs ?? this.inputs,
      outputs: outputs ?? this.outputs,
      machine: machine ?? this.machine,
      dieId: dieId ?? this.dieId,
      durationHours: durationHours ?? this.durationHours,
      status: status ?? this.status,
      isIntermediate: isIntermediate ?? this.isIntermediate,
      scannedInputs: scannedInputs ?? this.scannedInputs,
      machineGroupId: identical(machineGroupId, _unset)
          ? this.machineGroupId
          : machineGroupId as int?,
      machineGroupName: identical(machineGroupName, _unset)
          ? this.machineGroupName
          : machineGroupName as String?,
      inputItem: identical(inputItem, _unset)
          ? this.inputItem
          : inputItem as PipelineItemEndpoint?,
      outputItem: identical(outputItem, _unset)
          ? this.outputItem
          : outputItem as PipelineItemEndpoint?,
      unitConversionMultiplier: identical(unitConversionMultiplier, _unset)
          ? this.unitConversionMultiplier
          : (unitConversionMultiplier as num?)?.toDouble(),
      scrapItems: identical(scrapItems, _unset)
          ? this.scrapItems
          : (scrapItems as List<ScrapItemRef>?) ?? const [],
    );
  }

  Color get statusColor {
    switch (status.toLowerCase()) {
      case 'ready':
      case 'done':
      case 'completed':
        return SoftErpTheme.adapt(const Color(0xFF16A34A));
      case 'blocked':
      case 'failed':
      case 'reversed':
        return SoftErpTheme.adapt(const Color(0xFFDC2626));
      case 'active':
      case 'running':
        return SoftErpTheme.adapt(const Color(0xFF2563EB));
      case 'skipped':
        return SoftErpTheme.textMuted;
      default:
        return SoftErpTheme.adapt(const Color(0xFFF59E0B));
    }
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'processType': processType,
      'stageIndex': stageIndex,
      'laneIndex': laneIndex,
      'inputs': inputs,
      'outputs': outputs,
      'machine': machine,
      'dieId': dieId,
      'durationHours': durationHours,
      'status': status,
      'isIntermediate': isIntermediate,
      'scannedInputs': scannedInputs.map((item) => item.toJson()).toList(),
      'machineGroupId': machineGroupId,
      'machineGroupName': machineGroupName,
      'inputItem': inputItem?.toJson(),
      'outputItem': outputItem?.toJson(),
      'unitConversionMultiplier': unitConversionMultiplier,
      'scrapItems': scrapItems.map((e) => e.toJson()).toList(growable: false),
      // Legacy single-scrap keys so older readers keep working.
      'scrapItemId': scrapItemId,
      'scrapItemName': scrapItemName,
    };
  }

  static PipelineItemEndpoint? _endpointFromJson(Object? value) {
    if (value is Map<String, dynamic>) {
      return PipelineItemEndpoint.fromJson(value);
    }
    if (value is Map) {
      return PipelineItemEndpoint.fromJson(Map<String, dynamic>.from(value));
    }
    return null;
  }
}
