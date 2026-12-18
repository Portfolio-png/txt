import 'package:flutter/foundation.dart';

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
@immutable
class PipelineStage {
  const PipelineStage({
    required this.seq,
    required this.stageId,
    required this.name,
    this.code = '',
    this.uses = const <StageUse>[],
  });

  final int seq;
  final int stageId;
  final String code;
  final String name;

  /// In the order they were added.
  final List<StageUse> uses;

  factory PipelineStage.fromJson(Map<String, dynamic> json) => PipelineStage(
    seq: (json['seq'] as num?)?.toInt() ?? 0,
    stageId: (json['stageId'] as num?)?.toInt() ?? 0,
    code: '${json['code'] ?? ''}',
    name: '${json['name'] ?? ''}',
    uses: [
      for (final entry in (json['uses'] as List?) ?? const [])
        if (entry is Map) ?StageUse.fromJson(entry.cast<String, dynamic>()),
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
