'use strict';

// Rework loops (doc 22 S2; owner, 2026-12-22: "if it fails, rework and
// inspect again, up to 2 times"). A way back is drawn from a stage, or from
// a decision made on the floor, to an earlier stage, with the most times the
// same pieces may take it. On the floor the pieces sent back are on their
// next pass and kept apart from the first go; a send-back past the most is
// refused. The pipeline as drawn does not change.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

const graphs = require('../modules/process_routes/graphs');

/// Machine, inspect, decide on the floor; what fails is reworked and goes
/// back to Inspect, at most twice.
function inspected(mostTimes = 2) {
  const step = (key, name) => ({ key, kind: 'operation', name, uses: [] });
  return {
    nodes: [
      { key: 'start', kind: 'start', name: 'Start' },
      step('s2', 'Machine the parts'),
      step('s3', 'Inspect'),
      { key: 'ok', kind: 'decision', name: 'Passed?', decidedWhen: 'floor' },
      step('s5', 'Pack and ship'),
      step('r', 'Rework'),
      { key: 'end', kind: 'end', name: 'End' },
    ],
    lines: [
      { from: 'start', to: 's2' },
      { from: 's2', to: 's3' },
      { from: 's3', to: 'ok' },
      { from: 'ok', to: 's5', label: 'passes' },
      { from: 'ok', to: 'r', label: 'it fails' },
      { from: 'r', to: 's3', back: true, mostTimes },
      { from: 's5', to: 'end' },
    ],
  };
}

const codes = (drawn) => {
  const parsed = graphs.parse(drawn);
  assert.equal(parsed.ok, true, JSON.stringify(parsed));
  return graphs.check(parsed).map((one) => one.code);
};

test('a way back is drawn to an earlier stage, after a decision made on the floor', () => {
  assert.deepEqual(codes(inspected()), [], 'the rework loop is a pipeline');
  const parsed = graphs.parse(inspected());
  assert.deepEqual(parsed.lines.find((line) => line.back), { from: 'r', to: 's3', label: '', back: true, mostTimes: 2 });
  // The order goes through every stage once; the way back adds none.
  const path_ = graphs.lotPath(parsed);
  assert.deepEqual(path_.stages.map((one) => one.nodeKey).sort(), ['r', 's2', 's3', 's5']);
  assert.equal(graphs.takesOrders(parsed), true);

  const changed = (change) => {
    const drawn = inspected();
    change(drawn);
    return drawn;
  };
  // How many times: 1 to 9, and only on a way back.
  assert.equal(graphs.parse(inspected(0)).code, 'line_times_invalid');
  assert.equal(graphs.parse(inspected(10)).code, 'line_times_invalid');
  assert.equal(graphs.parse(changed((d) => { delete d.lines[5].mostTimes; })).code, 'line_times_invalid');
  assert.equal(graphs.parse(changed((d) => { d.lines[1].mostTimes = 2; })).code, 'line_times_forward');
  // Drawn as a plain line it goes round, which pieces never do.
  assert.ok(codes(changed((d) => { d.lines[5].back = false; d.lines[5].mostTimes = null; })).includes('pipeline_loop'));
  // Back to a decision, not a stage.
  assert.ok(codes(changed((d) => { d.lines[5].to = 'ok'; })).includes('back_to'));
  // Forward is not back.
  assert.ok(codes(changed((d) => { d.lines[5].to = 's5'; })).includes('back_not_back'));
  // Back from Inspect itself would send every piece back: nobody decided.
  const always = changed((d) => {
    d.lines.splice(2, 1, { from: 's3', to: 's2', back: true, mostTimes: 1 });
  });
  assert.ok(codes(always).includes('back_undecided'));
});

test('pieces that fail go back to Inspect on their next pass, at most twice', async () => {
  const ctx = await boot();
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  const refused = (res, code, status = 409) => {
    assert.equal(res.status, status, JSON.stringify(res.body));
    assert.equal(res.body.code, code, JSON.stringify(res.body));
  };
  try {
    let res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', { name: 'Inspected', ...inspected() });
    ok(res, 201);
    assert.deepEqual(res.body.graph.problems, []);
    assert.deepEqual(res.body.graph.lines.find((line) => line.back), { from: 'r', to: 's3', label: '', back: true, mostTimes: 2 });
    const pipelineId = res.body.pipeline.id;
    res = await ctx.call('POST', `/api/process-stages/pipelines/${pipelineId}/publish`, { expectedRevision: res.body.graph.revision });
    ok(res);
    const versionId = res.body.graph.versionId;
    // The next draft keeps the way back.
    res = await ctx.call('POST', `/api/process-stages/pipelines/${pipelineId}/draft`);
    ok(res);
    assert.deepEqual(res.body.graph.lines.find((line) => line.back), { from: 'r', to: 's3', label: '', back: true, mostTimes: 2 });

    const vmc = Number((await ctx.call('POST', '/api/machines', { name: 'CMM 1', assetId: 'CMM 1', status: 'active' })).body.machine?.id);
    const cRes = await ctx.call('POST', '/api/clients', { name: 'Precision Auto' });
    const clientId = cRes.body.client?.id || cRes.body.id;
    res = await ctx.call('POST', '/api/work-orders/intake', {
      clientId, orderNo: 'R-1', parts: [{ partName: 'Bracket', quantity: 50, pipelineId, pipelineVersionId: versionId }],
    });
    ok(res);
    let job = res.body.workOrders[0];
    const id = job.id;
    const places = () => Object.fromEntries(
      job.lots.places.map((one) => [one.pass ? `${one.nodeKey}@${one.pass}` : one.nodeKey, one.pieces]),
    );
    const act = async (method, route, body) => {
      const out = await ctx.call(method, `/api/work-orders/${id}${route}`, body);
      ok(out);
      job = out.body.workOrder;
      return out;
    };

    await act('POST', '/lots/finish', { nodeKey: 's2', pieces: 50 });
    await act('POST', '/lots/finish', { nodeKey: 's3', pieces: 50 });
    await act('POST', '/lots/divide', { nodeKey: 'ok', ways: [40, 10] });
    assert.deepEqual(places(), { s5: 40, r: 10 });

    // Reworked: back to Inspect on pass 1, apart from the first go.
    await act('POST', '/lots/finish', { nodeKey: 'r', pieces: 10 });
    assert.deepEqual(places(), { s5: 40, 's3@1': 10 });
    assert.deepEqual(job.lots.places.find((one) => one.pass === 1), { nodeKey: 's3', pass: 1, pieces: 10, onMachines: 0 });
    assert.deepEqual([job.lots.moves[0].fromPass, job.lots.moves[0].toPass], [0, 1]);
    const inspect = job.stages.find((one) => one.nodeKey === 's3');
    assert.equal(inspect.status, 'in_progress', 'Inspect holds pieces again');
    // Pass 0 has none left at Inspect.
    refused(await ctx.call('POST', `/api/work-orders/${id}/lots/finish`, { nodeKey: 's3', pieces: 1 }), 'not_enough_here');

    // A machine takes 6 of the rework at Inspect; its count moves them on.
    await act('PUT', `/machines/${vmc}`, { quantity: 6, nodeKey: 's3', pass: 1 });
    assert.deepEqual(job.machines.map((one) => [one.nodeKey, one.pass, one.quantity]), [['s3', 1, 6]]);
    await act('PATCH', '/progress', { machineId: vmc, completedDelta: 6 });
    await act('POST', '/lots/finish', { nodeKey: 's3', pass: 1, pieces: 4 });
    assert.deepEqual(places(), { s5: 40, 'ok@1': 10 });
    await act('POST', '/lots/divide', { nodeKey: 'ok', pass: 1, ways: [7, 3] });
    await act('POST', '/lots/finish', { nodeKey: 'r', pass: 1, pieces: 3 });
    assert.deepEqual(places(), { s5: 47, 's3@2': 3 });

    // Taken back and done again: the pass goes back with the pieces.
    const sentBack = job.lots.moves[0];
    await act('DELETE', `/moves/${sentBack.id}`);
    assert.deepEqual(places(), { s5: 47, 'r@1': 3 });
    await act('POST', '/lots/finish', { nodeKey: 'r', pass: 1, pieces: 3 });

    // Third time round: 1 passes, 2 fail, and they cannot go back again.
    await act('POST', '/lots/finish', { nodeKey: 's3', pass: 2, pieces: 3 });
    await act('POST', '/lots/divide', { nodeKey: 'ok', pass: 2, ways: [1, 2] });
    res = await ctx.call('POST', `/api/work-orders/${id}/lots/finish`, { nodeKey: 'r', pass: 2, pieces: 2 });
    refused(res, 'rework_limit');
    assert.match(res.body.error, /already gone back twice; pieces go back from Rework at most twice/);
    await act('POST', '/lots/scrap', { nodeKey: 'r', pass: 2, pieces: 2 });
    assert.deepEqual(places(), { s5: 48 });
    await act('POST', '/lots/finish', { nodeKey: 's5', pieces: 48 });
    assert.deepEqual([job.completedQty, job.scrapQty, job.status], [48, 2, 'done']);
    // Each pass of each stage, as the order's run shows it.
    const visit = (key, pass) => job.lots.visits.find((one) => one.nodeKey === key && one.pass === pass);
    assert.deepEqual(visit('s3', 0), { nodeKey: 's3', pass: 0, came: 50, left: 50, scrapped: 0, waiting: 0 });
    assert.deepEqual(visit('s3', 1), { nodeKey: 's3', pass: 1, came: 10, left: 10, scrapped: 0, waiting: 0 });
    assert.deepEqual(visit('r', 2), { nodeKey: 'r', pass: 2, came: 2, left: 2, scrapped: 2, waiting: 0 });
    assert.deepEqual(visit('s5', 0), { nodeKey: 's5', pass: 0, came: 48, left: 48, scrapped: 0, waiting: 0 });

    // The floor numbers count every pass at its stage.
    res = await ctx.call('GET', `/api/work-orders/pipeline-tracking?versionId=${versionId}`);
    ok(res);
    const node = (key) => res.body.tracking.nodes.find((one) => one.nodeKey === key);
    assert.deepEqual([node('s3').left, node('s3').cameBack, node('s3').passes], [63, 13, 2]);
    assert.deepEqual([node('r').left, node('r').scrapped], [13, 2]);
    assert.deepEqual([node('s2').cameBack, node('s2').passes], [0, 0]);
  } finally {
    await ctx.close();
  }
});

async function boot() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-stage-rework-'));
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
