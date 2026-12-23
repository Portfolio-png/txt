import 'package:core_erp/features/process_routes/domain/journal_pipeline.dart';
import 'package:core_erp/features/process_routes/domain/pipeline_graph.dart';
import 'package:flutter_test/flutter_test.dart';

const _day = 24 * 3600;

PipelineGraph _graph(List<PipelineGraphNode> nodes, List<PipelineLine> lines) =>
    PipelineGraph(
      pipelineId: 1,
      name: 'Our pipeline',
      nodes: nodes,
      lines: lines,
    );

/// Material (Self / Client procured) → Pre-processing → End.
PipelineGraph _material() => _graph(
  const [
    PipelineGraphNode(key: 'start', kind: PipelineNodeKind.start),
    PipelineGraphNode(
      key: 'k1',
      kind: PipelineNodeKind.decision,
      name: 'Material',
      decided: PipelineDecided.floor,
      icon: PipelineStepIcon.buying,
    ),
    PipelineGraphNode(
      key: 'k2',
      kind: PipelineNodeKind.operation,
      name: 'Self procured',
      stageId: 7,
      notifyAfterS: 2 * _day,
    ),
    PipelineGraphNode(
      key: 'k3',
      kind: PipelineNodeKind.operation,
      name: 'Client procured',
      stageId: 8,
      notifyAfterS: 2 * _day,
    ),
    PipelineGraphNode(key: 'k4', kind: PipelineNodeKind.merge),
    PipelineGraphNode(
      key: 'k5',
      kind: PipelineNodeKind.operation,
      name: 'Pre-processing',
      stageId: 9,
      note: 'Face and centre',
      notifyAfterS: _day,
    ),
    PipelineGraphNode(key: 'end', kind: PipelineNodeKind.end),
  ],
  const [
    PipelineLine(from: 'start', to: 'k1'),
    PipelineLine(from: 'k1', to: 'k2', label: 'Self procured'),
    PipelineLine(from: 'k1', to: 'k3', label: 'Client procured'),
    PipelineLine(from: 'k2', to: 'k4'),
    PipelineLine(from: 'k3', to: 'k4'),
    PipelineLine(from: 'k4', to: 'k5'),
    PipelineLine(from: 'k5', to: 'end'),
  ],
);

void main() {
  test('a node with options reads as one step with its options', () {
    final steps = JournalPipeline.read(_material())!;
    expect(steps.map((step) => step.name), ['Material', 'Pre-processing']);
    final material = steps.first;
    expect(material.icon, PipelineStepIcon.buying);
    expect(material.mergeKey, 'k4');
    expect(material.options.map((option) => option.name), [
      'Self procured',
      'Client procured',
    ]);
    expect(material.options.first.notifyAfterS, 2 * _day);
    expect(steps.last.hasOptions, isFalse);
    expect(steps.last.notifyAfterS, _day);
    expect(
      JournalPipeline.optionTitle(material, material.options.last),
      'Material · Client procured',
    );
  });

  test('written back unchanged it is the same drawing', () {
    final graph = _material();
    final again = JournalPipeline.write(graph, JournalPipeline.read(graph)!);
    expect(again.sameDrawing(graph), isTrue);
    // What the list does not show is kept.
    expect(again.node('k5')!.note, 'Face and centre');
    expect(again.node('k5')!.stageId, 9);
  });

  test('a renamed stage forgets its old stage; a new step is put in', () {
    final graph = _material();
    final steps = JournalPipeline.read(graph)!;
    final key = JournalPipeline.freshKey(graph, steps);
    final changed = [
      steps.first.copyWith(
        options: [
          steps.first.options.first,
          steps.first.options.last.copyWith(name: 'From the customer'),
        ],
      ),
      JournalStep(key: key, name: 'Turning', notifyAfterS: 4 * 3600),
      steps.last,
    ];
    final written = JournalPipeline.write(graph, changed);
    expect(written.node('k3')!.name, 'From the customer');
    expect(written.node('k3')!.stageId, isNull);
    expect(
      written.lines
          .where((line) => line.from == 'k1')
          .map((line) => line.label),
      ['Self procured', 'From the customer'],
    );
    expect(written.node(key)!.kind, PipelineNodeKind.operation);
    expect(written.out('k4').single.to, key);
    expect(written.out(key).single.to, 'k5');
    expect(JournalPipeline.read(written)!.length, 3);
  });

  test('a plain step given options becomes a decision with a merge', () {
    final graph = _material();
    final steps = JournalPipeline.read(graph)!;
    final pre = steps.last;
    final a = JournalPipeline.freshKey(graph, steps);
    final b = graph.freshKey({a});
    final turned = pre.copyWith(
      options: [
        JournalOption(key: a, name: 'CNC Lathe-1', notifyAfterS: 4 * 3600),
        JournalOption(key: b, name: 'Traub', notifyAfterS: 6 * 3600),
      ],
    );
    final written = JournalPipeline.write(graph, [steps.first, turned]);
    expect(written.node('k5')!.kind, PipelineNodeKind.decision);
    expect(written.node('k5')!.decided, PipelineDecided.floor);
    final read = JournalPipeline.read(written)!;
    expect(read.last.options.map((option) => option.name), [
      'CNC Lathe-1',
      'Traub',
    ]);
    expect(read.last.mergeKey, isNotNull);
    expect(
      {a, b, read.last.mergeKey}.length,
      3,
      reason: 'every new node has its own key',
    );
    expect(checkPipelineGraph(written.nodes, written.lines), isEmpty);
  });

  test('taking every step out leaves Start straight to End', () {
    final written = JournalPipeline.write(_material(), const []);
    expect(written.nodes.map((node) => node.kind), [
      PipelineNodeKind.start,
      PipelineNodeKind.end,
    ]);
    expect(JournalPipeline.read(written), isEmpty);
  });

  test('a graph that is not one line is not read as one', () {
    final split = _graph(
      const [
        PipelineGraphNode(key: 'start', kind: PipelineNodeKind.start),
        PipelineGraphNode(key: 's', kind: PipelineNodeKind.split),
        PipelineGraphNode(
          key: 'a',
          kind: PipelineNodeKind.operation,
          name: 'A',
        ),
        PipelineGraphNode(
          key: 'b',
          kind: PipelineNodeKind.operation,
          name: 'B',
        ),
        PipelineGraphNode(key: 'm', kind: PipelineNodeKind.merge),
        PipelineGraphNode(key: 'end', kind: PipelineNodeKind.end),
      ],
      const [
        PipelineLine(from: 'start', to: 's'),
        PipelineLine(from: 's', to: 'a', label: 'A'),
        PipelineLine(from: 's', to: 'b', label: 'B'),
        PipelineLine(from: 'a', to: 'm'),
        PipelineLine(from: 'b', to: 'm'),
        PipelineLine(from: 'm', to: 'end'),
      ],
    );
    expect(JournalPipeline.read(split), isNull);

    final back = _graph(_material().nodes, [
      ..._material().lines,
      const PipelineLine(from: 'k5', to: 'k5', back: true, mostTimes: 2),
    ]);
    expect(JournalPipeline.read(back), isNull);

    final stray = _graph([
      ..._material().nodes,
      const PipelineGraphNode(
        key: 'k9',
        kind: PipelineNodeKind.operation,
        name: 'Left over',
      ),
    ], _material().lines);
    expect(JournalPipeline.read(stray), isNull);
  });
}
