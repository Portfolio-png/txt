'use strict';

// A main node of a pipeline holds two or three nodes under it, and an order
// goes through one of them (owner, 2026-12-18: "the main node can act as a
// placeholder, and we can attach 2 to 3 more nodes below it"; "any one of
// them"; orders too, now). Every rule is the server's.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

async function boot() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-stage-options-'));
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

test('a main node holds the nodes under it, and an order goes through the one chosen', async () => {
  const ctx = await boot();
  try {
    const vmc = Number(
      (await ctx.call('POST', '/api/machines', { name: 'VMC 1', assetId: 'VMC 1', status: 'active' })).body.machine?.id,
    );
    const make = (body) => ctx.call('POST', '/api/process-stages/pipelines', body);

    // Refused: more than it can hold, uses on the main node itself, a node
    // under a node, and a name twice across the main nodes and their options.
    const many = Array.from({ length: 7 }, (_, i) => `Way ${i + 1}`);
    for (const [stages, code] of [
      [[{ name: 'Machining', options: many }], 'stage_options_many'],
      [[{ name: 'Machining', uses: [{ kind: 'machine', id: vmc }], options: ['Turning', 'Milling'] }], 'stage_group_uses'],
      [[{ name: 'Machining', options: [{ name: 'Turning', options: ['Facing'] }] }], 'stage_options_deep'],
      [['Turning', { name: 'Machining', options: ['Turning', 'Milling'] }], 'route_stage_repeated'],
    ]) {
      const res = await make({ name: 'Bad', stages });
      assert.equal(res.status, 400, JSON.stringify(res.body));
      assert.equal(res.body.code, code);
    }

    let res = await make({
      name: 'Shafts',
      stages: [
        'Material processing',
        {
          name: 'Machining',
          options: [
            { name: 'Turning', uses: [{ kind: 'machine', id: vmc }] },
            'Milling',
            { name: 'Grinding', uses: [{ kind: 'other', name: 'Surface grinder' }] },
          ],
        },
        'Polishing',
      ],
    });
    assert.ok(res.status < 300, JSON.stringify(res.body));
    const shafts = res.body.pipeline;
    assert.deepEqual(shafts.stages.map((s) => s.name), ['Material processing', 'Machining', 'Polishing']);
    const machining = shafts.stages[1];
    assert.deepEqual(machining.options.map((s) => s.name), ['Turning', 'Milling', 'Grinding']);
    assert.deepEqual(machining.uses, []);
    assert.deepEqual(machining.options[0].uses.map((u) => u.name), ['VMC 1']);
    assert.deepEqual(machining.options[2].uses.map((u) => u.name), ['Surface grinder']);
    assert.deepEqual(shafts.stages[0].options, []);

    // Read back the same, and saved again unchanged it stays so.
    const listed = (await ctx.call('GET', '/api/process-stages/pipelines')).body.pipelines.find((p) => p.id === shafts.id);
    assert.deepEqual(listed.stages, shafts.stages);
    res = await ctx.call('PUT', `/api/process-stages/pipelines/${shafts.id}`, {
      name: 'Shafts',
      stages: listed.stages.map((s) => ({ name: s.name, uses: s.uses, options: s.options })),
    });
    assert.equal(res.status, 200, JSON.stringify(res.body));
    assert.deepEqual(res.body.pipeline.stages, shafts.stages);

    const cRes = await ctx.call('POST', '/api/clients', { name: 'Precision Auto' });
    const clientId = cRes.body.client?.id || cRes.body.id;
    const take = (orderNo, part) =>
      ctx.call('POST', '/api/work-orders/intake', {
        clientId, orderNo, parts: [{ partName: orderNo, quantity: 4, pipelineId: shafts.id, ...part }],
      });
    const path = (wo) => wo.stages.map((s) => `${s.seq} ${s.groupName ? `${s.groupName} · ` : ''}${s.name}`);

    // Nothing chosen: the first one under it.
    res = await take('OPT-1');
    assert.equal(res.status, 200, JSON.stringify(res.body));
    assert.deepEqual(path(res.body.workOrders[0]), ['1 Material processing', '2 Machining · Turning', '3 Polishing']);

    // One chosen, with a stage left out and the chosen one placed.
    const milling = machining.options[1].stageId;
    res = await take('OPT-2', {
      stageChoices: [{ groupStageId: machining.stageId, stageId: milling }],
      skipStageIds: [shafts.stages[2].stageId],
      stagePlaces: [{ stageId: milling, machineId: vmc }],
    });
    assert.equal(res.status, 200, JSON.stringify(res.body));
    let wo = res.body.workOrders[0];
    assert.deepEqual(path(wo), ['1 Material processing', '2 Machining · Milling', '3 Polishing']);
    assert.deepEqual(wo.stages.map((s) => s.status[0]).join(''), 'iws');
    assert.equal(wo.stages[1].machineName, 'VMC 1');

    // A way that is not under that main node is refused, and nothing is made.
    for (const choice of [
      { groupStageId: machining.stageId, stageId: shafts.stages[2].stageId },
      { groupStageId: shafts.stages[0].stageId, stageId: milling },
    ]) {
      res = await take('OPT-X', { stageChoices: [choice] });
      assert.equal(res.body.code, 'stage_choice_invalid', JSON.stringify(res.body));
    }
    // A stage that is not on the way chosen cannot be placed.
    res = await take('OPT-X', { stagePlaces: [{ stageId: milling, machineId: vmc }] });
    assert.equal(res.body.code, 'stage_invalid');

    // Like an earlier order: the way it chose.
    res = await take('OPT-3', { pipelineId: undefined, pipelineFromWorkOrderId: wo.id });
    assert.equal(res.status, 200, JSON.stringify(res.body));
    assert.deepEqual(path(res.body.workOrders[0]), path(wo));

    // The pipeline changed later: the orders keep the way they were given.
    res = await ctx.call('PUT', `/api/process-stages/pipelines/${shafts.id}`, { name: 'Shafts', stages: ['Turning'] });
    assert.equal(res.status, 200, JSON.stringify(res.body));
    wo = (await ctx.call('GET', `/api/work-orders/${wo.id}`)).body.workOrder;
    assert.deepEqual(path(wo), ['1 Material processing', '2 Machining · Milling', '3 Polishing']);
  } finally {
    await ctx.close();
  }
});
