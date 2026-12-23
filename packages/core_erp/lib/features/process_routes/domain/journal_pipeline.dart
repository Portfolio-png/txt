import 'package:flutter/foundation.dart';

import 'pipeline_graph.dart';

/// The pipeline as version 1 shows it (doc 22, "Version 1"; owner,
/// 2026-12-22: "the pipeline in itself is the journal"): one straight line of
/// nodes, each a name and a time, some with options — Material is "Self
/// procured · 2 days" or "Client procured · 2 days", Turning is one option
/// per machine.
///
/// It is a view of the one pipeline graph, never a shape of its own. A node
/// with options is kept as a decision made on the floor, one stage per
/// option, all meeting again at a merge; a plain node is a stage. A graph
/// that is anything else (a split, a decision made with the order, a way
/// back, an option of more than one stage) is not read as one: [read]
/// answers null and the screen shows it the way it always did.
@immutable
class JournalOption {
  const JournalOption({
    required this.key,
    required this.name,
    this.notifyAfterS,
  });

  /// The option's own stage in the graph.
  final String key;
  final String name;

  /// How long it may take before the owner is told; null for never.
  final int? notifyAfterS;

  JournalOption copyWith({
    String? name,
    int? notifyAfterS,
    bool forgetNotify = false,
  }) => JournalOption(
    key: key,
    name: name ?? this.name,
    notifyAfterS: forgetNotify ? null : notifyAfterS ?? this.notifyAfterS,
  );

  @override
  bool operator ==(Object other) =>
      other is JournalOption &&
      other.key == key &&
      other.name == name &&
      other.notifyAfterS == notifyAfterS;

  @override
  int get hashCode => Object.hash(key, name, notifyAfterS);
}

@immutable
class JournalStep {
  const JournalStep({
    required this.key,
    required this.name,
    this.icon,
    this.notifyAfterS,
    this.options = const <JournalOption>[],
    this.mergeKey,
  });

  /// The node in the graph: a stage, or the decision its options leave.
  final String key;
  final String name;
  final PipelineStepIcon? icon;

  /// A plain node's time. On a node with options each option has its own.
  final int? notifyAfterS;

  /// Two or more, or none.
  final List<JournalOption> options;

  /// Where its options meet again, once it has any.
  final String? mergeKey;

  bool get hasOptions => options.isNotEmpty;

  JournalStep copyWith({
    String? name,
    PipelineStepIcon? icon,
    int? notifyAfterS,
    bool forgetNotify = false,
    List<JournalOption>? options,
    String? mergeKey,
  }) => JournalStep(
    key: key,
    name: name ?? this.name,
    icon: icon ?? this.icon,
    notifyAfterS: forgetNotify ? null : notifyAfterS ?? this.notifyAfterS,
    options: options ?? this.options,
    mergeKey: mergeKey ?? this.mergeKey,
  );

  @override
  bool operator ==(Object other) =>
      other is JournalStep &&
      other.key == key &&
      other.name == name &&
      other.icon == icon &&
      other.notifyAfterS == notifyAfterS &&
      other.mergeKey == mergeKey &&
      listEquals(other.options, options);

  @override
  int get hashCode => Object.hash(
    key,
    name,
    icon,
    notifyAfterS,
    mergeKey,
    Object.hashAll(options),
  );
}

abstract final class JournalPipeline {
  /// [graph]'s nodes as one line, in order; null when it is not one.
  static List<JournalStep>? read(PipelineGraph graph) {
    if (graph.lines.any((line) => line.back)) return null;
    final starts = [
      for (final node in graph.nodes)
        if (node.kind == PipelineNodeKind.start) node,
    ];
    if (starts.length != 1) return null;
    final seen = <String>{starts.single.key};
    String? onlyNext(String key) {
      final out = graph.out(key);
      return out.length == 1 ? out.single.to : null;
    }

    final steps = <JournalStep>[];
    var at = onlyNext(starts.single.key);
    while (true) {
      if (at == null || !seen.add(at)) return null;
      final node = graph.node(at);
      if (node == null) return null;
      if (node.kind == PipelineNodeKind.end) break;
      if (node.kind == PipelineNodeKind.operation) {
        steps.add(
          JournalStep(
            key: node.key,
            name: node.name,
            icon: node.icon,
            notifyAfterS: node.notifyAfterS,
          ),
        );
        at = onlyNext(node.key);
        continue;
      }
      if (node.kind != PipelineNodeKind.decision ||
          node.decided != PipelineDecided.floor) {
        return null;
      }
      final ways = graph.out(node.key);
      if (ways.length < 2) return null;
      String? meets;
      final options = <JournalOption>[];
      for (final way in ways) {
        final option = graph.node(way.to);
        if (option == null ||
            option.kind != PipelineNodeKind.operation ||
            !seen.add(option.key)) {
          return null;
        }
        final next = onlyNext(option.key);
        if (next == null || (meets != null && next != meets)) return null;
        meets = next;
        options.add(
          JournalOption(
            key: option.key,
            name: option.name,
            notifyAfterS: option.notifyAfterS,
          ),
        );
      }
      final merge = graph.node(meets!);
      if (merge == null ||
          merge.kind != PipelineNodeKind.merge ||
          graph.into(merge.key).length != ways.length ||
          !seen.add(merge.key)) {
        return null;
      }
      steps.add(
        JournalStep(
          key: node.key,
          name: node.name,
          icon: node.icon,
          notifyAfterS: node.notifyAfterS,
          options: options,
          mergeKey: merge.key,
        ),
      );
      at = onlyNext(merge.key);
    }
    // A node off the line (drawn and left there) is not shown by a list.
    if (seen.length != graph.nodes.length) return null;
    return steps;
  }

  /// [graph] drawn again as [steps], one after another from its Start to its
  /// End. A node kept keeps what the list does not show (its stage, what it
  /// is done with, its note); a renamed one is a new stage, found or made by
  /// the server from its name.
  static PipelineGraph write(PipelineGraph graph, List<JournalStep> steps) {
    final start = graph.nodes.firstWhere(
      (node) => node.kind == PipelineNodeKind.start,
      orElse: () => PipelineGraph.blankNodes.first,
    );
    final end = graph.nodes.firstWhere(
      (node) => node.kind == PipelineNodeKind.end,
      orElse: () => PipelineGraph.blankNodes.last,
    );
    final taken = <String>{
      start.key,
      end.key,
      for (final step in steps) ...[
        step.key,
        for (final option in step.options) option.key,
        ?step.mergeKey,
      ],
    };
    final nodes = <PipelineGraphNode>[start];
    final lines = <PipelineLine>[];
    var last = start.key;

    PipelineGraphNode stage(
      String key,
      String name,
      PipelineStepIcon? icon,
      int? notifyAfterS,
    ) {
      final was = graph.node(key);
      if (was != null && was.kind == PipelineNodeKind.operation) {
        return was.copyWith(
          name: name,
          forgetStage: was.name != name,
          icon: icon,
          notifyAfterS: notifyAfterS,
          forgetNotify: notifyAfterS == null,
        );
      }
      return PipelineGraphNode(
        key: key,
        kind: PipelineNodeKind.operation,
        name: name,
        icon: icon ?? was?.icon,
        note: was?.note ?? '',
        notifyAfterS: notifyAfterS,
      );
    }

    for (final step in steps) {
      if (!step.hasOptions) {
        nodes.add(stage(step.key, step.name, step.icon, step.notifyAfterS));
        lines.add(PipelineLine(from: last, to: step.key));
        last = step.key;
        continue;
      }
      final was = graph.node(step.key);
      nodes.add(
        PipelineGraphNode(
          key: step.key,
          kind: PipelineNodeKind.decision,
          name: step.name,
          decided: PipelineDecided.floor,
          icon: step.icon ?? was?.icon,
          note: was?.note ?? '',
          notifyAfterS: step.notifyAfterS,
        ),
      );
      lines.add(PipelineLine(from: last, to: step.key));
      var merge = step.mergeKey;
      if (merge == null) {
        merge = graph.freshKey(taken);
        taken.add(merge);
      }
      for (final option in step.options) {
        nodes.add(stage(option.key, option.name, null, option.notifyAfterS));
        lines.add(
          PipelineLine(from: step.key, to: option.key, label: option.name),
        );
      }
      for (final option in step.options) {
        lines.add(PipelineLine(from: option.key, to: merge));
      }
      nodes.add(
        PipelineGraphNode(
          key: merge,
          kind: PipelineNodeKind.merge,
          name: graph.node(merge)?.name ?? '',
        ),
      );
      last = merge;
    }
    nodes.add(end);
    lines.add(PipelineLine(from: last, to: end.key));
    return graph.copyWith(nodes: nodes, lines: lines);
  }

  /// A key no node of [graph] or [steps] has.
  static String freshKey(PipelineGraph graph, List<JournalStep> steps) =>
      graph.freshKey({
        for (final step in steps) ...[
          step.key,
          for (final option in step.options) option.key,
          ?step.mergeKey,
        ],
      });

  /// What a node with options is called with one of them, as the phone and
  /// the list of what happened say it: "Material · Client procured".
  static String optionTitle(JournalStep step, JournalOption option) =>
      step.name.isEmpty ? option.name : '${step.name} · ${option.name}';
}
