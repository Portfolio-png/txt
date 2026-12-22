'use strict';

// A pipeline drawn as a graph (doc 21, step 1; owner, 2026-12-19: "This is
// something that I've intuitively wanted the user to do and make for
// themselves"). Versions, drafts, publishing, and every rule a drawing must
// keep, all the server's. Today's lists become version 1 of each pipeline and
// New Order goes on taking them as it did.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const sqlite3 = require('sqlite3');

const graphs = require('../modules/process_routes/graphs');
const { createSchema } = require('../modules/process_routes/schema');
const createPipelines = require('../modules/process_routes/pipelines');

// -- the owner's batch, drawn ------------------------------------------------

const op = (key, name, extra = {}) => ({ key, kind: 'operation', name, uses: [], ...extra });
const line = (from, to, label = '') => ({ from, to, label });

/// Cutting 10,000 → split 6,000 / 3,000 / 1,000 → hold and a decision on the
/// floor / rework → merged → normal processing → assembly (doc 21).
function batch() {
  return {
    nodes: [
      { key: 'start', kind: 'start', name: 'Start' },
      op('cut', 'Cutting'),
      { key: 'split', kind: 'split', name: 'Batch split' },
      op('hold', 'Quality hold'),
      { key: 'dispo', kind: 'decision', name: 'Disposition', decidedWhen: 'floor' },
      op('reinspect', 'Re-inspection'),
      op('rework', 'Rework'),
      op('check', 'Final check'),
      { key: 'merge', kind: 'merge', name: 'Consolidate' },
      op('normal', 'Normal processing'),
      op('assembly', 'Assembly'),
      { key: 'end', kind: 'end', name: 'End product' },
    ],
    lines: [
      line('start', 'cut'),
      line('cut', 'split'),
      line('split', 'merge', 'Straight on'),
      line('split', 'hold', 'Hold'),
      line('split', 'rework', 'Rework'),
      line('hold', 'dispo'),
      line('dispo', 'merge', 'Release'),
      line('dispo', 'reinspect', 'Inspect again'),
      line('reinspect', 'merge'),
      line('rework', 'check'),
      line('check', 'merge'),
      line('merge', 'normal'),
      line('normal', 'assembly'),
      line('assembly', 'end'),
    ],
  };
}

/// [drawn] with a stage id for each stage node, as the server reads it.
function withStages(drawn, { repeatable = [] } = {}) {
  const ids = new Map();
  return {
    nodes: drawn.nodes.map((node) => {
      if (!graphs.namesStage(node)) return { ...node, stageId: null };
      const key = node.name.toLowerCase();
      if (!ids.has(key)) ids.set(key, ids.size + 1);
      return { ...node, stageId: ids.get(key), repeatable: repeatable.includes(node.name) };
    }),
    lines: drawn.lines,
  };
}

const codes = (drawn) => graphs.check(withStages(drawn)).map((problem) => problem.code).sort();

test('the owner\'s batch keeps every rule, and each broken rule is named on its node', () => {
  assert.deepEqual(graphs.check(withStages(batch())), []);

  const broken = (change) => {
    const drawn = batch();
    change(drawn);
    return drawn;
  };
  const drop = (drawn, from, to) => {
    drawn.lines = drawn.lines.filter((one) => !(one.from === from && one.to === to));
  };

  // No Start, and two Ends.
  assert.deepEqual(codes(broken((d) => {
    d.nodes = d.nodes.filter((node) => node.key !== 'start');
    d.lines = d.lines.filter((one) => one.from !== 'start');
  })), ['node_lines_in', 'start_count']);
  assert.ok(codes(broken((d) => {
    d.nodes.push({ key: 'end2', kind: 'end', name: 'End 2' });
    d.lines.push(line('normal', 'end2'));
  })).includes('end_count'));

  // A split with one way out is not a split; a stage with two ways out is
  // not a stage.
  let found = graphs.check(withStages(broken((d) => {
    drop(d, 'split', 'hold');
    drop(d, 'split', 'rework');
  })));
  assert.ok(found.some((problem) => problem.code === 'node_lines_out' && problem.node === 'split'));
  found = graphs.check(withStages(broken((d) => d.lines.push(line('cut', 'hold')))));
  assert.ok(found.some((problem) => problem.code === 'node_lines_out' && problem.node === 'cut'));

  // Every way out of a split or a decision is named, each name once.
  found = graphs.check(withStages(broken((d) => {
    d.lines.find((one) => one.from === 'dispo' && one.to === 'merge').label = '';
  })));
  assert.deepEqual(found.map((problem) => [problem.code, problem.node]), [['line_label_missing', 'dispo']]);
  assert.deepEqual(codes(broken((d) => {
    d.lines.find((one) => one.from === 'split' && one.to === 'rework').label = 'hold';
  })), ['line_label_twice']);

  // A node nothing leads to, and one that leads nowhere.
  found = graphs.check(withStages(broken((d) => {
    d.nodes.push(op('lost', 'Deburr'));
    d.lines.push(line('lost', 'merge'));
  })));
  assert.ok(found.some((problem) => problem.code === 'node_unreachable' && problem.node === 'lost'));
  found = graphs.check(withStages(broken((d) => {
    drop(d, 'check', 'merge');
  })));
  assert.ok(found.some((problem) => problem.code === 'node_dead_end' && problem.node === 'check'));

  // Pieces only go forward.
  found = graphs.check(withStages(broken((d) => {
    drop(d, 'reinspect', 'merge');
    d.lines.push(line('reinspect', 'hold'));
  })));
  assert.ok(found.some((problem) => problem.code === 'pipeline_loop'), JSON.stringify(found));

  // A stage once, unless the master says it repeats.
  const twice = broken((d) => {
    d.nodes.find((node) => node.key === 'check').name = 'Re-inspection';
  });
  assert.deepEqual(codes(twice), ['route_stage_repeated']);
  assert.deepEqual(graphs.check(withStages(twice, { repeatable: ['Re-inspection'] })), []);
});

test('what can never be drawn is refused before anything is kept', () => {
  const sent = (change) => {
    const drawn = batch();
    change(drawn);
    return graphs.parse(drawn).code;
  };
  assert.equal(graphs.parse({ nodes: 'x' }).code, 'graph_malformed');
  assert.equal(sent((d) => d.nodes.push({ key: 'cut', kind: 'operation', name: 'Again' })), 'node_key_twice');
  assert.equal(sent((d) => { d.nodes[1].key = 'a b'; }), 'node_key_invalid');
  assert.equal(sent((d) => { d.nodes[1].kind = 'wish'; }), 'node_kind_invalid');
  assert.equal(sent((d) => { d.nodes[4].decidedWhen = 'later'; }), 'decision_when_invalid');
  assert.equal(sent((d) => { d.nodes[1].name = ' '; }), 'node_name_required');
  assert.equal(sent((d) => { d.nodes[2].uses = [{ kind: 'other', name: 'Saw' }]; }), 'node_uses_kind');
  assert.equal(sent((d) => d.lines.push(line('cut', 'nowhere'))), 'line_node_missing');
  assert.equal(sent((d) => d.lines.push(line('cut', 'cut'))), 'line_self');
  assert.equal(sent((d) => d.lines.push(line('start', 'cut'))), 'line_twice');
  assert.equal(graphs.parse(batch()).ok, true);
});

test('a list with a main node becomes a graph and back, the same', () => {
  const flat = [
    { stageId: 1, name: 'Material processing', under: null, uses: [] },
    { stageId: 2, name: 'Machining', under: null, uses: [] },
    { stageId: 3, name: 'Turning', under: 1, uses: [{ kind: 'machine', id: 7, name: 'VMC 1' }] },
    { stageId: 4, name: 'Milling', under: 1, uses: [] },
    { stageId: 5, name: 'Polishing', under: null, uses: [{ kind: 'other', id: null, name: 'Buff' }] },
  ];
  const drawn = graphs.listToGraph(flat);
  assert.deepEqual(
    drawn.nodes.map((node) => `${node.key}:${node.kind}`),
    ['start:start', 'n1:operation', 'n2:decision', 'n3:operation', 'n4:operation', 'm2:merge', 'n5:operation', 'end:end'],
  );
  assert.equal(drawn.nodes.find((node) => node.key === 'n2').decidedWhen, 'order');
  const names = new Map(flat.map((step) => [step.stageId, step.name]));
  const read = {
    nodes: drawn.nodes.map((node) => ({ ...node, name: node.stageId ? names.get(node.stageId) : node.name })),
    lines: drawn.lines,
  };
  assert.deepEqual(graphs.check({ ...read, nodes: read.nodes.map((node) => ({ ...node, repeatable: false })) }), []);
  const list = graphs.graphToList(read);
  assert.deepEqual(
    list.map((stage) => [stage.seq, stage.name, stage.options.map((one) => `${one.seq} ${one.name}`)]),
    [[1, 'Material processing', []], [2, 'Machining', ['3 Turning', '4 Milling']], [5, 'Polishing', []]],
  );
  assert.deepEqual(list[1].options[0].uses, [{ kind: 'machine', id: 7, name: 'VMC 1' }]);

  // A split, or a decision made on the floor, is not a list New Order takes.
  assert.equal(graphs.graphToList(withStages(batch())), null);
  const floor = { ...read, nodes: read.nodes.map((node) => (node.key === 'n2' ? { ...node, decidedWhen: 'floor' } : node)) };
  assert.equal(graphs.graphToList(floor), null);
});

// -- the lists kept before graphs ---------------------------------------------

function memoryDb() {
  const db = new sqlite3.Database(':memory:');
  const run = (sql, params = []) =>
    new Promise((resolve, reject) =>
      db.run(sql, params, function done(error) {
        if (error) reject(error);
        else resolve({ lastID: this.lastID, changes: this.changes });
      }),
    );
  const all = (sql, params = []) =>
    new Promise((resolve, reject) => db.all(sql, params, (error, rows) => (error ? reject(error) : resolve(rows))));
  const get = (sql, params = []) =>
    new Promise((resolve, reject) => db.get(sql, params, (error, row) => (error ? reject(error) : resolve(row))));
  return { db, run, all, get };
}

test('each pipeline kept as a list becomes its version 1, published, once', async () => {
  const { db, run, all, get } = memoryDb();
  try {
    await run(`CREATE TABLE process_stages (
      id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT NOT NULL UNIQUE, name TEXT NOT NULL,
      position INTEGER NOT NULL DEFAULT 0, repeatable INTEGER NOT NULL DEFAULT 0,
      active INTEGER NOT NULL DEFAULT 1, created_at TEXT, updated_at TEXT)`);
    await createSchema({ run, all });
    for (const [id, name] of [[1, 'Material processing'], [2, 'Machining'], [3, 'Turning'], [4, 'Milling'], [5, 'Polishing']]) {
      await run('INSERT INTO process_stages (id, code, name) VALUES (?, ?, ?)', [id, name.toLowerCase().replace(/ /g, '-'), name]);
    }
    const stamp = '2026-12-18T10:00:00.000Z';
    await run(
      "INSERT INTO stage_pipelines (id, name, is_default, created_at, updated_at) VALUES (1, 'Shafts', 1, ?, ?)",
      [stamp, stamp],
    );
    for (const [seq, stageId, parent] of [[1, 1, null], [2, 2, null], [3, 3, 2], [4, 4, 2], [5, 5, null]]) {
      await run('INSERT INTO stage_pipeline_steps (pipeline_id, seq, stage_id, parent_seq) VALUES (1, ?, ?, ?)', [seq, stageId, parent]);
    }
    await run("INSERT INTO stage_pipeline_uses VALUES (1, 3, 1, 'machine', 7, 'VMC 1')");
    await run("INSERT INTO stage_pipeline_uses VALUES (1, 5, 1, 'other', NULL, 'Buff')");

    await createSchema({ run, all });
    await createSchema({ run, all });
    const versions = await all('SELECT version, status, published_at FROM stage_pipeline_versions WHERE pipeline_id = 1');
    assert.deepEqual(versions, [{ version: 1, status: 'published', published_at: stamp }], 'once only');

    const pipelines = createPipelines({
      get,
      all,
      run,
      createStage: async () => ({}),
      validateRouteSteps: () => ({ ok: true }),
      machines: async () => [{ id: 7, name: 'VMC 1', status: 'active' }],
    });
    const [shafts] = await pipelines.list();
    assert.equal(shafts.shape, 'list');
    assert.equal(shafts.version, 1);
    assert.deepEqual(
      shafts.stages.map((stage) => [stage.seq, stage.name, stage.uses.map((use) => use.name), stage.options.map((one) => one.name)]),
      [[1, 'Material processing', [], []], [2, 'Machining', [], ['Turning', 'Milling']], [5, 'Polishing', ['Buff'], []]],
    );
    assert.deepEqual(shafts.stages[1].options[0].uses, [{ kind: 'machine', id: 7, name: 'VMC 1', gone: false }]);
    const drawn = await pipelines.graph(1);
    assert.deepEqual(drawn.graph.problems, []);
    assert.equal(drawn.graph.status, 'published');
    assert.equal(await get("SELECT COUNT(*) AS n FROM stage_pipeline_nodes WHERE kind = 'merge'").then((row) => row.n), 1);
  } finally {
    db.close();
  }
});

// -- over the wire -----------------------------------------------------------

async function boot() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-stage-graphs-'));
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

test('a pipeline is drawn as a draft, checked, published as a version, and changed only as the next one', async () => {
  const ctx = await boot();
  const at = (id, rest = '') => `/api/process-stages/pipelines/${id}${rest}`;
  const ok = (res, status = 200) => assert.equal(res.status, status, JSON.stringify(res.body));
  try {
    const vmc = Number(
      (await ctx.call('POST', '/api/machines', { name: 'VMC 1', assetId: 'VMC 1', status: 'active' })).body.machine?.id,
    );
    const listed = async (id) =>
      (await ctx.call('GET', '/api/process-stages/pipelines')).body.pipelines.find((one) => one.id === id);

    // Made to be drawn: Start then End, nothing published.
    let res = await ctx.call('POST', '/api/process-stages/pipelines/drawn', { name: 'Batch' });
    ok(res, 201);
    const id = res.body.pipeline.id;
    assert.deepEqual(res.body.graph.nodes.map((node) => node.kind), ['start', 'end']);
    assert.equal(res.body.graph.status, 'draft');
    assert.deepEqual(await listed(id).then((one) => [one.shape, one.hasDraft, one.version, one.stages]), ['none', true, null, []]);

    // A draft may break rules while it is drawn: each one is answered.
    const broken = batch();
    broken.lines = broken.lines.filter((one) => one.from !== 'check');
    broken.nodes.find((node) => node.key === 'cut').uses = [{ kind: 'machine', id: vmc }];
    res = await ctx.call('PUT', at(id, '/draft'), { ...broken, expectedRevision: 1 });
    ok(res);
    assert.equal(res.body.graph.revision, 2);
    assert.deepEqual(res.body.graph.problems.map((problem) => [problem.code, problem.node]), [
      ['node_lines_out', 'check'],
      ['node_dead_end', 'rework'],
      ['node_dead_end', 'check'],
    ]);
    assert.deepEqual(res.body.graph.nodes.find((node) => node.key === 'cut').uses, [
      { kind: 'machine', id: vmc, name: 'VMC 1', gone: false },
    ]);
    res = await ctx.call('POST', at(id, '/publish'), { expectedRevision: 2 });
    ok(res, 422);
    assert.equal(res.body.code, 'pipeline_invalid');
    assert.equal(res.body.problems.length, 3);

    // Two people drawing at once: the one behind is told, not overwritten.
    res = await ctx.call('PUT', at(id, '/draft'), { ...batch(), expectedRevision: 1 });
    ok(res, 409);
    assert.equal(res.body.code, 'draft_changed');
    // Never drawable at all: refused, the draft as it was.
    res = await ctx.call('PUT', at(id, '/draft'), { ...batch(), lines: [line('start', 'nowhere')] });
    assert.equal(res.body.code, 'line_node_missing');
    // A machine that is not there.
    const ghost = batch();
    ghost.nodes.find((node) => node.key === 'cut').uses = [{ kind: 'machine', id: 9999 }];
    res = await ctx.call('PUT', at(id, '/draft'), ghost);
    assert.equal(res.body.code, 'machine_not_found');

    res = await ctx.call('PUT', at(id, '/draft'), { ...batch(), expectedRevision: 2 });
    ok(res);
    assert.deepEqual(res.body.graph.problems, []);
    res = await ctx.call('POST', at(id, '/publish'), { expectedRevision: 3 });
    ok(res);
    assert.equal(res.body.graph.status, 'published');
    assert.equal(res.body.graph.version, 1);
    // New Order takes a split since the floor keeps lots (doc 21 P4).
    assert.deepEqual(
      await listed(id).then((one) => [one.shape, one.hasDraft, one.version, one.forOrders, one.lots]),
      ['graph', false, 1, true, true],
    );
    const cRes = await ctx.call('POST', '/api/clients', { name: 'Precision Auto' });
    const clientId = cRes.body.client?.id || cRes.body.id;
    const take = (orderNo, pipelineId) =>
      ctx.call('POST', '/api/work-orders/intake', {
        clientId, orderNo, parts: [{ partName: orderNo, quantity: 4, pipelineId }],
      });
    res = await take('G-1', id);
    ok(res);
    assert.ok(res.body.workOrders[0].lots, 'its pieces are kept as lots');

    // The default one, kept as a list: changed only as its next version.
    const standard = (await ctx.call('GET', '/api/process-stages/pipelines')).body.pipelines.find((one) => one.isDefault);
    assert.equal(standard.shape, 'list');
    assert.equal(standard.version, 1);
    res = await take('G-2', standard.id);
    ok(res);
    const order = res.body.workOrders[0];
    const before = order.stages.map((stage) => stage.name);

    res = await ctx.call('POST', at(standard.id, '/draft'));
    ok(res);
    assert.equal(res.body.created, true);
    assert.equal(res.body.graph.version, 2);
    const copy = res.body.graph;
    res = await ctx.call('POST', at(standard.id, '/draft'));
    assert.equal(res.body.created, false, 'the draft there is');
    // The list screen does not write over a draft being drawn.
    res = await ctx.call('PUT', at(standard.id), { name: standard.name, stages: ['Turning'] });
    ok(res, 409);
    assert.equal(res.body.code, 'pipeline_has_draft');

    // The one new orders use may be drawn with a split too.
    const split = {
      nodes: [
        ...copy.nodes.filter((node) => node.kind !== 'end').map(({ key, kind, name, decidedWhen, uses }) => ({
          key, kind, name, decidedWhen, uses: uses.map((use) => ({ kind: use.kind, id: use.id, name: use.name })),
        })),
        { key: 'split', kind: 'split', name: 'Split' },
        op('a', 'Anodising'),
        op('b', 'Painting'),
        { key: 'merge', kind: 'merge', name: '' },
        { key: 'end', kind: 'end', name: 'End product' },
      ],
      lines: [
        ...copy.lines.filter((one) => one.to !== 'end'),
        line(copy.lines.find((one) => one.to === 'end').from, 'split'),
        line('split', 'a', 'Some'),
        line('split', 'b', 'Others'),
        line('a', 'merge'),
        line('b', 'merge'),
        line('merge', 'end'),
      ],
    };
    res = await ctx.call('PUT', at(standard.id, '/draft'), split);
    ok(res);
    assert.deepEqual(res.body.graph.problems, []);

    // Thrown away: the list screen saves again, as the next version.
    res = await ctx.call('DELETE', at(standard.id, '/draft'));
    ok(res);
    res = await ctx.call('PUT', at(standard.id), { name: standard.name, stages: standard.stages.map((stage) => stage.name) });
    ok(res);
    assert.equal(res.body.pipeline.version, 1, 'nothing changed: no new version');
    res = await ctx.call('PUT', at(standard.id), { name: standard.name, stages: ['Turning', 'Polishing'] });
    ok(res);
    assert.equal(res.body.pipeline.version, 2, 'a draft thrown away never was a version');
    res = await ctx.call('GET', at(standard.id, '/versions'));
    assert.deepEqual(res.body.versions.map((one) => `${one.version} ${one.status}`), ['2 published', '1 retired']);
    res = await ctx.call('GET', at(standard.id, '/graph?version=1'));
    ok(res);
    assert.equal(res.body.graph.status, 'retired');
    assert.equal(res.body.graph.nodes.filter((node) => node.kind === 'operation').length, standard.stages.length);

    // The order taken on version 1 keeps its stages.
    const now = (await ctx.call('GET', `/api/work-orders/${order.id}`)).body.workOrder;
    assert.deepEqual(now.stages.map((stage) => stage.name), before);

    // A name alone: no version.
    res = await ctx.call('PUT', at(id, '/name'), { name: 'Batch of ten thousand' });
    ok(res);
    assert.equal(res.body.pipeline.name, 'Batch of ten thousand');
    assert.equal(res.body.pipeline.version, 1);
    res = await ctx.call('PUT', at(id, '/name'), { name: standard.name });
    assert.equal(res.body.code, 'pipeline_exists');
  } finally {
    await ctx.close();
  }
});
