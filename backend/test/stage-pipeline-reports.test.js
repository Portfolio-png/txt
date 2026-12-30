'use strict';

// A report on a stage (owner, 2026-12-23; skill cnc-owner-manager): still
// working or done, pieces and kg side by side, a note and a photo, from the
// manager's phone or the owner's desktop. Done moves those pieces on in the
// same change; a report sent twice is kept once. Every rule is the server's.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

async function boot() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-stage-reports-'));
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
  const callWith = (token) => async (method, route, body) => {
    const res = await fetch(`${baseUrl}${route}`, {
      method,
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    const text = await res.text();
    let json = null;
    try {
      json = JSON.parse(text);
    } catch (_) {}
    return { status: res.status, body: json, text };
  };
  const call = callWith(login.token);
  // Signs someone else in and answers a call made as them.
  const signIn = async (email, password) => {
    const them = await fetch(`${baseUrl}/api/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email, password }),
    }).then((res) => res.json());
    assert.ok(them.token, `expected a login token for ${email}`);
    return callWith(them.token);
  };
  const close = async () => {
    await new Promise((resolve) => server.close(resolve));
    await backend.closeDb();
    fs.rmSync(dir, { recursive: true, force: true });
  };
  return { call, signIn, close };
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

test('a stage is reported on from the desktop: still working keeps the pieces, done moves them on', async () => {
  const ctx = await boot();
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  const refused = (res, code, status) => {
    assert.equal(res.status, status, JSON.stringify(res.body));
    assert.equal(res.body.code, code, JSON.stringify(res.body));
  };
  try {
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
    const id = res.body.workOrders[0].id;
    const report = (body) => ctx.call('POST', `/api/work-orders/${id}/lots/report`, body);
    const places = (job) => Object.fromEntries(job.lots.places.map((one) => [one.nodeKey, one.pieces]));
    const reports = async () => {
      const job = (await ctx.call('GET', `/api/work-orders/${id}`)).body.workOrder;
      return job.logs.filter((log) => log.eventType === 'node_reported');
    };

    // Material, done with all ten at 52 kg; then picked onto Traub.
    res = await report({ nodeKey: 'mat', state: 'done', pieces: 10, weightMg: 52_000_000, source: 'desktop' });
    ok(res);
    assert.deepEqual(places(res.body.workOrder), { turn: 10 });
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/divide`, { nodeKey: 'turn', ways: [0, 10] }));

    // Still working: what is said is kept, and the pieces stay.
    res = await report({
      nodeKey: 'traub', state: 'working', pieces: 6, weightMg: 29_000_000,
      note: 'Chuck jaws changed.', source: 'desktop', requestKey: 'r-1',
    });
    ok(res);
    assert.deepEqual(places(res.body.workOrder), { traub: 10 });
    let said = await reports();
    assert.equal(said.length, 2);
    assert.deepEqual(
      { ...said[0].payload, reportId: undefined, occurredAt: undefined },
      {
        reportId: undefined, occurredAt: undefined, nodeKey: 'traub', pass: 0, state: 'working', pieces: 6,
        weightMg: 29_000_000, note: 'Chuck jaws changed.', photoKey: '', photoKeys: [], source: 'desktop',
      },
    );
    assert.equal(said[0].actorName.length > 0, true, 'who sent it is named');

    // Sent again (a retry): kept once.
    ok(await report({ nodeKey: 'traub', state: 'working', pieces: 6, source: 'desktop', requestKey: 'r-1' }));
    assert.equal((await reports()).length, 2);

    // Refused, and nothing written: no state, none done, a weight below
    // zero, more done than are there, a node that is not a stage, a
    // source nobody sends from.
    refused(await report({ nodeKey: 'traub', pieces: 2 }), 'report_state_invalid', 400);
    refused(await report({ nodeKey: 'traub', state: 'done', pieces: 0 }), 'quantity_invalid', 400);
    refused(await report({ nodeKey: 'traub', state: 'working', pieces: 2, weightMg: -1 }), 'weight_invalid', 400);
    refused(await report({ nodeKey: 'traub', state: 'done', pieces: 11 }), 'not_enough_here', 409);
    refused(await report({ nodeKey: 'turn', state: 'working', pieces: 1 }), 'node_not_stage', 400);
    refused(await report({ nodeKey: 'traub', state: 'working', pieces: 1, source: 'fax' }), 'report_source_invalid', 400);
    assert.equal((await reports()).length, 2);

    // Several photos on one report, in the order taken; blanks and repeats
    // dropped, the first is photoKey. More than twenty is refused.
    refused(await report({
      nodeKey: 'traub', state: 'working', pieces: 1,
      photoKeys: Array.from({ length: 21 }, (_, i) => `photos/${i}.jpg`),
    }), 'too_many_photos', 400);
    ok(await report({
      nodeKey: 'traub', state: 'working', pieces: 4, source: 'phone',
      photoKeys: ['photos/a.jpg', 'photos/b.jpg', 'photos/a.jpg', ' ', 'photos/c.jpg'],
    }));
    said = await reports();
    assert.equal(said.length, 3);
    assert.deepEqual(said[0].payload.photoKeys, ['photos/a.jpg', 'photos/b.jpg', 'photos/c.jpg']);
    assert.equal(said[0].payload.photoKey, 'photos/a.jpg');

    // Done from the phone: all ten move on to Packing, in one change.
    res = await report({
      nodeKey: 'traub', state: 'done', pieces: 10, weightMg: 48_500_000, source: 'phone', photoKey: 'photos/traub.jpg',
    });
    ok(res);
    assert.deepEqual(places(res.body.workOrder), { pack: 10 });
    said = await reports();
    assert.equal(said.length, 4);
    assert.deepEqual([said[0].payload.state, said[0].payload.source, said[0].payload.photoKey], ['done', 'phone', 'photos/traub.jpg']);
    // An older phone's single photoKey is a list of one.
    assert.deepEqual(said[0].payload.photoKeys, ['photos/traub.jpg']);
    const job = (await ctx.call('GET', `/api/work-orders/${id}`)).body.workOrder;
    const finished = job.logs.find((log) => log.eventType === 'pieces_finished' && log.payload.from === 'traub');
    assert.equal(finished.payload.pieces, 10);
  } finally {
    await ctx.close();
  }
});

/// Material, Pre-processing, Turning: no choice on the floor, so the part
/// goes one stage at a time with all its pieces.
const straight = () => ({
  nodes: [
    { key: 'start', kind: 'start', name: 'Start' },
    op('mat', 'Material'),
    op('pre', 'Pre-processing'),
    op('turn', 'Turning'),
    { key: 'end', kind: 'end', name: 'End product' },
  ],
  lines: [
    { from: 'start', to: 'mat', label: '' },
    { from: 'mat', to: 'pre', label: '' },
    { from: 'pre', to: 'turn', label: '' },
    { from: 'turn', to: 'end', label: '' },
  ],
});

test('a part that goes one stage at a time is reported on at the stage it is at; done moves it to the next', async () => {
  const ctx = await boot();
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  const refused = (res, code, status) => {
    assert.equal(res.status, status, JSON.stringify(res.body));
    assert.equal(res.body.code, code, JSON.stringify(res.body));
  };
  try {
    let res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', { name: 'Pins' });
    ok(res, 201);
    const pipelineId = res.body.pipeline.id;
    ok(await ctx.call('PUT', `/api/process-stages/pipelines/${pipelineId}/draft`, straight()));
    ok(await ctx.call('POST', `/api/process-stages/pipelines/${pipelineId}/publish`));
    const cRes = await ctx.call('POST', '/api/clients', { name: 'Shree Engineering' });
    const clientId = cRes.body.client?.id || cRes.body.id;
    res = await ctx.call('POST', '/api/work-orders/intake', {
      clientId, orderNo: 'SO-2001', parts: [{ partName: 'Pin', quantity: 12, pipelineId }],
    });
    ok(res);
    const id = res.body.workOrders[0].id;
    const report = (body) => ctx.call('POST', `/api/work-orders/${id}/lots/report`, body);
    const at = (job) => job.stages.find((stage) => stage.status === 'in_progress')?.nodeKey;
    let job = (await ctx.call('GET', `/api/work-orders/${id}`)).body.workOrder;
    assert.equal(job.lots ?? null, null, 'not divided on the floor');
    assert.equal(at(job), 'mat');

    // Still working: kept, and it stays at Material.
    res = await report({ nodeKey: 'mat', state: 'working', pieces: 12, weightMg: 8_000_000, source: 'desktop', requestKey: 's-1' });
    ok(res);
    assert.equal(at(res.body.workOrder), 'mat');
    ok(await report({ nodeKey: 'mat', state: 'working', pieces: 12, source: 'desktop', requestKey: 's-1' }));

    // Refused: a stage it is not at, a stage it does not have, more pieces
    // than the part has.
    refused(await report({ nodeKey: 'turn', state: 'working', pieces: 1 }), 'stage_not_current', 409);
    refused(await report({ nodeKey: 'mill', state: 'working', pieces: 1 }), 'node_not_stage', 400);
    refused(await report({ nodeKey: 'mat', state: 'done', pieces: 13 }), 'not_enough_here', 409);

    // Done: it moves on to Pre-processing in the same change.
    res = await report({ nodeKey: 'mat', state: 'done', pieces: 12, weightMg: 7_500_000, source: 'phone' });
    ok(res);
    assert.equal(at(res.body.workOrder), 'pre');
    job = (await ctx.call('GET', `/api/work-orders/${id}`)).body.workOrder;
    const said = job.logs.filter((log) => log.eventType === 'node_reported');
    assert.deepEqual(said.map((log) => [log.payload.nodeKey, log.payload.state]), [['mat', 'done'], ['mat', 'working']]);
  } finally {
    await ctx.close();
  }
});

test('the manager, who may update orders but not create them, reports and divides on an order', async () => {
  const ctx = await boot();
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  try {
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
    const id = res.body.workOrders[0].id;

    res = await ctx.call('POST', '/api/users', {
      name: 'Anil', email: 'anil@paper.test', password: 'Manager@12345',
    });
    ok(res, 201);
    const managerId = res.body.user.id;
    ok(await ctx.call('PATCH', `/api/users/${managerId}/permissions`, {
      overrides: [
        { key: 'orders.read', allowed: true },
        { key: 'orders.update', allowed: true },
        { key: 'orders.create', allowed: false },
      ],
    }));
    const manager = await ctx.signIn('anil@paper.test', 'Manager@12345');

    // A new order is still his to ask for, not to make.
    res = await manager('POST', '/api/work-orders/intake', {
      clientId, orderNo: 'SO-2000', parts: [{ partName: 'Bush', quantity: 5, pipelineId }],
    });
    assert.equal(res.status, 403, JSON.stringify(res.body));

    // On the order that exists: each of these changes it, so each is an update.
    ok(await manager('POST', `/api/work-orders/${id}/lots/report`, {
      nodeKey: 'mat', state: 'done', pieces: 10, weightMg: 52_000_000, source: 'phone',
    }));
    ok(await manager('POST', `/api/work-orders/${id}/lots/divide`, { nodeKey: 'turn', ways: [0, 10] }));
    ok(await manager('POST', `/api/work-orders/${id}/lots/report`, {
      nodeKey: 'traub', state: 'working', pieces: 4, source: 'phone', requestKey: 'm-1',
    }));
  } finally {
    await ctx.close();
  }
});
