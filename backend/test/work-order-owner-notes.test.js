'use strict';

// The owner's phone (owner, 2026-12-26; skill cnc-owner-manager §0.5): a note
// on a stage, text only, kept once and told in What happened; and the week's
// few numbers, read off what the floor recorded.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

async function boot() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-owner-notes-'));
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

const op = (key, name) => ({ key, kind: 'operation', name, uses: [] });

/// Material, then Turning on one of two machines picked on the floor, then
/// Packing.
const drawn = () => ({
  nodes: [
    { key: 'start', kind: 'start', name: 'Start' },
    op('mat', 'Material'),
    { key: 'turn', kind: 'decision', name: 'Turning', decidedWhen: 'floor' },
    op('lathe', 'CNC Lathe-1'),
    op('traub', 'Traub'),
    { key: 'turned', kind: 'merge', name: '' },
    op('pack', 'Packing'),
    { key: 'end', kind: 'end', name: 'End product' },
  ],
  lines: [
    { from: 'start', to: 'mat', label: '' },
    { from: 'mat', to: 'turn', label: '' },
    { from: 'turn', to: 'lathe', label: 'CNC Lathe-1' },
    { from: 'turn', to: 'traub', label: 'Traub' },
    { from: 'lathe', to: 'turned', label: '' },
    { from: 'traub', to: 'turned', label: '' },
    { from: 'turned', to: 'pack', label: '' },
    { from: 'pack', to: 'end', label: '' },
  ],
});

async function orderOn(ctx, ok) {
  let res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', { name: 'Shafts' });
  ok(res, 201);
  const pipelineId = res.body.pipeline.id;
  ok(await ctx.call('PUT', `/api/process-stages/pipelines/${pipelineId}/draft`, drawn()));
  ok(await ctx.call('POST', `/api/process-stages/pipelines/${pipelineId}/publish`));
  const cRes = await ctx.call('POST', '/api/clients', { name: 'Shree Engineering' });
  const clientId = cRes.body.client?.id || cRes.body.id;
  res = await ctx.call('POST', '/api/work-orders/intake', {
    clientId, orderNo: 'SO-1042', parts: [{ partName: 'Bracket', quantity: 10, pipelineId }],
  });
  ok(res);
  return res.body.workOrders[0].id;
}

test("the owner's note on a stage is kept once and told in What happened", async () => {
  const ctx = await boot();
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  const refused = (res, code, status) => {
    assert.equal(res.status, status, JSON.stringify(res.body));
    assert.equal(res.body.code, code, JSON.stringify(res.body));
  };
  try {
    const id = await orderOn(ctx, ok);
    const note = (body) => ctx.call('POST', `/api/work-orders/${id}/notes`, body);

    refused(await note({ nodeKey: 'mat', text: '   ' }), 'note_empty', 400);
    refused(await note({ nodeKey: 'nowhere', text: 'Check it' }), 'node_not_stage', 400);
    refused(await note({ nodeKey: 'turn', text: 'A decision is not a stage' }), 'node_not_stage', 400);
    refused(await note({ nodeKey: 'mat', text: 'x'.repeat(2001) }), 'note_too_long', 400);

    let res = await note({ nodeKey: 'mat', text: 'Client sends the bar on Friday.', requestKey: 'n-1' });
    ok(res);
    // Sent again with the same key: kept once.
    ok(await note({ nodeKey: 'mat', text: 'Client sends the bar on Friday.', requestKey: 'n-1' }));
    const job = (await ctx.call('GET', `/api/work-orders/${id}`)).body.workOrder;
    const noted = job.logs.filter((log) => log.eventType === 'node_noted');
    assert.equal(noted.length, 1);
    assert.equal(noted[0].note, 'Material: Client sends the bar on Friday.');
    assert.equal(noted[0].payload.nodeKey, 'mat');
    assert.equal(noted[0].payload.text, 'Client sends the bar on Friday.');
    assert.ok(noted[0].actorName, 'who wrote it is named');
    // A note moves no pieces.
    assert.deepEqual(job.lots.places.map((one) => [one.nodeKey, one.pieces]), [['mat', 10]]);
  } finally {
    await ctx.close();
  }
});

test("the owner's week: waits by stage, time-ups, and what got done", async () => {
  const ctx = await boot();
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  try {
    let res = await ctx.call('GET', '/api/work-orders/week');
    ok(res);
    assert.deepEqual(res.body.done, { orders: 0, nodes: 0, notes: 0 });
    assert.ok(Date.parse(res.body.weekStart) <= Date.now());
    assert.equal(new Date(res.body.weekStart).getDay(), 1, 'the week starts on a Monday');

    const id = await orderOn(ctx, ok);
    // Material done after waiting; the pieces now wait at the Turning pick.
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/report`, {
      nodeKey: 'mat', state: 'done', pieces: 10, source: 'phone',
    }));
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/divide`, { nodeKey: 'turn', ways: [0, 10] }));
    ok(await ctx.call('POST', `/api/work-orders/${id}/notes`, { nodeKey: 'traub', text: 'Watch the chuck.' }));

    res = await ctx.call('GET', '/api/work-orders/week');
    ok(res);
    const waits = Object.fromEntries(res.body.waits.map((one) => [one.name, one]));
    assert.equal(waits.Material.pieces, 10, JSON.stringify(res.body.waits));
    assert.equal(waits.Material.ordersNow, 0);
    assert.equal(waits.Traub.ordersNow, 1);
    assert.equal(res.body.done.notes, 1);
    // From the floor: the note, then the report, newest first.
    assert.deepEqual(res.body.latest.map((one) => one.eventType), ['node_noted', 'node_reported']);
    assert.equal(res.body.latest[1].orderNo, 'SO-1042');
    assert.equal(res.body.latest[1].payload.state, 'done');
  } finally {
    await ctx.close();
  }
});
