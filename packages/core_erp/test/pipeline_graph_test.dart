import 'dart:convert';

import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/process_routes/domain/pipeline_graph.dart';
import 'package:core_erp/features/process_routes/domain/stage_pipeline.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/pipeline_builder_layout.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

PipelineGraphNode _stage(String key, String name) =>
    PipelineGraphNode(key: key, kind: PipelineNodeKind.operation, name: name);

PipelineGraph _blank() => const PipelineGraph(
  pipelineId: 1,
  name: 'Plates',
  nodes: PipelineGraph.blankNodes,
  lines: PipelineGraph.blankLines,
).drawn();

/// The owner's picture (2026-12-19): cut, split three ways, a hold and a
/// rework on two of them, back together before assembly.
PipelineGraph _picture() {
  var g = _blank();
  g = g.insertOn(g.into('end').single, _stage('cut', 'Cutting'));
  g = g.insertOn(
    g.into('end').single,
    const PipelineGraphNode(
      key: 'split',
      kind: PipelineNodeKind.split,
      name: 'Batch split',
    ),
    firstWay: 'Good',
  );
  g = g.addWay('split', _stage('hold', 'Quality Hold'), 'Hold')!;
  g = g.addWay('split', _stage('rework', 'Rework'), 'Rework')!;
  g = g.insertOn(g.out('rework').single, _stage('reinspect', 'Re-inspection'));
  final merge = g.mergeOf('split')!;
  g = g.insertOn(g.out(merge).single, _stage('assembly', 'Assembly'));
  return g;
}

void main() {
  test('the picture is drawn by the builder\'s own changes, breaks no rule, '
      'and its ways meet at one merge', () {
    final g = _picture();
    expect(g.problems, isEmpty);
    expect(g.out('split').map((l) => l.label), ['Good', 'Hold', 'Rework']);
    final merge = g.mergeOf('split')!;
    expect(g.node(merge)!.kind, PipelineNodeKind.merge);
    expect(g.into(merge).length, 3);
    expect(g.wayNodes(g.out('split')[2]), ['rework', 'reinspect']);
    expect(g.wayNodes(g.out('split')[0]), isEmpty, reason: 'straight on');
    // Splits: not something an order goes through today.
    expect(pipelineGraphToList(g), isNull);
  });

  test('a rule broken is named on its node, as the server names it', () {
    var g = _blank();
    g = g.insertOn(
      g.into('end').single,
      const PipelineGraphNode(key: 's', kind: PipelineNodeKind.split),
    );
    final merge = g.mergeOf('s')!;
    expect(
      {for (final p in g.problems) '${p.code}@${p.node}'},
      {'node_lines_out@s', 'node_lines_in@$merge'},
    );
    expect(
      g.problemsOf('s').single.message,
      'A split takes 2 to 6 lines out of it, not 1 line.',
    );
    expect(
      g.problemsOf(merge).single.message,
      'A merge takes at least 2 lines into it, not 1 line.',
    );

    g = g.addWay('s', _stage('a', 'Turning'), 'Way 2')!;
    expect(g.problems, isEmpty);
    g = g.nameWay(g.out('s').last, 'way 1');
    expect(g.problems.single.code, 'line_label_twice');
    g = g.nameWay(g.out('s').last, '');
    expect(g.problems.single.code, 'line_label_missing');
    g = g.nameWay(g.out('s').last, 'Way 2');

    // A stage twice, unless the master says it repeats.
    final twice = g.insertOn(g.into('end').single, _stage('b', 'turning'));
    expect(twice.problems.single.code, 'route_stage_repeated');
    expect(
      checkPipelineGraph(
        [
          for (final n in twice.nodes)
            n.key == 'a' || n.key == 'b'
                ? PipelineGraphNode(
                    key: n.key,
                    kind: n.kind,
                    name: n.name,
                    stageId: 5,
                  )
                : n,
        ],
        twice.lines,
        repeatable: {5},
      ),
      isEmpty,
    );

    // Taken out, a node's line is joined again; the only node on a way
    // takes the way when another runs straight on.
    expect(g.remove('a').out('s').length, 1);
    expect(g.remove('s').lines, PipelineGraph.blankLines);
    expect(g.remove('s').nodes.length, 2);
  });

  test('ways move and are taken out with what is on them', () {
    var g = _picture();
    g = g.moveWay(g.out('split')[2], -2);
    expect(g.out('split').map((l) => l.label), ['Rework', 'Good', 'Hold']);
    g = g.removeWay(g.out('split').first);
    expect(g.out('split').map((l) => l.label), ['Good', 'Hold']);
    expect(g.node('rework'), isNull);
    expect(g.node('reinspect'), isNull);
    expect(g.problems, isEmpty);
  });

  test('today\'s list is a graph and back the same, a main node a decision '
      'made at the order', () {
    const stages = [
      PipelineStage(seq: 1, stageId: 1, name: 'Turning'),
      PipelineStage(
        seq: 2,
        stageId: 2,
        name: 'Milling',
        options: [
          PipelineStage(seq: 3, stageId: 3, name: 'Face'),
          PipelineStage(seq: 4, stageId: 4, name: 'Slot'),
        ],
      ),
    ];
    final drawn = pipelineListToGraph(stages);
    final g = PipelineGraph(
      pipelineId: 1,
      name: 'x',
      nodes: drawn.nodes,
      lines: drawn.lines,
    ).drawn();
    expect(g.problems, isEmpty);
    expect(g.node('n2')!.decided, PipelineDecided.order);
    expect(g.out('n2').map((l) => l.label), ['Face', 'Slot']);
    final back = pipelineGraphToList(g)!;
    expect(back.map((s) => s.name), ['Turning', 'Milling']);
    expect(back[1].options.map((s) => s.name), ['Face', 'Slot']);
  });

  test('laid out top to bottom, the ways side by side and meeting under '
      'them', () {
    final g = _picture();
    final layout = PipelineBuilderLayout.of(g);
    expect(layout.tidy, isTrue);
    final b = layout.boxes;
    final merge = g.mergeOf('split')!;
    expect(b['cut']!.top, greaterThan(b['start']!.bottom));
    expect(b['split']!.top, greaterThan(b['cut']!.bottom));
    expect(b['hold']!.top, b['rework']!.top);
    expect(b['rework']!.left, greaterThan(b['hold']!.right));
    expect(b['reinspect']!.top, greaterThan(b['rework']!.bottom));
    expect(b[merge]!.top, greaterThan(b['reinspect']!.bottom));
    expect(b[merge]!.center.dx, closeTo(b['split']!.center.dx, 0.01));
    expect(b['assembly']!.top, greaterThan(b[merge]!.bottom));
    expect(b['end']!.top, greaterThan(b['assembly']!.bottom));
    // The way straight on runs through its own column, left of the others.
    final good = layout.lines.firstWhere((l) => l.line.label == 'Good');
    expect(good.through, hasLength(2));
    expect(good.through.first.dx, lessThan(b['hold']!.left));
    expect(good.through.last.dx, good.through.first.dx, reason: 'straight down');
    expect(good.through.last.dy, greaterThanOrEqualTo(b['reinspect']!.bottom));
    expect(layout.adders['split']!.dx, greaterThan(b['rework']!.right));
    // Nothing overlaps.
    final rects = b.values.toList();
    for (var i = 0; i < rects.length; i += 1) {
      for (var j = i + 1; j < rects.length; j += 1) {
        expect(rects[i].overlaps(rects[j]), isFalse);
      }
    }
  });

  test('a graph the builder does not draw itself is laid out row by row', () {
    final g = PipelineGraph(
      pipelineId: 1,
      name: 'x',
      nodes: [
        ...PipelineGraph.blankNodes,
        _stage('a', 'A'),
        _stage('b', 'B'),
      ],
      lines: const [
        PipelineLine(from: 'start', to: 'a'),
        PipelineLine(from: 'start', to: 'b'),
        PipelineLine(from: 'a', to: 'end'),
        PipelineLine(from: 'b', to: 'end'),
      ],
    ).drawn();
    final layout = PipelineBuilderLayout.of(g);
    expect(layout.tidy, isFalse);
    expect(layout.boxes.length, 4);
    expect(layout.boxes['a']!.top, layout.boxes['b']!.top);
    expect(g.problemsOf('start').single.code, 'node_lines_out');
  });

  test('demo builds keep versions: a draft from the published one, '
      'published again, the one before retired', () async {
    final service = ProcessRouteService(baseUrl: '', useMockResponses: true);
    final standard = (await service.pipelines()).first;
    expect(standard.version, 1);
    expect(standard.shape, 'list');
    expect(standard.forOrders, isTrue);
    final published = await service.pipelineGraph(standard.id);
    expect(published.isPublished, isTrue);

    var draft = await service.startPipelineDraft(standard.id);
    expect(draft.version, 2);
    expect(draft.isDraft, isTrue);
    expect((await service.pipelines()).first.hasDraft, isTrue);
    draft = await service.savePipelineDraft(
      standard.id,
      draft.insertOn(draft.into('end').single, _stage('k1', 'Anodising')),
      expectedRevision: draft.revision,
    );
    expect(draft.node('k1')!.stageId, isNotNull);
    await expectLater(
      service.savePipelineDraft(standard.id, draft, expectedRevision: 0),
      throwsA(
        isA<ProcessRouteException>().having(
          (e) => e.code,
          'code',
          'draft_changed',
        ),
      ),
    );
    final now = await service.publishPipeline(
      standard.id,
      expectedRevision: draft.revision,
    );
    expect(now.version, 2);
    final listed = (await service.pipelines()).first;
    expect(listed.version, 2);
    expect(listed.stages.last.name, 'Anodising');
    expect(
      (await service.pipelineVersions(standard.id)).map(
        (v) => '${v.version} ${v.status}',
      ),
      ['2 published', '1 retired'],
    );
  });

  test('a draft goes to the server as its nodes and lines with the revision '
      'it was drawn on, and a refused publish brings every problem', () async {
    final asked = <String>[];
    Object? sent;
    final graph = {
      'pipelineId': 4,
      'name': 'Plates',
      'isDefault': false,
      'versionId': 9,
      'version': 2,
      'status': 'draft',
      'revision': 3,
      'publishedAt': null,
      'nodes': [
        {'key': 'start', 'kind': 'start', 'stageId': null, 'code': '', 'name': 'Start', 'decidedWhen': null, 'uses': []},
        {
          'key': 'k1', 'kind': 'operation', 'stageId': 12, 'code': 'turning', 'name': 'Turning', 'decidedWhen': null,
          'uses': [
            {'kind': 'machine', 'id': 7, 'name': 'VMC 1', 'gone': false},
          ],
        },
        {'key': 'k2', 'kind': 'decision', 'stageId': null, 'code': '', 'name': 'Disposition', 'decidedWhen': 'floor', 'uses': []},
        {'key': 'end', 'kind': 'end', 'stageId': null, 'code': '', 'name': 'End product', 'decidedWhen': null, 'uses': []},
      ],
      'lines': [
        {'from': 'start', 'to': 'k1', 'label': ''},
        {'from': 'k1', 'to': 'k2', 'label': ''},
        {'from': 'k2', 'to': 'end', 'label': 'Pass'},
      ],
      'problems': [
        {'code': 'node_lines_out', 'node': 'k2', 'message': 'Disposition takes 2 to 6 lines out of it, not 1 line.'},
      ],
    };
    final service = ProcessRouteService(
      baseUrl: 'http://paper.test',
      client: MockClient((request) async {
        asked.add('${request.method} ${request.url.path}');
        if (request.body.isNotEmpty) sent = jsonDecode(request.body);
        if (request.url.path.endsWith('/publish')) {
          return http.Response(
            jsonEncode({
              'success': false,
              'code': 'pipeline_invalid',
              'error': 'Plates cannot be published yet: Disposition takes 2 to 6 lines out of it, not 1 line.',
              'problems': graph['problems'],
            }),
            422,
          );
        }
        return http.Response(jsonEncode({'success': true, 'graph': graph}), 200);
      }),
    );
    final read = await service.pipelineGraph(4, version: 'draft');
    expect(read.node('k2')!.decided, PipelineDecided.floor);
    expect(read.node('k1')!.uses, [StageUse.machine(7, 'VMC 1')]);
    expect(read.problemsOf('k2').single.code, 'node_lines_out');
    expect(read.problems, checkPipelineGraph(read.nodes, read.lines),
        reason: 'the app finds the same problems the server does');

    await service.savePipelineDraft(4, read, expectedRevision: 3);
    expect(sent, {
      'nodes': [
        {'key': 'start', 'kind': 'start', 'name': 'Start'},
        {
          'key': 'k1', 'kind': 'operation', 'name': 'Turning',
          'uses': [
            {'kind': 'machine', 'id': 7, 'name': 'VMC 1'},
          ],
        },
        {'key': 'k2', 'kind': 'decision', 'name': 'Disposition', 'decidedWhen': 'floor'},
        {'key': 'end', 'kind': 'end', 'name': 'End product'},
      ],
      'lines': graph['lines'],
      'expectedRevision': 3,
    });
    await expectLater(
      service.publishPipeline(4, expectedRevision: 3),
      throwsA(
        isA<PipelineInvalidException>()
            .having((e) => e.problems.single.node, 'node', 'k2')
            .having((e) => e.message, 'message', contains('cannot be published yet')),
      ),
    );
    await service.startPipelineDraft(4);
    await service.createDrawnPipeline('Plates');
    expect(asked, [
      'GET /api/process-stages/pipelines/4/graph',
      'PUT /api/process-stages/pipelines/4/draft',
      'POST /api/process-stages/pipelines/4/publish',
      'POST /api/process-stages/pipelines/4/draft',
      'POST /api/process-stages/pipelines/drawn',
    ]);
  });

  test('an order walks the ways chosen with it, as the server does, and a '
      'way must start with a stage', () {
    // Cutting; Finish: Anodising › Sealing, or Painting then Coat: Powder
    // coat or Wet paint; Packing. Stage ids are each node's place.
    PipelineGraphNode decision(String key, String name) => PipelineGraphNode(
      key: key,
      kind: PipelineNodeKind.decision,
      name: name,
      decided: PipelineDecided.order,
    );
    PipelineGraphNode withId(PipelineGraphNode node, int id) =>
        PipelineGraphNode(
          key: node.key,
          kind: node.kind,
          name: node.name,
          decided: node.decided,
          stageId: node.namesStage ? id : null,
        );
    final raw = [
      const PipelineGraphNode(key: 'start', kind: PipelineNodeKind.start),
      _stage('cut', 'Cutting'),
      decision('finish', 'Finish'),
      _stage('anod', 'Anodising'),
      _stage('seal', 'Sealing'),
      _stage('paint', 'Painting'),
      decision('coat', 'Coat'),
      _stage('powder', 'Powder coat'),
      _stage('wet', 'Wet paint'),
      const PipelineGraphNode(key: 'coated', kind: PipelineNodeKind.merge),
      const PipelineGraphNode(key: 'done', kind: PipelineNodeKind.merge),
      _stage('pack', 'Packing'),
      const PipelineGraphNode(key: 'end', kind: PipelineNodeKind.end),
    ];
    PipelineLine l(String from, String to, [String label = '']) =>
        PipelineLine(from: from, to: to, label: label);
    final lines = [
      l('start', 'cut'),
      l('cut', 'finish'),
      l('finish', 'anod', 'Anodising'),
      l('finish', 'paint', 'Painting'),
      l('anod', 'seal'),
      l('seal', 'done'),
      l('paint', 'coat'),
      l('coat', 'powder', 'Powder coat'),
      l('coat', 'wet', 'Wet paint'),
      l('powder', 'coated'),
      l('wet', 'coated'),
      l('coated', 'done'),
      l('done', 'pack'),
      l('pack', 'end'),
    ];
    final g = PipelineGraph(
      pipelineId: 4,
      name: 'Finishes',
      versionId: 77,
      version: 3,
      status: 'published',
      nodes: [for (final (i, node) in raw.indexed) withId(node, i + 1)],
      lines: lines,
    ).drawn();
    expect(g.problems, isEmpty);
    expect(g.takesOrders, isTrue);
    int id(String key) => g.node(key)!.stageId!;

    List<String> walked(Map<int, int> choices) => [
      for (final step in g.orderPath(choices)!.steps)
        step.groupName.isEmpty
            ? step.node.name
            : '${step.groupName} · ${step.node.name}',
    ];
    expect(walked({}), [
      'Cutting',
      'Finish · Anodising',
      'Finish · Sealing',
      'Packing',
    ]);
    expect(walked({id('finish'): id('paint'), id('coat'): id('wet')}), [
      'Cutting',
      'Finish · Painting',
      'Coat · Wet paint',
      'Packing',
    ]);

    // The list New Order works from: each way chosen on its first stage.
    final pipeline = StagePipeline.fromJson({
      'id': 4,
      'name': 'Finishes',
      'version': 3,
      'versionId': 77,
      'shape': 'graph',
      'forOrders': true,
      'stages': const <Object>[],
      'nodes': [for (final node in g.nodes) node.toJson()..['stageId'] = node.stageId],
      'lines': [for (final line in g.lines) line.toJson()],
    });
    expect(pipeline.forOrders, isTrue);
    expect(pipeline.versionId, 77);
    final painted = pipeline.orderStages({id('finish'): id('paint')});
    expect(
      [for (final one in painted) '${one.seq} ${one.stage.name} ${one.nodeKey}'],
      ['1 Cutting cut', '2 Painting paint', '3 Powder coat powder', '4 Packing pack'],
    );
    expect(painted[1].ways!.mainStageId, id('finish'));
    expect([for (final way in painted[1].ways!.options) way.name], [
      'Anodising',
      'Painting',
    ]);
    expect(painted[2].ways!.mainStageId, id('coat'));
    expect(painted[0].ways, isNull);
    expect(pipeline.allStageIds, containsAll([id('seal'), id('wet')]));

    // A way going straight on cannot be chosen by its stage.
    final straight = g.drawn(
      lines: [
        for (final line in g.lines)
          if (line.from == 'coat' && line.to == 'wet')
            l('coat', 'coated', 'None')
          else if (line.from != 'wet')
            line,
      ],
      nodes: [
        for (final node in g.nodes)
          if (node.key != 'wet') node,
      ],
    );
    expect(
      [for (final p in straight.problems) '${p.code} ${p.node} ${p.message}'],
      [
        'decision_way_stage coat Each way out of Coat starts with a stage: an '
            'order chooses the way by it.',
      ],
    );
    expect(straight.takesOrders, isFalse);

    // Decided on the floor (doc 21 P4): the order keeps lots and goes down
    // every way of it, each way whole, under the order's own choice.
    final floor = g.drawn(
      nodes: [
        for (final node in g.nodes)
          node.key == 'coat'
              ? node.copyWith(decided: PipelineDecided.floor)
              : node,
      ],
    );
    expect(g.hasLots, isFalse);
    expect(floor.hasLots, isTrue);
    expect(floor.takesOrders, isTrue);
    expect(floor.orderPath({id('finish'): id('paint')}), isNull);
    List<String> lots(PipelineGraph graph, Map<int, int> choices) => [
      for (final step in graph.lotPath(choices)!.steps)
        step.groupName.isEmpty
            ? step.node.name
            : '${step.groupName} · ${step.node.name}',
    ];
    expect(lots(floor, {id('finish'): id('paint')}), [
      'Cutting',
      'Finish · Painting',
      'Finish · Powder coat',
      'Finish · Wet paint',
      'Packing',
    ]);
    expect(lots(floor, {}), [
      'Cutting',
      'Finish · Anodising',
      'Finish · Sealing',
      'Packing',
    ]);
    expect(
      [for (final one in floor.lotPath()!.choices) one.decisionStageId],
      [id('finish')],
    );
  });

  test('a split keeps lots: every way is walked whole, the merge after all '
      'of them', () {
    final g = _picture();
    expect(g.problems, isEmpty);
    expect(g.hasLots, isTrue);
    expect(g.takesOrders, isTrue);
    expect(g.orderPath(), isNull);
    expect([for (final step in g.lotPath()!.steps) step.node.name], [
      'Cutting',
      'Quality Hold',
      'Rework',
      'Re-inspection',
      'Assembly',
    ]);
    // Nothing but Start and End: no stage to go through.
    expect(_blank().takesOrders, isFalse);
  });

  test('a way back: the decision\'s fail way goes back to an earlier '
      'stage at most N times, the pass way carries the run on with no '
      'merge, and the rules are the server\'s', () {
    var g = _blank();
    g = g.insertOn(g.into('end').single, _stage('cut', 'Cutting'));
    g = g.insertOn(g.into('end').single, _stage('turn', 'Turning'));
    g = g.insertOn(g.into('end').single, _stage('insp', 'Inspect'));
    g = g.insertOn(
      g.into('end').single,
      const PipelineGraphNode(
        key: 'qc',
        kind: PipelineNodeKind.decision,
        name: 'Passed?',
        decided: PipelineDecided.floor,
      ),
      firstWay: 'Pass',
    );
    g = g.insertOn(g.into('end').single, _stage('pack', 'Pack'));
    expect(g.backTargets('qc').map((n) => n.key), ['cut', 'turn', 'insp']);

    g = g.addBackWay('qc', _stage('fix', 'Deburr'), 'Fail', 'turn', 2);
    expect(g.problems, isEmpty);
    final fail = g.allOut('qc').last;
    expect(fail.label, 'Fail');
    expect(g.goesBack(fail), isTrue);
    expect(g.onwardOf('qc')!.label, 'Pass');
    expect(g.mergeOf('qc'), isNull, reason: 'one way on: no merge left');
    expect(g.nodes.where((n) => n.kind == PipelineNodeKind.merge), isEmpty);
    final back = g.backFrom('fix')!;
    expect([back.to, back.back, back.mostTimes], ['turn', true, 2]);
    expect(g.loopNodes, {'turn', 'insp', 'qc', 'fix'});
    expect(g.out('fix'), isEmpty, reason: 'a way back is not a way on');
    expect(g.wayNodes(fail), ['fix']);
    expect(g.wayNodes(g.onwardOf('qc')!), isEmpty);
    expect(g.removeWay(g.onwardOf('qc')!), same(g));

    // Saved and read back the same.
    final again = PipelineGraph.fromJson(
      jsonDecode(jsonEncode(g.drawingJson())) as Map<String, dynamic>,
    );
    expect(again.backFrom('fix'), back);
    expect(g.backTimes(back, 3).backFrom('fix')!.mostTimes, 3);

    // Straight back, with nothing in between.
    final straight = _blank()
        .insertOn(_blank().into('end').single, _stage('cut', 'Cutting'));
    var s = straight.insertOn(
      straight.into('end').single,
      const PipelineGraphNode(
        key: 'qc',
        kind: PipelineNodeKind.decision,
        name: 'Passed?',
        decided: PipelineDecided.floor,
      ),
      firstWay: 'Pass',
    );
    s = s.addBackWay('qc', null, 'Fail', 'cut', 1);
    expect(s.problems, isEmpty);
    expect(s.allOut('qc').last.back, isTrue);

    // Each rule named where it is broken.
    String codes(PipelineGraph graph) =>
        (graph.problems.map((p) => '${p.code}@${p.node}').toList()..sort())
            .join(' ');
    final undecided = g.drawn(
      nodes: [
        for (final n in g.nodes)
          n.key == 'qc'
              ? PipelineGraphNode(
                  key: 'qc',
                  kind: PipelineNodeKind.decision,
                  name: 'Passed?',
                  decided: PipelineDecided.order,
                )
              : n,
      ],
    );
    expect(codes(undecided), contains('back_undecided@fix'));
    final forward = g.drawn(
      lines: [
        for (final l in g.lines) l == back ? l.copyWith(to: 'pack') : l,
      ],
    );
    expect(codes(forward), contains('back_not_back@fix'));
    final toEnd = g.drawn(
      lines: [
        for (final l in g.lines) l == back ? l.copyWith(to: 'end') : l,
      ],
    );
    expect(codes(toEnd), contains('back_to@fix'));
  });
}
