'use strict';

// The owner is told when pieces wait at a step too long (doc 22 S3; owner,
// 2026-12-22: "let's say 2 days are over or coming to be over … for this
// order ID, this 'check material'"). Soon when a quarter of the step's time is
// left, late when it is over; once for each time pieces arrive (a rework
// arrives again); cleared when they leave; read by super admins only.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

const { waited } = require('../modules/work_orders/alerts');

const DAY = 86400;
const HOUR = 3600;

/// Check the material (2 days), machine, inspect (1 day), decide on the
/// floor; what fails is reworked and inspected again.
function inspected() {
  const step = (key, name, notifyAfterS = null) => ({ key, kind: 'operation', name, uses: [], notifyAfterS });
  return {
    nodes: [
      { key: 'start', kind: 'start', name: 'Start' },
      step('s1', 'Check material', 2 * DAY),
      step('s2', 'Machine the parts'),
      step('s3', 'Inspect', DAY),
      { key: 'ok', kind: 'decision', name: 'Passed?', decidedWhen: 'floor' },
      step('s5', 'Pack and ship'),
      step('r', 'Rework'),
      { key: 'end', kind: 'end', name: 'End' },
    ],
    lines: [
      { from: 'start', to: 's1' },
      { from: 's1', to: 's2' },
      { from: 's2', to: 's3' },
      { from: 's3', to: 'ok' },
      { from: 'ok', to: 's5', label: 'passes' },
      { from: 'ok', to: 'r', label: 'it fails' },
      { from: 'r', to: 's3', back: true, mostTimes: 2 },
      { from: 's5', to: 'end' },
    ],
  };
}

test('how long is said in days, hours or minutes', () => {
  assert.equal(waited(2 * DAY), '2 days');
  assert.equal(waited(DAY + 4 * HOUR + 59), '1 day 4 hours');
  assert.equal(waited(5 * HOUR + 30 * 60), '5 hours');
  assert.equal(waited(40 * 60 + 10), '40 minutes');
  assert.equal(waited(20), '1 minute');
});

test('pieces waiting at a step are told soon, then late, once each arrival; '
  + 'cleared when they leave; super admins only', async () => {
  const ctx = await boot();
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  const at = (seconds) => new Date(ctx.t0 + seconds * 1000).toISOString();
  try {
    let res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', { name: 'Inspected', ...inspected() });
    ok(res, 201);
    const pipelineId = res.body.pipeline.id;
    res = await ctx.call('POST', `/api/process-stages/pipelines/${pipelineId}/publish`, { expectedRevision: res.body.graph.revision });
    ok(res);
    const versionId = res.body.graph.versionId;

    const cRes = await ctx.call('POST', '/api/clients', { name: 'Precision Auto' });
    const clientId = cRes.body.client?.id || cRes.body.id;
    res = await ctx.call('POST', '/api/work-orders/intake', {
      clientId, orderNo: 'SO-1042', parts: [{ partName: 'Bracket', quantity: 12, pipelineId, pipelineVersionId: versionId }],
    });
    ok(res);
    const id = res.body.workOrders[0].id;
    const check = async (seconds) => {
      const out = await ctx.call('POST', '/api/work-orders/alerts/check', { at: at(seconds) });
      ok(out);
      return { raised: out.body.raised, cleared: out.body.cleared };
    };
    // Reading the bell looks at the floor at the real time first, so the
    // stages done here are told as done at once: they are read on their own.
    const everyOpen = async () => {
      const out = await ctx.call('GET', '/api/work-orders/alerts');
      ok(out);
      return out.body.alerts;
    };
    const open = async () => (await everyOpen()).filter((one) => one.kind !== 'done');

    // Not yet: 1 day of 2.
    assert.deepEqual(await check(DAY), { raised: [], cleared: 0 });

    // A quarter of the 2 days left (1 day 12 hours): soon, once.
    let out = await check(DAY + 12 * HOUR + 120);
    assert.equal(out.raised.length, 1);
    assert.deepEqual(await check(DAY + 12 * HOUR + 600), { raised: [], cleared: 0 }, 'said once');
    // The bell, read later, looks at the floor again first: nothing new.
    let alerts = await open();
    assert.equal(alerts.length, 1);
    const soon = alerts[0];
    assert.equal(soon.kind, 'soon');
    assert.equal(soon.workOrderId, id);
    assert.equal(soon.orderNo, 'SO-1042');
    assert.equal(soon.itemName, 'Bracket');
    assert.deepEqual([soon.nodeKey, soon.pass, soon.pieces, soon.stepName], ['s1', 0, 12, 'Check material']);
    assert.equal(soon.nextSteps, 'Machine the parts → Inspect → Passed?');
    assert.match(
      soon.message,
      /^SO-1042 · Bracket — Check material: due in 11 hours, waiting 1 day 12 hours\. Next: Machine the parts → Inspect → Passed\?$/,
    );
    assert.equal(Date.parse(soon.dueAt) - Date.parse(soon.waitingSince), 2 * DAY * 1000);

    // Not a super admin: not told, and cannot look.
    const admin = await ctx.signInAdmin();
    assert.equal((await admin('GET', '/api/work-orders/alerts')).status, 403);
    assert.equal((await admin('POST', '/api/work-orders/alerts/check', {})).status, 403);
    assert.equal((await admin('POST', `/api/work-orders/alerts/${soon.id}/dismiss`)).status, 403);

    // The 2 days are over: late, which closes the soon one.
    out = await check(2 * DAY + 300);
    assert.equal(out.raised.length, 1);
    alerts = await open();
    assert.deepEqual(alerts.map((one) => [one.kind, one.nodeKey]), [['late', 's1']]);
    assert.match(alerts[0].message, /^SO-1042 · Bracket — Check material: time up, waiting 2 days\. Next: /);

    // The material is checked and the parts machined: the alert is cleared.
    for (const nodeKey of ['s1', 's2']) {
      ok(await ctx.call('POST', `/api/work-orders/${id}/lots/finish`, { nodeKey, pieces: 12 }));
    }
    // At Inspect from now, with a day on it: asked 2 days on, it is late at
    // once (no soon once it is due), as the one at Check material is cleared.
    out = await check(2 * DAY + 600);
    assert.equal(out.cleared, 1);
    assert.equal(out.raised.length, 1);
    alerts = await open();
    assert.deepEqual(alerts.map((one) => [one.kind, one.nodeKey, one.pieces]), [['late', 's3', 12]]);
    assert.equal(alerts[0].nextSteps, 'Passed?');

    // Seen: it leaves the bell, and is not said again for the same pieces.
    ok(await ctx.call('POST', `/api/work-orders/alerts/${alerts[0].id}/dismiss`));
    assert.deepEqual(await open(), []);
    assert.deepEqual((await check(3 * DAY)).raised, []);

    // 2 fail and are reworked: back at Inspect on their first rework, the
    // clock starts again for them.
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/finish`, { nodeKey: 's3', pieces: 12 }));
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/divide`, { nodeKey: 'ok', ways: [10, 2] }));
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/finish`, { nodeKey: 'r', pieces: 2 }));
    out = await check(4 * DAY);
    assert.equal(out.raised.length, 1);
    alerts = await open();
    assert.deepEqual(
      alerts.map((one) => [one.kind, one.nodeKey, one.pass, one.pieces, one.stepName]),
      [['late', 's3', 1, 2, 'Inspect (rework 1)']],
    );

    // The reworked pieces scrapped: nothing timed waits.
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/scrap`, { nodeKey: 's3', pass: 1, pieces: 2 }));
    // (The stages told as done at the real time are put away too, a day on.)
    out = await check(4 * DAY + 60);
    assert.ok(out.cleared >= 1);
    assert.deepEqual(await open(), []);

    // An order that goes one stage at a time: from when its stage started.
    res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', {
      name: 'Straight',
      nodes: [
        { key: 'start', kind: 'start', name: 'Start' },
        { key: 'a', kind: 'operation', name: 'Turning', uses: [], notifyAfterS: 4 * HOUR },
        { key: 'b', kind: 'operation', name: 'Deburr', uses: [] },
        { key: 'end', kind: 'end', name: 'End' },
      ],
      lines: [{ from: 'start', to: 'a' }, { from: 'a', to: 'b' }, { from: 'b', to: 'end' }],
    });
    ok(res, 201);
    const straightId = res.body.pipeline.id;
    res = await ctx.call('POST', `/api/process-stages/pipelines/${straightId}/publish`, { expectedRevision: res.body.graph.revision });
    ok(res);
    res = await ctx.call('POST', '/api/work-orders/intake', {
      clientId, orderNo: 'SO-1043', parts: [{ partName: 'Shaft', quantity: 5, pipelineId: straightId, pipelineVersionId: res.body.graph.versionId }],
    });
    ok(res);
    assert.equal(res.body.workOrders[0].lots, null, 'one stage at a time');
    out = await check(5 * HOUR + 120);
    alerts = await everyOpen();
    const one = alerts.find((alert) => alert.orderNo === 'SO-1043');
    assert.deepEqual([one.kind, one.nodeKey, one.pieces, one.nextSteps], ['late', 'a', 5, 'Deburr']);
    assert.match(one.message, /^SO-1043 · Shaft — Turning: time up, waiting 5 hours\. Next: Deburr$/);
    // SO-1042's stages were told as done when they were done, and put away
    // a day on: told once, never again.
    assert.equal(alerts.filter((alert) => alert.kind === 'done' && alert.orderNo === 'SO-1042').length, 0);
  } finally {
    await ctx.close();
  }
});

test('version 1: an option is told with its node; the owner is told when a '
  + 'node is done and by whom, once, and it is put away a day later', async () => {
  const ctx = await boot();
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  const at = (seconds) => new Date(ctx.t0 + seconds * 1000).toISOString();
  try {
    const step = (key, name, notifyAfterS = null) => ({ key, kind: 'operation', name, uses: [], notifyAfterS });
    let res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', {
      name: 'Our pipeline',
      nodes: [
        { key: 'start', kind: 'start', name: 'Start' },
        { key: 'm', kind: 'decision', name: 'Material', decidedWhen: 'floor' },
        step('self', 'Self procured', 2 * DAY),
        step('client', 'Client procured', 2 * DAY),
        { key: 'mm', kind: 'merge', name: '' },
        step('pre', 'Pre-processing', DAY),
        { key: 'end', kind: 'end', name: 'End' },
      ],
      lines: [
        { from: 'start', to: 'm' },
        { from: 'm', to: 'self', label: 'Self procured' },
        { from: 'm', to: 'client', label: 'Client procured' },
        { from: 'self', to: 'mm' },
        { from: 'client', to: 'mm' },
        { from: 'mm', to: 'pre' },
        { from: 'pre', to: 'end' },
      ],
    });
    ok(res, 201);
    const pipelineId = res.body.pipeline.id;
    res = await ctx.call('POST', `/api/process-stages/pipelines/${pipelineId}/publish`, { expectedRevision: res.body.graph.revision });
    ok(res);
    const cRes = await ctx.call('POST', '/api/clients', { name: 'Shree Engineering' });
    res = await ctx.call('POST', '/api/work-orders/intake', {
      clientId: cRes.body.client?.id || cRes.body.id,
      orderNo: 'SO-1042',
      parts: [{ partName: 'Flange shaft', quantity: 1, pipelineId, pipelineVersionId: res.body.graph.versionId }],
    });
    ok(res);
    const id = res.body.workOrders[0].id;
    const check = async (seconds) => {
      const out = await ctx.call('POST', '/api/work-orders/alerts/check', { at: at(seconds) });
      ok(out);
      return out.body;
    };
    const open = async () => (await ctx.call('GET', '/api/work-orders/alerts')).body.alerts;

    // Client procured is picked; its 2 days run out.
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/divide`, { nodeKey: 'm', ways: [0, 1] }));
    await check(2 * DAY + 120);
    let alerts = await open();
    assert.deepEqual(alerts.map((one) => [one.kind, one.stepName]), [['late', 'Material · Client procured']]);
    assert.match(alerts[0].message, /^SO-1042 · Flange shaft — Material · Client procured: time up, waiting 2 days\. Next: Pre-processing$/);

    // The material comes in, marked done now: told once, with who did it.
    ok(await ctx.call('POST', `/api/work-orders/${id}/lots/finish`, { nodeKey: 'client', pieces: 1 }));
    const asked = new Date(Date.now() + 60 * 1000).toISOString();
    let out = await ctx.call('POST', '/api/work-orders/alerts/check', { at: asked });
    ok(out);
    alerts = await open();
    const done = alerts.find((one) => one.kind === 'done');
    assert.ok(done, JSON.stringify(alerts));
    assert.equal(done.stepName, 'Material · Client procured');
    assert.equal(done.nextSteps, 'Pre-processing');
    assert.match(done.message, /^SO-1042 · Flange shaft — Material · Client procured: done by .+\. Next: Pre-processing$/);
    assert.equal(alerts.filter((one) => one.kind === 'late').length, 0, 'the late one is cleared: the pieces left');
    out = await ctx.call('POST', '/api/work-orders/alerts/check', { at: asked });
    assert.deepEqual(out.body.raised, [], 'said once');

    // The order, read, says who did each thing.
    const job = (await ctx.call('GET', `/api/work-orders/${id}`)).body;
    const finished = (job.workOrder || job).logs.find((log) => log.eventType === 'pieces_finished');
    assert.ok(finished.actorName, 'the log names who did it');

    // A day after it was raised it is put away.
    out = await ctx.call('POST', '/api/work-orders/alerts/check', {
      at: new Date(Date.parse(asked) + DAY * 1000 + 60 * 1000).toISOString(),
    });
    ok(out);
    assert.equal((await open()).filter((one) => one.kind === 'done').length, 0);

    // One stage at a time: a stage left for the next is done.
    res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', {
      name: 'Straight',
      nodes: [
        { key: 'start', kind: 'start', name: 'Start' },
        step('a', 'Turning', 4 * HOUR),
        step('b', 'Deburr'),
        { key: 'end', kind: 'end', name: 'End' },
      ],
      lines: [{ from: 'start', to: 'a' }, { from: 'a', to: 'b' }, { from: 'b', to: 'end' }],
    });
    ok(res, 201);
    const straightId = res.body.pipeline.id;
    res = await ctx.call('POST', `/api/process-stages/pipelines/${straightId}/publish`, { expectedRevision: res.body.graph.revision });
    ok(res);
    res = await ctx.call('POST', '/api/work-orders/intake', {
      clientId: cRes.body.client?.id || cRes.body.id,
      orderNo: 'SO-1043',
      parts: [{ partName: 'Shaft', quantity: 5, pipelineId: straightId, pipelineVersionId: res.body.graph.versionId }],
    });
    ok(res);
    const straight = res.body.workOrders[0].id;
    ok(await ctx.call('PUT', `/api/work-orders/${straight}/stage`, { seq: 2 }));
    out = await ctx.call('POST', '/api/work-orders/alerts/check', { at: new Date(Date.now() + 60 * 1000).toISOString() });
    ok(out);
    const turned = (await open()).find((one) => one.kind === 'done' && one.orderNo === 'SO-1043');
    assert.ok(turned);
    assert.equal(turned.nodeKey, 'a');
    assert.match(turned.message, /^SO-1043 · Shaft — Turning: done by .+\. Next: Deburr$/);
  } finally {
    await ctx.close();
  }
});

test('a phone reads the open alerts with its own key while signed out; '
  + 'a new key, ending it, or the person no longer a super admin shuts it out', async () => {
  const ctx = await boot();
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  try {
    let res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', { name: 'Inspected', ...inspected() });
    ok(res, 201);
    const pipelineId = res.body.pipeline.id;
    res = await ctx.call('POST', `/api/process-stages/pipelines/${pipelineId}/publish`, { expectedRevision: res.body.graph.revision });
    ok(res);
    const cRes = await ctx.call('POST', '/api/clients', { name: 'Precision Auto' });
    res = await ctx.call('POST', '/api/work-orders/intake', {
      clientId: cRes.body.client?.id || cRes.body.id,
      orderNo: 'SO-1042',
      parts: [{ partName: 'Bracket', quantity: 12, pipelineId, pipelineVersionId: res.body.graph.versionId }],
    });
    ok(res);
    ok(await ctx.call('POST', '/api/work-orders/alerts/check', { at: new Date(ctx.t0 + (2 * DAY + 300) * 1000).toISOString() }));

    // No key, a made-up one: refused.
    assert.equal((await ctx.feed()).status, 401);
    assert.equal((await ctx.feed('pak_madeupmadeupmadeupmadeup')).status, 401);

    // A super admin's phone gets a key, shown once.
    res = await ctx.call('POST', '/api/work-orders/alerts/devices', { label: 'Pixel 8' });
    ok(res);
    const first = res.body;
    assert.match(first.key, /^pak_[A-Za-z0-9_-]{40,}$/);
    let read = await ctx.feed(first.key);
    ok(read);
    assert.deepEqual(read.body.alerts.map((one) => [one.kind, one.nodeKey, one.orderNo]), [['late', 's1', 'SO-1042']]);
    // The key reads the alerts and nothing else: it is not a sign-in.
    const other = await fetch(`${ctx.baseUrl}/api/work-orders`, { headers: { 'X-Alerts-Key': first.key } });
    assert.equal(other.status, 401);

    // A second key ends the first.
    res = await ctx.call('POST', '/api/work-orders/alerts/devices', { label: 'Pixel 8' });
    ok(res);
    const second = res.body;
    assert.equal((await ctx.feed(first.key)).status, 401);
    ok(await ctx.feed(second.key));

    // Ending it shuts it out; ending one that isn't yours is refused.
    const admin = await ctx.signInAdmin();
    assert.equal((await admin('POST', '/api/work-orders/alerts/devices', {})).status, 403);
    assert.equal((await admin('POST', `/api/work-orders/alerts/devices/${second.deviceId}/revoke`)).status, 403);
    ok(await ctx.call('POST', `/api/work-orders/alerts/devices/${second.deviceId}/revoke`));
    assert.equal((await ctx.feed(second.key)).status, 401);
    assert.equal((await ctx.call('POST', '/api/work-orders/alerts/devices/9999/revoke')).status, 404);
  } finally {
    await ctx.close();
  }
});

async function boot() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-stage-alerts-'));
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
  const signIn = async (email, password) => {
    const res = await fetch(`${baseUrl}/api/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email, password }),
    }).then((one) => one.json());
    assert.ok(res.token, 'expected a login token');
    return res.token;
  };
  const as = (token) => async (method, route, body) => {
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
  // Every move is recorded at the real time; the checks are asked at times
  // counted from just before the first.
  const t0 = Date.now();
  const call = as(await signIn('owner@paper.test', 'OwnerPass1234'));
  const signInAdmin = async () => {
    const made = await call('POST', '/api/admins', { name: 'Ops Admin', email: 'ops@paper.local', password: 'TeamPass1234' });
    assert.equal(made.status, 201, made.text);
    return as(await signIn('ops@paper.local', 'TeamPass1234'));
  };
  const close = async () => {
    await new Promise((resolve) => server.close(resolve));
    await backend.closeDb();
    fs.rmSync(dir, { recursive: true, force: true });
  };
  const feed = async (key) => {
    const res = await fetch(`${baseUrl}/api/work-orders/alerts/feed`, {
      headers: key == null ? {} : { 'X-Alerts-Key': key },
    });
    return { status: res.status, body: await res.json().catch(() => null) };
  };
  return { call, signInAdmin, close, t0, feed, baseUrl };
}
