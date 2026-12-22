'use strict';

// A pipeline built as a list of steps (doc 22 S1; owner, 2026-12-22, from his
// Figma "Pipeline Template — idle time per stage"). Each step card carries a
// picture, a line under its title and how long pieces may wait at it before
// the owner is told. They are facts of the node, kept through drafts and
// publishing like the rest of it.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

const graphs = require('../modules/process_routes/graphs');

const DAY = 24 * 3600;

/// The owner's Figma example: five steps after an order is approved.
function figma() {
  const step = (key, name, icon, note, notifyAfterS = 2 * DAY) =>
    ({ key, kind: 'operation', name, uses: [], icon, note, notifyAfterS });
  return {
    nodes: [
      { key: 'start', kind: 'start', name: 'When an order is approved', note: 'The order gets its own copy of this pipeline' },
      step('s1', 'Check and reserve material', 'material', 'Material and quantity come from the order'),
      step('s2', 'Machine the parts', 'machining', 'Machine and cell are picked when it’s scheduled'),
      step('s3', 'Inspect the first part', 'quality', 'CMM report · QC lead signs off'),
      step('s4', 'Outside finishing', 'outside', 'Process (anodize, plate, heat treat) comes from the order'),
      step('s5', 'Pack and ship', 'shipping', 'Carrier and address come from the order', null),
      { key: 'end', kind: 'end', name: 'Done — customer gets a shipping notice' },
    ],
    lines: [
      { from: 'start', to: 's1' }, { from: 's1', to: 's2' }, { from: 's2', to: 's3' },
      { from: 's3', to: 's4' }, { from: 's4', to: 's5' }, { from: 's5', to: 'end' },
    ],
  };
}

test('a picture, a line under the title and a notify time are checked as they come in', () => {
  const base = figma();
  const parsed = graphs.parse(base);
  assert.equal(parsed.ok, true, JSON.stringify(parsed));
  assert.deepEqual(
    parsed.nodes.map((node) => [node.key, node.icon, node.notifyAfterS]),
    [
      ['start', '', null],
      ['s1', 'material', 2 * DAY],
      ['s2', 'machining', 2 * DAY],
      ['s3', 'quality', 2 * DAY],
      ['s4', 'outside', 2 * DAY],
      ['s5', 'shipping', null],
      ['end', '', null],
    ],
  );
  assert.equal(parsed.nodes[0].note, 'The order gets its own copy of this pipeline');

  const changed = (key, change) => {
    const drawn = figma();
    Object.assign(drawn.nodes.find((node) => node.key === key), change);
    return graphs.parse(drawn).code;
  };
  assert.equal(changed('s1', { icon: 'rocket' }), 'node_icon_invalid');
  assert.equal(changed('s1', { note: 'x'.repeat(121) }), 'node_note_long');
  assert.equal(changed('s1', { notifyAfterS: 0 }), 'node_notify_invalid');
  assert.equal(changed('s1', { notifyAfterS: 1.5 }), 'node_notify_invalid');
  assert.equal(changed('s1', { notifyAfterS: '2' }), 'node_notify_invalid');
  assert.equal(changed('s1', { notifyAfterS: 91 * DAY }), 'node_notify_invalid');
  // Nothing waits at the Start or the End, so there is nothing to tell.
  assert.equal(changed('start', { notifyAfterS: DAY }), 'node_notify_kind');
  assert.equal(changed('end', { notifyAfterS: DAY }), 'node_notify_kind');
  // A choice made on the floor holds pieces until it is made.
  const decided = figma();
  decided.nodes.splice(4, 0, { key: 'ok', kind: 'decision', name: 'Passed?', decidedWhen: 'floor', notifyAfterS: DAY });
  assert.equal(graphs.parse(decided).ok, true);
});

test('the step facts are kept through a draft, publishing and the next draft', async () => {
  const ctx = await boot();
  const at = (id, rest = '') => `/api/process-stages/pipelines/${id}${rest}`;
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  const facts = (graph) => graph.nodes.map((node) => [node.key, node.icon, node.note, node.notifyAfterS]);
  try {
    let res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', { name: 'Machined part — standard', ...figma() });
    ok(res, 201);
    const id = res.body.pipeline.id;
    const drawn = facts(res.body.graph);
    assert.deepEqual(drawn[1], ['s1', 'material', 'Material and quantity come from the order', 2 * DAY]);
    assert.deepEqual(drawn[5], ['s5', 'shipping', 'Carrier and address come from the order', null]);
    assert.deepEqual(res.body.graph.problems, []);

    res = await ctx.call('POST', at(id, '/publish'), { expectedRevision: res.body.graph.revision });
    ok(res);
    assert.deepEqual(facts(res.body.graph), drawn, 'publishing keeps them');

    // The next draft starts as a copy of the published one, facts and all.
    res = await ctx.call('POST', at(id, '/draft'));
    ok(res);
    assert.equal(res.body.graph.version, 2);
    assert.deepEqual(facts(res.body.graph), drawn);

    // A change to one step's time is the draft's alone.
    const next = figma();
    next.nodes.find((node) => node.key === 's2').notifyAfterS = 6 * 3600;
    res = await ctx.call('PUT', at(id, '/draft'), { ...next, expectedRevision: res.body.graph.revision });
    ok(res);
    assert.equal(res.body.graph.nodes.find((node) => node.key === 's2').notifyAfterS, 6 * 3600);
    res = await ctx.call('GET', at(id, '/graph?version=published'));
    ok(res);
    assert.equal(res.body.graph.nodes.find((node) => node.key === 's2').notifyAfterS, 2 * DAY);

    // Refused as it comes in, the draft left as it was.
    const bad = figma();
    bad.nodes.find((node) => node.key === 's3').icon = 'rocket';
    res = await ctx.call('PUT', at(id, '/draft'), bad);
    ok(res, 400);
    assert.equal(res.body.code, 'node_icon_invalid');
  } finally {
    await ctx.close();
  }
});

async function boot() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-stage-steps-'));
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
