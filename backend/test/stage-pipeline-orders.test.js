'use strict';

// Orders go through a pipeline's published version (doc 21, step 3). At each
// decision made when the order is taken the order chooses a way, which may be
// several stages long and may hold a decision of its own; the job keeps the
// version and the node of each stage, so a version published later changes
// nothing it goes through.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

const graphs = require('../modules/process_routes/graphs');

const op = (key, name) => ({ key, kind: 'operation', name, uses: [] });
const line = (from, to, label = '') => ({ from, to, label });

/// Cutting, then a finish chosen with the order: anodised and sealed, or
/// painted (powder or wet, chosen too), then packed.
function finishes() {
  return {
    nodes: [
      { key: 'start', kind: 'start', name: 'Start' },
      op('cut', 'Cutting'),
      { key: 'finish', kind: 'decision', name: 'Finish', decidedWhen: 'order' },
      op('anod', 'Anodising'),
      op('seal', 'Sealing'),
      op('paint', 'Painting'),
      { key: 'coat', kind: 'decision', name: 'Coat', decidedWhen: 'order' },
      op('powder', 'Powder coat'),
      op('wet', 'Wet paint'),
      { key: 'coated', kind: 'merge', name: '' },
      { key: 'done', kind: 'merge', name: '' },
      op('pack', 'Packing'),
      { key: 'end', kind: 'end', name: 'End product' },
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
  };
}

/// [drawn] with a stage id for each node that names a stage: its place in
/// the drawing, from 1.
function withStages(drawn) {
  return {
    nodes: drawn.nodes.map((node, i) => ({ ...node, stageId: graphs.namesStage(node) ? i + 1 : null })),
    lines: drawn.lines,
  };
}

const idOf = (drawn, key) => drawn.nodes.find((node) => node.key === key).stageId;
const said = (walked) => walked.stages.map((stage) => [stage.name, stage.groupName, stage.nodeKey]);

test('an order walks the ways chosen at each decision, the first when none is chosen', () => {
  const drawn = withStages(finishes());
  assert.deepEqual(graphs.check(drawn), []);
  assert.equal(graphs.takesOrders(drawn), true);

  assert.deepEqual(said(graphs.orderPath(drawn)), [
    ['Cutting', '', 'cut'],
    ['Anodising', 'Finish', 'anod'],
    ['Sealing', 'Finish', 'seal'],
    ['Packing', '', 'pack'],
  ]);
  const painted = new Map([[idOf(drawn, 'finish'), idOf(drawn, 'paint')]]);
  assert.deepEqual(said(graphs.orderPath(drawn, painted)), [
    ['Cutting', '', 'cut'],
    ['Painting', 'Finish', 'paint'],
    ['Powder coat', 'Coat', 'powder'],
    ['Packing', '', 'pack'],
  ]);
  painted.set(idOf(drawn, 'coat'), idOf(drawn, 'wet'));
  assert.deepEqual(
    graphs.orderPath(drawn, painted).stages.map((stage) => [stage.seq, stage.name]),
    [[1, 'Cutting'], [2, 'Painting'], [3, 'Wet paint'], [4, 'Packing']],
  );
  // A coat chosen while anodising is taken is not walked, and not refused.
  const anodised = new Map([[idOf(drawn, 'coat'), idOf(drawn, 'wet')]]);
  assert.deepEqual(graphs.orderPath(drawn, anodised).stages.map((stage) => stage.name), ['Cutting', 'Anodising', 'Sealing', 'Packing']);

  // A way that is not one of that decision's.
  assert.deepEqual(graphs.orderPath(drawn, new Map([[idOf(drawn, 'finish'), idOf(drawn, 'wet')]])), { refused: 'choice' });
  assert.deepEqual(graphs.orderPath(drawn, new Map([[999, idOf(drawn, 'paint')]])), { refused: 'choice' });

  // Decided on the floor, or split: one way at a time cannot say it, but the
  // floor keeps its pieces as lots (P4), so orders take it.
  const floor = withStages(finishes());
  floor.nodes.find((node) => node.key === 'coat').decidedWhen = 'floor';
  assert.equal(graphs.takesOrders(floor), true);
  assert.deepEqual(
    graphs.orderPath(floor).stages.map((stage) => stage.name),
    ['Cutting', 'Anodising', 'Sealing', 'Packing'],
    'the first ways do not pass the coat',
  );
  assert.deepEqual(graphs.orderPath(floor, new Map([[idOf(drawn, 'finish'), idOf(drawn, 'paint')]])), { refused: 'floor' });
  // The coat is no longer chosen with the order.
  assert.deepEqual(graphs.orderPath(floor, painted), { refused: 'choice' });
  const split = withStages(finishes());
  split.nodes.find((node) => node.key === 'finish').kind = 'split';
  split.nodes.find((node) => node.key === 'finish').decidedWhen = null;
  assert.equal(graphs.takesOrders(split), true);
});

test('each way of a decision made with the order starts with a stage, as the order chooses it by that stage', () => {
  const drawn = finishes();
  // Wet paint taken off: the coat's second way goes straight on.
  drawn.nodes = drawn.nodes.filter((node) => node.key !== 'wet');
  drawn.lines = drawn.lines.filter((one) => one.to !== 'wet' && one.from !== 'wet');
  drawn.lines.push(line('coat', 'coated', 'None'));
  assert.deepEqual(
    graphs.check(withStages(drawn)).map((problem) => [problem.code, problem.node, problem.message]),
    [['decision_way_stage', 'coat', 'Each way out of Coat starts with a stage: an order chooses the way by it.']],
  );
  // On the floor a way may go straight on.
  drawn.nodes.find((node) => node.key === 'coat').decidedWhen = 'floor';
  assert.deepEqual(graphs.check(withStages(drawn)), []);
});

// -- over the wire -----------------------------------------------------------

async function boot() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-stage-orders-'));
  process.env.DB_PATH = path.join(dir, 'paper.db');
  process.env.WORKSPACE_MODE = 'cnc';
  process.env.PAPER_UPLOAD_DIR = path.join(dir, 'uploads');
  process.env.PAPER_S3_BUCKET_NAME = '';
  process.env.S3_BUCKET = '';
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'owner@paper.test';
  process.env.PAPER_SUPER_ADMIN_PASSWORD = 'OwnerPass1234';
  delete require.cache[require.resolve('../server.js')];
  const backend = require('../server.js');
  await backend.resetAndSeedDemoData('scenario_a');
  const server = http.createServer(backend.app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const baseUrl = `http://127.0.0.1:${server.address().port}`;
  const login = await fetch(`${baseUrl}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: 'owner@paper.test', password: 'OwnerPass1234' }),
  }).then((res) => res.json());
  assert.ok(login.token, 'expected a login token');
  const call = async (method, route, body) => {
    const res = await fetch(`${baseUrl}${route}`, {
      method,
      headers: { Authorization: `Bearer ${login.token}`, 'Content-Type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    const text = await res.text();
    let json = null;
    try {
      json = JSON.parse(text);
    } catch (_) {}
    return { status: res.status, body: json, text };
  };
  const close = async () => {
    await new Promise((resolve) => server.close(resolve));
    await backend.closeDb();
    fs.rmSync(dir, { recursive: true, force: true });
  };
  return { call, close };
}

test('an order is taken on the published version with its ways, and keeps that version when the next is published', async () => {
  const ctx = await boot();
  const at = (id, rest = '') => `/api/process-stages/pipelines/${id}${rest}`;
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  try {
    // Read once first: with none there, Standard is made the one orders use.
    const standard = (await ctx.call('GET', '/api/process-stages/pipelines')).body.pipelines.find((one) => one.isDefault);
    assert.deepEqual([standard.shape, standard.forOrders], ['list', true]);
    assert.equal(standard.nodes, undefined, 'a list says itself by its stages');

    let res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', { name: 'Finishes' });
    ok(res, 201);
    const id = res.body.pipeline.id;
    res = await ctx.call('PUT', at(id, '/draft'), finishes());
    ok(res);
    assert.deepEqual(res.body.graph.problems, []);
    res = await ctx.call('POST', at(id, '/publish'));
    ok(res);
    const v1 = res.body.graph;
    const stage = (key) => v1.nodes.find((node) => node.key === key).stageId;

    // Listed as one New Order can take, with its drawing.
    const listed = (await ctx.call('GET', '/api/process-stages/pipelines')).body.pipelines.find((one) => one.id === id);
    assert.deepEqual([listed.shape, listed.forOrders, listed.version, listed.versionId], ['graph', true, 1, v1.versionId]);
    assert.equal(listed.nodes.length, v1.nodes.length);
    assert.equal(listed.lines.length, v1.lines.length);

    const cRes = await ctx.call('POST', '/api/clients', { name: 'Precision Auto' });
    const clientId = cRes.body.client?.id || cRes.body.id;
    const take = (orderNo, part) =>
      ctx.call('POST', '/api/work-orders/intake', { clientId, orderNo, parts: [{ partName: orderNo, quantity: 4, ...part }] });

    // Painted, wet: the ways chosen, each stage with its node.
    res = await take('F-1', {
      pipelineId: id,
      pipelineVersionId: v1.versionId,
      stageChoices: [
        { groupStageId: stage('finish'), stageId: stage('paint') },
        { groupStageId: stage('coat'), stageId: stage('wet') },
      ],
    });
    ok(res);
    const painted = res.body.workOrders[0];
    assert.deepEqual([painted.pipelineId, painted.pipelineVersion, painted.pipelineVersionId], [id, 1, v1.versionId]);
    assert.deepEqual(
      painted.stages.map((one) => [one.seq, one.name, one.groupName, one.nodeKey]),
      [[1, 'Cutting', '', 'cut'], [2, 'Painting', 'Finish', 'paint'], [3, 'Wet paint', 'Coat', 'wet'], [4, 'Packing', '', 'pack']],
    );
    // Nothing chosen: the first ways.
    res = await take('F-2', { pipelineId: id });
    ok(res);
    assert.deepEqual(res.body.workOrders[0].stages.map((one) => one.name), ['Cutting', 'Anodising', 'Sealing', 'Packing']);
    // A way that is not that decision's.
    res = await take('F-3', { pipelineId: id, stageChoices: [{ groupStageId: stage('finish'), stageId: stage('wet') }] });
    ok(res, 400);
    assert.equal(res.body.code, 'stage_choice_invalid');
    // It can be the one new orders use.
    ok(await ctx.call('PUT', at(id, '/default')));

    // Version 2 takes Sealing out.
    res = await ctx.call('POST', at(id, '/draft'));
    ok(res);
    const next = finishes();
    next.nodes = next.nodes.filter((node) => node.key !== 'seal');
    next.lines = next.lines.filter((one) => one.to !== 'seal' && one.from !== 'seal');
    next.lines.push(line('anod', 'done'));
    ok(await ctx.call('PUT', at(id, '/draft'), next));
    res = await ctx.call('POST', at(id, '/publish'));
    ok(res);
    const v2 = res.body.graph;
    assert.equal(v2.version, 2);

    // The order taken on version 1 goes through version 1, still drawn so.
    const kept = (await ctx.call('GET', `/api/work-orders/${painted.id}`)).body.workOrder;
    assert.deepEqual([kept.pipelineVersion, kept.pipelineVersionId], [1, v1.versionId]);
    assert.deepEqual(kept.stages.map((one) => one.nodeKey), ['cut', 'paint', 'wet', 'pack']);
    res = await ctx.call('GET', at(id, '/graph?version=1'));
    ok(res);
    assert.equal(res.body.graph.status, 'retired');
    assert.ok(kept.stages.every((one) => res.body.graph.nodes.some((node) => node.key === one.nodeKey)));

    // An order written while version 1 was the one is told it changed.
    res = await take('F-4', { pipelineId: id, pipelineVersionId: v1.versionId });
    ok(res, 409);
    assert.equal(res.body.code, 'pipeline_changed');
    assert.match(res.body.error, /published again \(v2\)/);
    res = await take('F-5', { pipelineId: id, pipelineVersionId: v2.versionId });
    ok(res);
    assert.deepEqual(
      [res.body.workOrders[0].pipelineVersion, res.body.workOrders[0].stages.map((one) => one.name)],
      [2, ['Cutting', 'Anodising', 'Packing']],
    );
    // An earlier order's way is taken as that order has it, version and all.
    res = await take('F-6', { pipelineFromWorkOrderId: painted.id });
    ok(res);
    assert.deepEqual(
      [res.body.workOrders[0].pipelineVersion, res.body.workOrders[0].stages.map((one) => one.nodeKey)],
      [1, ['cut', 'paint', 'wet', 'pack']],
    );

    // The default may decide on the floor: its orders keep lots (P4).
    res = await ctx.call('POST', at(id, '/draft'));
    ok(res);
    const floor = finishes();
    floor.nodes.find((node) => node.key === 'coat').decidedWhen = 'floor';
    ok(await ctx.call('PUT', at(id, '/draft'), floor));
    res = await ctx.call('POST', at(id, '/publish'));
    ok(res);
  } finally {
    await ctx.close();
  }
});
