import '../../../process_routes/data/process_route_service.dart';
import '../../../process_routes/domain/stage_pipeline.dart';

/// The most nodes a main node holds under it, as the server allows.
const int kMostOptions = 6;

/// Where a node is in a pipeline: a stage of its own or a main node, at
/// [stage]; or, with [option], one of the nodes under that main node.
typedef PipelineNodeAt = ({int stage, int? option});

/// A stage as it is sent: its name, what it is done with, the nodes under it.
/// Changed in place, then kept with [savePipelineNodes].
class PipelineNode {
  PipelineNode(this.name, [List<StageUse>? uses, List<PipelineNode>? options])
    : uses = uses ?? <StageUse>[],
      options = options ?? <PipelineNode>[];

  factory PipelineNode.of(PipelineStage stage) => PipelineNode(
    stage.name,
    [
      for (final use in stage.uses)
        if (!use.gone) use,
    ],
    [for (final option in stage.options) PipelineNode.of(option)],
  );

  String name;
  final List<StageUse> uses;
  final List<PipelineNode> options;
}

/// [pipeline]'s stages, to be changed and kept again. A machine or bench no
/// longer there is left out: the server would refuse it.
List<PipelineNode> pipelineNodesOf(StagePipeline pipeline) => [
  for (final stage in pipeline.stages) PipelineNode.of(stage),
];

/// Keeps [nodes] as [pipeline], with [name] or its own name. A pipeline not
/// yet kept (id 0) is made. A server that did not keep the nodes under a
/// main node (one from before them) is said to, never passed over.
Future<StagePipeline> savePipelineNodes(
  ProcessRouteService service,
  StagePipeline pipeline,
  List<PipelineNode> nodes, {
  String? name,
}) async {
  final saved = await _send(service, pipeline, nodes, name: name);
  for (final node in nodes) {
    if (node.options.isEmpty) continue;
    final kept = saved.stages
        .where((stage) => stage.name.toLowerCase() == node.name.toLowerCase())
        .firstOrNull;
    if (kept == null || kept.options.length != node.options.length) {
      throw ProcessRouteException(
        'The server did not keep the nodes under ${node.name}. It needs '
        'restarting on the new version.',
      );
    }
  }
  return saved;
}

Future<StagePipeline> _send(
  ProcessRouteService service,
  StagePipeline pipeline,
  List<PipelineNode> nodes, {
  String? name,
}) => service.savePipeline(
  id: pipeline.id > 0 ? pipeline.id : null,
  name: name ?? pipeline.name,
  stages: [for (final node in nodes) node.name],
  uses: {
    for (final node in nodes) ...{
      node.name: node.uses,
      for (final option in node.options) option.name: option.uses,
    },
  },
  options: {
    for (final node in nodes)
      if (node.options.isNotEmpty)
        node.name: [for (final option in node.options) option.name],
  },
  isDefault: pipeline.isDefault,
);

String tidyPipelineName(String text) =>
    text.trim().replaceAll(RegExp(r'\s+'), ' ');

/// Why the server refused, in words.
String pipelineRefusal(Object error) => switch (error) {
  ProcessRouteException(:final message)
      when !message.startsWith('Could not reach') =>
    message,
  _ => 'The server could not be reached. Try again.',
};

/// The name in [pipeline] that is [name] in other letters, if one is.
String? pipelineNameTaken(StagePipeline pipeline, String name) {
  final wanted = name.toLowerCase();
  for (final stage in pipeline.stages) {
    for (final one in [stage, ...stage.options]) {
      if (one.name.toLowerCase() == wanted) return one.name;
    }
  }
  return null;
}

/// Renames [pipeline], its stages as they are. Null with the reason in
/// [onError] when it is refused.
Future<StagePipeline?> renamePipeline(
  ProcessRouteService service,
  StagePipeline pipeline,
  String name, {
  required void Function(String error) onError,
}) async {
  try {
    return await savePipelineNodes(
      service,
      pipeline,
      pipelineNodesOf(pipeline),
      name: tidyPipelineName(name),
    );
  } catch (error) {
    onError(pipelineRefusal(error));
    return null;
  }
}

/// [nodes] drawn as a pipeline not yet kept, under [like]'s name: the new
/// pipeline is written on the same flowchart, and kept whole by its Save.
StagePipeline pipelineNotKept(StagePipeline like, List<PipelineNode> nodes) {
  var seq = 0;
  PipelineStage stageOf(PipelineNode node) {
    seq += 1;
    return PipelineStage(
      seq: seq,
      stageId: -seq,
      name: node.name,
      uses: List.unmodifiable(node.uses),
      options: List.unmodifiable([
        for (final option in node.options) stageOf(option),
      ]),
    );
  }

  return StagePipeline(
    id: 0,
    name: like.name,
    isDefault: like.isDefault,
    stages: List.unmodifiable([for (final node in nodes) stageOf(node)]),
  );
}
