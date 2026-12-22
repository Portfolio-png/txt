'use strict';

// The floor's numbers for a pipeline version (doc 21, step 5): pieces waiting
// at each node, the time a piece spends there (first in, first out), scrap
// there, and how pieces and orders went each way. Every number below is
// counted by hand from the moves written beside it.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

const { trackVersion } = require('../modules/work_orders/tracking');

const H = 3600;
const T0 = Date.parse('2026-12-01T08:00:00.000Z');
const hour = (n) => new Date(T0 + n * H * 1000).toISOString();

const op = (key, name) => ({ key, kind: 'operation', name, uses: [] });
const line = (from, to, label = '') => ({ from, to, label });

/// Cut, split three ways, merged, checked on the floor (a fail is
/// refinished), packed: the owner's batch, as in the step 4 test.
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

const lotStages = ['cut', 'deburr', 'hold', 'rework', 'refinish', 'pack'].map((key, i) => ({
  seq: i + 1, node_key: key, status: 'waiting', started_at: null, completed_at: null,
}));

let moveId = 0;
const move = (kind, from, to, pieces, h, extra = {}) => ({
  id: ++moveId, kind, from_key: from, to_key: to, quantity_pcs: pieces, occurred_at: hour(h),
  cancels_id: null, way_key: null, ...extra,
});

const byNode = (tracking) => Object.fromEntries(tracking.nodes.map((one) => [one.nodeKey, one]));

test('a job kept as lots: waiting, time, scrap and ways, counted by hand', () => {
  moveId = 0;
  const moves = [
    move('entered', null, 'cut', 100, 0),
    move('finished', 'cut', 'batch', 60, 2),
    move('finished', 'cut', 'batch', 40, 5),
    move('split', 'batch', 'deburr', 70, 6, { way_key: 'deburr', action_id: 4 }),
    move('split', 'batch', 'hold', 30, 6, { way_key: 'hold', action_id: 4 }),
    move('scrapped', 'deburr', null, 5, 7),
    move('finished', 'deburr', 'check', 65, 9),
    move('finished', 'hold', 'check', 10, 8), // #8, a mistake …
    move('finished', 'check', 'hold', 10, 8.5, { cancels_id: 8 }), // … taken back
    move('finished', 'hold', 'check', 10, 10),
    move('decided', 'check', 'pack', 70, 11, { way_key: 'checked' }),
    move('decided', 'check', 'refinish', 5, 11, { way_key: 'refinish' }),
  ];
  const row = {
    id: 1, status: 'in_progress', target_qty: 100, completed_qty: 0, scrap_qty: 5,
    pipeline_lots: 1, pipeline_started_at: hour(0), pipeline_completed_at: null,
  };
  const t = trackVersion(batch(), [{ row, stages: lotStages, moves }], { now: T0 + 12 * H * 1000 });
  const at = byNode(t);

  // Cutting: 60 left after 2 h, 40 after 5 h → (60·2 + 40·5) / 100 = 3.2 h.
  assert.deepEqual(
    [at.cut.waiting, at.cut.left, at.cut.timedPieces, at.cut.averageS],
    [0, 100, 100, Math.round(3.2 * H)],
  );
  // The split: in 60 at 2 h and 40 at 5 h, all divided at 6 h: the first in
  // are the first out, (60·4 + 40·1) / 100 = 2.8 h.
  assert.equal(at.batch.averageS, Math.round(2.8 * H));
  // Deburring: 70 in at 6 h, 5 scrapped at 7 h, 65 on at 9 h.
  assert.deepEqual(
    [at.deburr.scrapped, at.deburr.left, at.deburr.averageS],
    [5, 65, Math.round(((5 * 1 + 65 * 3) / 70) * H)],
  );
  // Q. Hold: 30 in at 6 h; the 10 sent on at 8 h were taken back and count
  // for nothing; 10 went on at 10 h. 20 still wait, since 6 h.
  assert.deepEqual(
    [at.hold.waiting, at.hold.orders, at.hold.left, at.hold.averageS, at.hold.oldestS],
    [20, 1, 10, 4 * H, 6 * H],
  );
  // The check: 65 in at 9 h, 10 at 10 h; 70 pass and 5 fail at 11 h.
  assert.equal(at.check.averageS, Math.round(((65 * 2 + 5 * 1 + 5 * 1) / 75) * H));
  assert.deepEqual([at.pack.waiting, at.pack.oldestS], [70, 1 * H]);
  assert.deepEqual([at.refinish.waiting, at.refinish.oldestS], [5, 1 * H]);
  assert.equal(at.rework, undefined, 'no piece went to Rework');
  // Every piece is somewhere: 20 + 70 + 5 waiting, 5 scrapped.
  assert.equal(t.nodes.reduce((sum, one) => sum + one.waiting + one.scrapped, 0), 100);

  // The ways: by the line each move went down.
  const ways = Object.fromEntries(t.ways.map((one) => [`${one.from}>${one.to}`, [one.pieces, one.orders]]));
  assert.deepEqual(ways, {
    'batch>deburr': [70, 1],
    'batch>hold': [30, 1],
    'check>checked': [70, 1],
    'check>refinish': [5, 1],
  });
  assert.deepEqual([t.orders, t.open, t.pieces, t.made, t.scrapped, t.leadOrders], [1, 1, 100, 0, 5, 0]);
});

/// Cut, then milled or turned as the order says, then packed.
function chosen() {
  return {
    nodes: [
      { key: 'start', kind: 'start', name: 'Start' },
      op('cut', 'Cutting'),
      { key: 'how', kind: 'decision', name: 'How', decidedWhen: 'order' },
      op('mill', 'Milling'),
      op('turn', 'Turning'),
      { key: 'joined', kind: 'merge', name: '' },
      op('pack', 'Packing'),
      { key: 'end', kind: 'end', name: 'End product' },
    ],
    lines: [
      line('start', 'cut'),
      line('cut', 'how'),
      line('how', 'mill', 'Milling'),
      line('how', 'turn', 'Turning'),
      line('mill', 'joined'),
      line('turn', 'joined'),
      line('joined', 'pack'),
      line('pack', 'end'),
    ],
  };
}

test('jobs one stage at a time: the whole job is where it is, and each order its own way', () => {
  const stage = (key, status, from = null, to = null) => ({
    node_key: key, status, started_at: from == null ? null : hour(from), completed_at: to == null ? null : hour(to),
  });
  const job = (id, status, target, stages, extra = {}) => ({
    row: {
      id, status, target_qty: target, completed_qty: 0, scrap_qty: 0, pipeline_lots: 0,
      pipeline_started_at: null, pipeline_completed_at: null, ...extra,
    },
    stages,
    moves: [],
  });
  const jobs = [
    // Milled: cut 0–3 h, milled 3–4 h, packing since 4 h.
    job(1, 'in_progress', 10, [stage('cut', 'done', 0, 3), stage('mill', 'done', 3, 4), stage('pack', 'in_progress', 4)]),
    // Turned: cutting since 1 h.
    job(2, 'in_progress', 5, [stage('cut', 'in_progress', 1), stage('turn', 'waiting'), stage('pack', 'waiting')]),
    // Turned and finished: cut 0–2 h, turned 2–5 h, packed 5–10 h.
    job(3, 'done', 4, [stage('cut', 'done', 0, 2), stage('turn', 'done', 2, 5), stage('pack', 'done', 5, 10)], {
      completed_qty: 4, pipeline_started_at: hour(0), pipeline_completed_at: hour(10),
    }),
    // Cancelled while cutting: waits nowhere.
    job(4, 'cancelled', 7, [stage('cut', 'in_progress', 0), stage('mill', 'waiting'), stage('pack', 'waiting')]),
  ];
  const t = trackVersion(chosen(), jobs, { now: T0 + 6 * H * 1000 });
  const at = byNode(t);

  assert.deepEqual([at.cut.waiting, at.cut.orders, at.cut.oldestS], [5, 1, 5 * H]);
  // Cutting took 3 h for 10 pieces and 2 h for 4: (3·10 + 2·4) / 14.
  assert.deepEqual([at.cut.left, at.cut.averageS], [14, Math.round(((3 * 10 + 2 * 4) / 14) * H)]);
  assert.deepEqual([at.mill.left, at.mill.averageS], [10, 1 * H]);
  assert.deepEqual([at.turn.left, at.turn.averageS, at.turn.waiting], [4, 3 * H, 0]);
  assert.deepEqual([at.pack.waiting, at.pack.oldestS, at.pack.averageS], [10, 2 * H, 5 * H]);

  const ways = Object.fromEntries(t.ways.map((one) => [`${one.from}>${one.to}`, [one.pieces, one.orders]]));
  assert.deepEqual(ways, { 'how>mill': [17, 2], 'how>turn': [9, 2] });
  assert.deepEqual([t.orders, t.open, t.made, t.leadS, t.leadOrders], [4, 2, 4, 10 * H, 1]);
});

// -- over the wire -----------------------------------------------------------

async function boot() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-stage-tracking-'));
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

test('the server answers the same numbers for a job moved on the floor', async () => {
  const ctx = await boot();
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  try {
    let res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', { name: 'Batch' });
    ok(res, 201);
    const pipelineId = res.body.pipeline.id;
    ok(await ctx.call('PUT', `/api/process-stages/pipelines/${pipelineId}/draft`, batch()));
    res = await ctx.call('POST', `/api/process-stages/pipelines/${pipelineId}/publish`);
    ok(res);
    const versionId = res.body.graph.versionId;

    // Nothing taken on it yet.
    res = await ctx.call('GET', `/api/work-orders/pipeline-tracking?versionId=${versionId}`);
    ok(res);
    assert.deepEqual(
      [res.body.tracking.orders, res.body.tracking.nodes, res.body.tracking.ways],
      [0, [], []],
    );

    const cRes = await ctx.call('POST', '/api/clients', { name: 'Precision Auto' });
    const clientId = cRes.body.client?.id || cRes.body.id;
    res = await ctx.call('POST', '/api/work-orders/intake', {
      clientId, orderNo: 'T-1', parts: [{ partName: 'Bracket', quantity: 100, pipelineId, pipelineVersionId: versionId }],
    });
    ok(res);
    const id = res.body.workOrders[0].id;
    const came = Date.parse(res.body.workOrders[0].lots.moves.find((one) => one.kind === 'entered').occurredAt);
    const after = (h) => new Date(came + h * H * 1000).toISOString();
    const act = async (route, body) => ok(await ctx.call('POST', `/api/work-orders/${id}${route}`, body));

    await act('/lots/finish', { nodeKey: 'cut', pieces: 60, occurredAt: after(2) });
    await act('/lots/finish', { nodeKey: 'cut', pieces: 40, occurredAt: after(5) });
    await act('/lots/divide', { nodeKey: 'batch', ways: [70, 30, 0], occurredAt: after(6) });
    await act('/lots/scrap', { nodeKey: 'deburr', pieces: 5, occurredAt: after(7) });
    await act('/lots/finish', { nodeKey: 'deburr', pieces: 65, occurredAt: after(9) });

    res = await ctx.call('GET', `/api/work-orders/pipeline-tracking?versionId=${versionId}`);
    ok(res);
    const t = res.body.tracking;
    const at = byNode(t);
    assert.deepEqual([at.cut.left, at.cut.averageS], [100, Math.round(3.2 * H)]);
    assert.equal(at.batch.averageS, Math.round(2.8 * H));
    assert.deepEqual([at.deburr.scrapped, at.deburr.left], [5, 65]);
    assert.deepEqual([at.hold.waiting, at.hold.orders, at.check.waiting], [30, 1, 65]);
    assert.deepEqual(
      Object.fromEntries(t.ways.map((one) => [`${one.from}>${one.to}`, one.pieces])),
      { 'batch>deburr': 70, 'batch>hold': 30 },
    );
    assert.deepEqual([t.orders, t.open, t.pieces, t.scrapped], [1, 1, 100, 5]);

    // A version that is no published one.
    res = await ctx.call('GET', '/api/work-orders/pipeline-tracking?versionId=99999');
    ok(res, 404);
    assert.equal(res.body.code, 'version_not_found');
  } finally {
    await ctx.close();
  }
});
