'use strict';

// Pieces at many steps (owner, 2026-12-28): on a CNC server every order's
// pieces are kept step by step, so 20 of 120 done at Turning go on to Milling
// while the rest are still turned. They wait before Milling until the manager
// takes them; what he does not take keeps waiting. Each lot done keeps when
// and who, for the step's days.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

async function boot({ stageAtATime = false } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-stage-takes-'));
  process.env.DB_PATH = path.join(dir, 'paper.db');
  process.env.WORKSPACE_MODE = 'cnc';
  if (stageAtATime) process.env.PAPER_STAGE_AT_A_TIME = '1';
  else delete process.env.PAPER_STAGE_AT_A_TIME;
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
    return { status: res.status, body: json };
  };
  const close = async () => {
    await new Promise((resolve) => server.close(resolve));
    await backend.closeDb();
    fs.rmSync(dir, { recursive: true, force: true });
  };
  return { call, close };
}

const op = (key, name) => ({ key, kind: 'operation', name, uses: [] });

/// A straight line: nothing splits or is decided on the floor.
const straight = () => ({
  nodes: [
    { key: 'start', kind: 'start', name: 'Start' },
    op('turn', 'Turning'),
    op('mill', 'Milling'),
    op('drill', 'Drilling'),
    { key: 'end', kind: 'end', name: 'End product' },
  ],
  lines: [
    { from: 'start', to: 'turn', label: '' },
    { from: 'turn', to: 'mill', label: '' },
    { from: 'mill', to: 'drill', label: '' },
    { from: 'drill', to: 'end', label: '' },
  ],
});

test('a straight CNC pipeline: done pieces wait before the next step until taken; the days keep who and when', async () => {
  const ctx = await boot();
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  const refused = (res, code, status) => {
    assert.equal(res.status, status, JSON.stringify(res.body));
    assert.equal(res.body.code, code, JSON.stringify(res.body));
  };
  try {
    let res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', { name: 'Flange shafts' });
    ok(res, 201);
    const pipelineId = res.body.pipeline.id;
    ok(await ctx.call('PUT', `/api/process-stages/pipelines/${pipelineId}/draft`, straight()));
    ok(await ctx.call('POST', `/api/process-stages/pipelines/${pipelineId}/publish`));
    const cRes = await ctx.call('POST', '/api/clients', { name: 'Shree Engineering' });
    const clientId = cRes.body.client?.id || cRes.body.id;
    res = await ctx.call('POST', '/api/work-orders/intake', {
      clientId, orderNo: 'SO-1042', parts: [{ partName: 'Flange shaft', quantity: 120, pipelineId }],
    });
    ok(res);
    const id = res.body.workOrders[0].id;
    const job = async () => (await ctx.call('GET', `/api/work-orders/${id}`)).body.workOrder;
    const visit = (j, key) => j.lots.visits.find((one) => one.nodeKey === key) || { came: 0, left: 0, waiting: 0 };

    let j = await job();
    assert.ok(j.lots, 'a straight pipeline is kept step by step on a CNC server');
    assert.equal(visit(j, 'turn').came, 120);
    assert.equal(visit(j, 'turn').waiting, 0, 'pieces in at the Start are taken as they come');

    // 20 done at Turning go on and wait before Milling.
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/report`, {
      nodeKey: 'turn', state: 'done', pieces: 20, source: 'phone', requestKey: 'r-1',
    }));
    j = await job();
    assert.equal(visit(j, 'turn').left, 20);
    assert.equal(visit(j, 'mill').came, 20);
    assert.equal(visit(j, 'mill').waiting, 20);
    assert.deepEqual(
      j.lots.finished.map(({ nodeKey, pieces, by }) => ({ nodeKey, pieces, by: Boolean(by) })),
      [{ nodeKey: 'turn', pieces: 20, by: true }],
    );

    // He takes 10; 10 keep waiting. More than wait is refused.
    refused(await ctx.call('POST', `/api/work-orders/${id}/lots/take`, { nodeKey: 'mill', pieces: 30 }), 'not_enough_waiting', 409);
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/take`, { nodeKey: 'mill', pieces: 10, requestKey: 't-1' }));
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/take`, { nodeKey: 'mill', pieces: 10, requestKey: 't-1' }));
    j = await job();
    assert.equal(visit(j, 'mill').waiting, 10, 'the same take sent twice is taken once');
    assert.ok(j.logs.some((log) => log.eventType === 'pieces_taken'));

    // Done at Milling takes what it needs: 15 done leaves 5 waiting.
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/report`, {
      nodeKey: 'mill', state: 'done', pieces: 15, source: 'phone', requestKey: 'r-2',
    }));
    j = await job();
    assert.equal(visit(j, 'mill').waiting, 5);
    assert.equal(visit(j, 'drill').waiting, 15);
    refused(await ctx.call('POST', `/api/work-orders/${id}/lots/take`, { nodeKey: 'turn', pieces: 1 }), 'not_enough_waiting', 409);
  } finally {
    await ctx.close();
  }
});

test('an order taken one stage at a time before goes on in parts once read: all its pieces at the stage it stands at', async () => {
  const ctx = await boot({ stageAtATime: true });
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  try {
    let res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', { name: 'Flange shafts' });
    ok(res, 201);
    const pipelineId = res.body.pipeline.id;
    ok(await ctx.call('PUT', `/api/process-stages/pipelines/${pipelineId}/draft`, straight()));
    ok(await ctx.call('POST', `/api/process-stages/pipelines/${pipelineId}/publish`));
    const cRes = await ctx.call('POST', '/api/clients', { name: 'Shree Engineering' });
    const clientId = cRes.body.client?.id || cRes.body.id;
    res = await ctx.call('POST', '/api/work-orders/intake', {
      clientId, orderNo: 'SO-1043', parts: [{ partName: 'Flange shaft', quantity: 123, pipelineId }],
    });
    ok(res);
    const id = res.body.workOrders[0].id;
    const job = async () => (await ctx.call('GET', `/api/work-orders/${id}`)).body.workOrder;
    let j = await job();
    assert.equal(j.lots, null, 'taken one stage at a time');
    // Turning done the old way: the whole order is at Milling.
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/report`, {
      nodeKey: 'turn', state: 'done', pieces: 123, source: 'phone', requestKey: 'old-1',
    }));

    // The server now keeps every CNC order step by step.
    delete process.env.PAPER_STAGE_AT_A_TIME;
    const list = (await ctx.call('GET', '/api/work-orders')).body;
    const listed = (list.workOrders || list.data || list).find((one) => one.id === id);
    assert.ok(listed.lots, 'listing converts it');
    j = await job();
    const visit = (key) => j.lots.visits.find((one) => one.nodeKey === key) || { came: 0, left: 0, waiting: 0 };
    assert.equal(visit('turn').left, 123);
    assert.equal(visit('mill').came, 123);
    assert.equal(visit('mill').waiting, 0, 'being worked where they stand, not waiting to be taken');
    assert.ok(j.logs.some((log) => log.eventType === 'pieces_go_on_in_parts'));

    // 11 of them done at Milling go on to Drilling; the other 112 stay.
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/report`, {
      nodeKey: 'mill', state: 'done', pieces: 11, source: 'phone', requestKey: 'new-1',
    }));
    j = await job();
    assert.equal(visit('mill').left, 11);
    assert.equal(visit('drill').waiting, 11);
    const reported = await ctx.call('GET', `/api/work-orders/${id}`);
    assert.equal(reported.body.workOrder.lots.places.find((one) => one.nodeKey === 'mill').pieces, 112);
  } finally {
    delete process.env.PAPER_STAGE_AT_A_TIME;
    await ctx.close();
  }
});
