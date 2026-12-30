'use strict';

// The floor keeps lots (doc 21, step 4). A job on a pipeline that splits or
// decides on the floor has its pieces at several nodes at once: kept as moves,
// pieces at a node being what came in less what went out. A split divides
// every piece waiting there, or is refused; pieces pass through a merge as
// they arrive; the End holds the made pieces. Machines take each stage's
// pieces on their own, and pieces they make move on.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

const graphs = require('../modules/process_routes/graphs');
const { jobGraph, lotsDto } = require('../modules/work_orders/lots');

const op = (key, name) => ({ key, kind: 'operation', name, uses: [] });
const line = (from, to, label = '') => ({ from, to, label });

/// The owner's batch (2026-12-19): cut, split three ways, merged, checked on
/// the floor (a fail is refinished), packed.
function batch() {
  return {
    nodes: [
      { key: 'start', kind: 'start', name: 'Start' },
      op('cut', 'Cutting'),
      { key: 'batch', kind: 'split', name: 'Batch split' },
      op('deburr', 'Deburring'),
      op('hold', 'Q. Hold'),
      op('rework', 'Rework'),
      { key: 'merged', kind: 'merge', name: '' },
      { key: 'check', kind: 'decision', name: 'Check', decidedWhen: 'floor' },
      op('refinish', 'Refinishing'),
      { key: 'checked', kind: 'merge', name: '' },
      op('pack', 'Packing'),
      { key: 'end', kind: 'end', name: 'End product' },
    ],
    lines: [
      line('start', 'cut'),
      line('cut', 'batch'),
      line('batch', 'deburr', 'Main'),
      line('batch', 'hold', 'Hold'),
      line('batch', 'rework', 'Rework'),
      line('deburr', 'merged'),
      line('hold', 'merged'),
      line('rework', 'merged'),
      line('merged', 'check'),
      line('check', 'checked', 'Pass'),
      line('check', 'refinish', 'Fail'),
      line('refinish', 'checked'),
      line('checked', 'pack'),
      line('pack', 'end'),
    ],
  };
}

const withStages = (drawn) => ({
  nodes: drawn.nodes.map((node, i) => ({ ...node, stageId: graphs.namesStage(node) ? i + 1 : null })),
  lines: drawn.lines,
});

test('a job on a split gets every stage its pieces may go to, each way whole, in the order drawn', () => {
  const drawn = withStages(batch());
  assert.deepEqual(graphs.check(drawn), []);
  assert.equal(graphs.hasLots(drawn), true);
  assert.equal(graphs.takesOrders(drawn), true);
  assert.deepEqual(graphs.orderPath(drawn), { refused: 'floor' }, 'one stage at a time cannot say it');
  assert.deepEqual(
    graphs.lotPath(drawn).stages.map((stage) => [stage.seq, stage.name, stage.nodeKey]),
    [
      [1, 'Cutting', 'cut'],
      [2, 'Deburring', 'deburr'],
      [3, 'Q. Hold', 'hold'],
      [4, 'Rework', 'rework'],
      [5, 'Refinishing', 'refinish'],
      [6, 'Packing', 'pack'],
    ],
  );

  // Where pieces come to rest: a merge and a stage left out are passed.
  const job = jobGraph(drawn, [
    { node_key: 'cut', status: 'waiting' },
    { node_key: 'refinish', status: 'skipped' },
  ]);
  assert.equal(job.entry, 'cut');
  assert.equal(job.restingFrom('merged'), 'check');
  assert.equal(job.restingFrom('refinish'), 'pack');
  assert.equal(job.restingFrom('end'), 'end');

  // Pieces at a node are what came in less what went out; a move taken
  // back stands no more.
  const moves = [
    { id: 1, kind: 'entered', from_key: null, to_key: 'cut', quantity_pcs: 10 },
    { id: 2, kind: 'finished', from_key: 'cut', to_key: 'batch', quantity_pcs: 10 },
    { id: 3, kind: 'split', from_key: 'batch', to_key: 'deburr', quantity_pcs: 7, action_id: 3 },
    { id: 4, kind: 'split', from_key: 'batch', to_key: 'hold', quantity_pcs: 3, action_id: 3 },
    { id: 5, kind: 'scrapped', from_key: 'hold', to_key: null, quantity_pcs: 1 },
    { id: 6, kind: 'scrapped', from_key: null, to_key: 'hold', quantity_pcs: 1, cancels_id: 5 },
    { id: 7, kind: 'scrapped', from_key: 'deburr', to_key: null, quantity_pcs: 2 },
  ];
  const dto = lotsDto(moves, [{ node_key: 'deburr', quantity_pcs: 4, completed_qty: 1, scrap_qty: 0 }]);
  assert.equal(dto.entered, 10);
  assert.deepEqual(dto.places, [
    { nodeKey: 'deburr', pass: 0, pieces: 5, onMachines: 3 },
    { nodeKey: 'hold', pass: 0, pieces: 3, onMachines: 0 },
  ]);
  assert.deepEqual(dto.scrapped, [{ nodeKey: 'deburr', pass: 0, pieces: 2 }]);
  assert.deepEqual(dto.moves.find((one) => one.id === 5).standing, 0);
  assert.deepEqual(dto.moves.find((one) => one.id === 4).actionId, 3);
});

// -- over the wire -----------------------------------------------------------

async function boot() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-stage-lots-'));
  process.env.DB_PATH = path.join(dir, 'paper.db');
  process.env.WORKSPACE_MODE = 'cnc';
  // Straight pipelines go one stage at a time here, as this file tests.
  process.env.PAPER_STAGE_AT_A_TIME = '1';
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

test('10,000 pieces are cut, split 6,000 / 3,000 / 1,000, merged, checked on the floor and finished', async () => {
  const ctx = await boot();
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  const refused = (res, code, status = 409) => {
    assert.equal(res.status, status, JSON.stringify(res.body));
    assert.equal(res.body.code, code, JSON.stringify(res.body));
  };
  try {
    let res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', { name: 'Batch' });
    ok(res, 201);
    const pipelineId = res.body.pipeline.id;
    ok(await ctx.call('PUT', `/api/process-stages/pipelines/${pipelineId}/draft`, batch()));
    res = await ctx.call('POST', `/api/process-stages/pipelines/${pipelineId}/publish`);
    ok(res);
    const versionId = res.body.graph.versionId;
    const listed = (await ctx.call('GET', '/api/process-stages/pipelines')).body.pipelines.find((one) => one.id === pipelineId);
    assert.deepEqual([listed.forOrders, listed.lots], [true, true]);

    const vmc = Number((await ctx.call('POST', '/api/machines', { name: 'VMC 1', assetId: 'VMC 1', status: 'active' })).body.machine?.id);
    const hmc = Number((await ctx.call('POST', '/api/machines', { name: 'HMC 2', assetId: 'HMC 2', status: 'active' })).body.machine?.id);
    const cRes = await ctx.call('POST', '/api/clients', { name: 'Precision Auto' });
    const clientId = cRes.body.client?.id || cRes.body.id;
    res = await ctx.call('POST', '/api/work-orders/intake', {
      clientId, orderNo: 'B-1', parts: [{ partName: 'Bracket', quantity: 10000, pipelineId, pipelineVersionId: versionId }],
    });
    ok(res);
    let job = res.body.workOrders[0];
    const id = job.id;
    const places = () => Object.fromEntries(job.lots.places.map((one) => [one.nodeKey, one.pieces]));
    const act = async (method, route, body, status = 200) => {
      const out = await ctx.call(method, `/api/work-orders/${id}${route}`, body);
      ok(out, status);
      job = out.body.workOrder;
      return out;
    };

    // In at the Start, waiting at Cutting; every stage it may go to.
    assert.equal(job.lots.entered, 10000);
    assert.deepEqual(places(), { cut: 10000 });
    assert.deepEqual(
      job.stages.map((one) => [one.name, one.nodeKey, one.status]),
      [
        ['Cutting', 'cut', 'in_progress'],
        ['Deburring', 'deburr', 'waiting'],
        ['Q. Hold', 'hold', 'waiting'],
        ['Rework', 'rework', 'waiting'],
        ['Refinishing', 'refinish', 'waiting'],
        ['Packing', 'pack', 'waiting'],
      ],
    );
    // One stage at a time is not how it moves.
    refused(await ctx.call('PUT', `/api/work-orders/${id}/stage`, { seq: 2 }), 'job_moves_by_pieces');

    // Hand out per stage: 4,000 to VMC 1 at Cutting; only 6,000 are left.
    refused(await ctx.call('PUT', `/api/work-orders/${id}/machines/${vmc}`, { quantity: 10 }), 'node_required', 400);
    await act('PUT', `/machines/${vmc}`, { quantity: 4000, nodeKey: 'cut' });
    assert.deepEqual(job.machines.map((one) => [one.machineName, one.quantity, one.nodeKey]), [['VMC 1', 4000, 'cut']]);
    res = await ctx.call('PUT', `/api/work-orders/${id}/machines/${hmc}`, { quantity: 7000, nodeKey: 'cut' });
    refused(res, 'not_enough_left');
    assert.match(res.body.error, /Only 6000 pieces of Bracket are waiting at Cutting/);
    refused(await ctx.call('PUT', `/api/work-orders/${id}/machines/${hmc}`, { quantity: 5, nodeKey: 'deburr' }), 'not_enough_left');
    // What VMC 1 makes moves on to the split.
    await act('PATCH', '/progress', { machineId: vmc, completedDelta: 4000 });
    assert.deepEqual(places(), { cut: 6000, batch: 4000 });
    assert.equal(job.machines[0].status, 'done');
    assert.equal(job.status, 'in_progress');
    // The rest are finished at Cutting by hand; no more are there.
    await act('POST', '/lots/finish', { nodeKey: 'cut', pieces: 6000 });
    refused(await ctx.call('POST', `/api/work-orders/${id}/lots/finish`, { nodeKey: 'cut', pieces: 1 }), 'not_enough_here');
    assert.deepEqual(places(), { batch: 10000 });
    assert.equal(job.stages[0].status, 'done');

    // A split that does not add up is refused; every piece is divided at once.
    res = await ctx.call('POST', `/api/work-orders/${id}/lots/divide`, { nodeKey: 'batch', ways: [6000, 3000, 999] });
    refused(res, 'ways_do_not_add_up');
    assert.match(res.body.error, /add up to 9999, but 10000 pieces are waiting at Batch split/);
    refused(await ctx.call('POST', `/api/work-orders/${id}/lots/divide`, { nodeKey: 'batch', ways: [6000, 4000] }), 'ways_invalid', 400);
    await act('POST', '/lots/divide', { nodeKey: 'batch', ways: [6000, 3000, 1000] });
    assert.deepEqual(places(), { deburr: 6000, hold: 3000, rework: 1000 });

    // Through the merge as they arrive, to wait at the check.
    await act('POST', '/lots/finish', { nodeKey: 'deburr', pieces: 6000 });
    assert.deepEqual(places(), { hold: 3000, rework: 1000, check: 6000 });
    // Scrap from any stage.
    await act('POST', '/lots/scrap', { nodeKey: 'rework', pieces: 10 });
    assert.equal(job.scrapQty, 10);
    await act('POST', '/lots/finish', { nodeKey: 'hold', pieces: 3000 });
    await act('POST', '/lots/finish', { nodeKey: 'rework', pieces: 990 });
    assert.deepEqual(places(), { check: 9990 });

    // Decided on the floor: 9,900 pass, 90 fail; taken back once, then again.
    await act('POST', '/lots/divide', { nodeKey: 'check', ways: [9900, 90] });
    assert.deepEqual(places(), { pack: 9900, refinish: 90 });
    const decided = job.lots.moves.find((one) => one.kind === 'decided');
    await act('DELETE', `/moves/${decided.id}`);
    assert.deepEqual(places(), { check: 9990 });
    refused(await ctx.call('DELETE', `/api/work-orders/${id}/moves/${decided.id}`), 'already_taken_back');
    await act('POST', '/lots/divide', { nodeKey: 'check', ways: [9900, 90] });
    await act('POST', '/lots/finish', { nodeKey: 'refinish', pieces: 90 });
    assert.deepEqual(places(), { pack: 9990 });
    // A move whose pieces went on is not taken back.
    const cut = job.lots.moves.find((one) => one.kind === 'finished' && one.from === 'cut' && one.machineId === vmc);
    refused(await ctx.call('DELETE', `/api/work-orders/${id}/moves/${cut.id}`), 'pieces_moved_on');

    // Packing on HMC 2: the made pieces reach the End.
    await act('PUT', `/machines/${hmc}`, { quantity: 9990, nodeKey: 'pack' });
    await act('PATCH', '/progress', { machineId: hmc, completedDelta: 9000 });
    assert.equal(job.completedQty, 9000);
    // A count lowered takes the latest pieces back off the End.
    await act('PATCH', '/progress', { machineId: hmc, completedDelta: -10 });
    assert.equal(job.completedQty, 8990);
    assert.deepEqual(places(), { pack: 1000, end: 8990 });
    await act('PATCH', '/progress', { machineId: hmc, completedQty: 9990 });
    assert.deepEqual(places(), { end: 9990 });
    assert.deepEqual([job.completedQty, job.scrapQty, job.status], [9990, 10, 'done']);
    assert.ok(job.stages.every((one) => one.status === 'done'), JSON.stringify(job.stages));
    assert.deepEqual(job.machines.map((one) => one.machineName), ['VMC 1', 'HMC 2']);
    assert.equal(job.machineName, 'VMC 1, HMC 2');

    // Every move is kept: taken back, never deleted.
    const full = (await ctx.call('GET', `/api/work-orders/${id}`)).body.workOrder;
    assert.ok(full.lots.moves.some((one) => one.cancelsId === decided.id));
    assert.ok(full.logs.some((one) => one.eventType === 'lot_split'));
    assert.ok(full.logs.some((one) => one.eventType === 'lot_decided'));
    assert.ok(full.logs.some((one) => one.eventType === 'pieces_scrapped'));
    // The list carries the same lots.
    const inList = (await ctx.call('GET', '/api/work-orders')).body.workOrders.find((one) => one.id === id);
    assert.deepEqual(inList.lots.places, full.lots.places);
  } finally {
    await ctx.close();
  }
});

test('a job kept as lots changes its pipeline only while its pieces wait where they came in', async () => {
  const ctx = await boot();
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  try {
    // Read once first: with none there, Standard is made the one orders use.
    const standard = (await ctx.call('GET', '/api/process-stages/pipelines')).body.pipelines.find((one) => one.isDefault);
    let res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', { name: 'Batch' });
    const pipelineId = res.body.pipeline.id;
    ok(await ctx.call('PUT', `/api/process-stages/pipelines/${pipelineId}/draft`, batch()));
    ok(await ctx.call('POST', `/api/process-stages/pipelines/${pipelineId}/publish`));
    const cRes = await ctx.call('POST', '/api/clients', { name: 'Precision Auto' });
    const clientId = cRes.body.client?.id || cRes.body.id;
    res = await ctx.call('POST', '/api/work-orders/intake', {
      clientId, orderNo: 'B-2', parts: [{ partName: 'Plate', quantity: 50, pipelineId }],
    });
    ok(res);
    const id = res.body.workOrders[0].id;

    // To Standard: the pieces go back, and the job goes one stage at a time.
    res = await ctx.call('PUT', `/api/work-orders/${id}/pipeline`, { pipelineId: standard.id });
    ok(res);
    assert.equal(res.body.workOrder.lots, null);
    assert.equal(res.body.workOrder.stages.find((one) => one.status === 'in_progress')?.seq, 1);
    // And back: in again at Cutting.
    res = await ctx.call('PUT', `/api/work-orders/${id}/pipeline`, { pipelineId });
    ok(res);
    assert.deepEqual(res.body.workOrder.lots.places, [{ nodeKey: 'cut', pass: 0, pieces: 50, onMachines: 0 }]);
    assert.equal(res.body.workOrder.lots.entered, 50);
    // Once a piece has moved, it stays.
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/finish`, { nodeKey: 'cut', pieces: 5 }));
    res = await ctx.call('PUT', `/api/work-orders/${id}/pipeline`, { pipelineId: standard.id });
    ok(res, 409);
    assert.equal(res.body.code, 'pipeline_under_way');
    res = await ctx.call('GET', `/api/work-orders/${id}`);
    assert.deepEqual(res.body.workOrder.lots.places.map((one) => [one.nodeKey, one.pieces]), [['cut', 45], ['batch', 5]]);
  } finally {
    await ctx.close();
  }
});
