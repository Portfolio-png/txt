import 'package:flutter/foundation.dart';

/// One stage of a [StagePipeline], in its place.
@immutable
class PipelineStage {
  const PipelineStage({
    required this.seq,
    required this.stageId,
    required this.name,
    this.code = '',
  });

  final int seq;
  final int stageId;
  final String code;
  final String name;

  factory PipelineStage.fromJson(Map<String, dynamic> json) => PipelineStage(
    seq: (json['seq'] as num?)?.toInt() ?? 0,
    stageId: (json['stageId'] as num?)?.toInt() ?? 0,
    code: '${json['code'] ?? ''}',
    name: '${json['name'] ?? ''}',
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
  });

  final int id;
  final String name;

  /// What an order gets when nobody chooses.
  final bool isDefault;
  final List<PipelineStage> stages;

  factory StagePipeline.fromJson(Map<String, dynamic> json) => StagePipeline(
    id: (json['id'] as num?)?.toInt() ?? 0,
    name: '${json['name'] ?? ''}',
    isDefault: json['isDefault'] == true,
    stages: [
      for (final entry in (json['stages'] as List?) ?? const [])
        if (entry is Map) PipelineStage.fromJson(entry.cast<String, dynamic>()),
    ],
  );
}
