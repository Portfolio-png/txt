import 'package:core_erp/features/process_routes/domain/pipeline_graph.dart';

/// Cutting, then a finish chosen with the order: anodised and sealed, or
/// painted (powder or wet, chosen too), then packed (doc 21 P3).
PipelineGraph finishesPipeline(int pipelineId) {
  PipelineGraphNode op(String key, String name) =>
      PipelineGraphNode(key: key, kind: PipelineNodeKind.operation, name: name);
  PipelineGraphNode decision(String key, String name) => PipelineGraphNode(
    key: key,
    kind: PipelineNodeKind.decision,
    name: name,
    decided: PipelineDecided.order,
  );
  PipelineLine line(String from, String to, [String label = '']) =>
      PipelineLine(from: from, to: to, label: label);
  return PipelineGraph(
    pipelineId: pipelineId,
    name: 'Finishes',
    nodes: [
      const PipelineGraphNode(
        key: 'start',
        kind: PipelineNodeKind.start,
        name: 'Start',
      ),
      op('cut', 'Cutting'),
      decision('finish', 'Finish'),
      op('anod', 'Anodising'),
      op('seal', 'Sealing'),
      op('paint', 'Painting'),
      decision('coat', 'Coat'),
      op('powder', 'Powder coat'),
      op('wet', 'Wet paint'),
      const PipelineGraphNode(key: 'coated', kind: PipelineNodeKind.merge),
      const PipelineGraphNode(key: 'done', kind: PipelineNodeKind.merge),
      op('pack', 'Packing'),
      const PipelineGraphNode(
        key: 'end',
        kind: PipelineNodeKind.end,
        name: 'End product',
      ),
    ],
    lines: [
      line('start', 'cut'),
      line('cut', 'finish'),
      line('finish', 'anod', 'Anodising'),
      line('finish', 'paint', 'Painting'),
      line('anod', 'seal'),
      line('seal', 'done'),
      line('paint', 'coat'),
      line('coat', 'powder', 'Powder coat'),
      line('coat', 'wet', 'Wet paint'),
      line('powder', 'coated'),
      line('wet', 'coated'),
      line('coated', 'done'),
      line('done', 'pack'),
      line('pack', 'end'),
    ],
  );
}
