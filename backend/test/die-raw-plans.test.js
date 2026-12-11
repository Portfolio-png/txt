const assert = require('node:assert/strict');
const http = require('node:http');
const path = require('node:path');
const test = require('node:test');
const { makeTempDir } = require('./helpers/temp-dir');

// Raw material per die (owner, 2026-11-25): "one item has many dies — every
// die creates new raw material data". A plan per (part, die), beside the
// part's own.

function listen(app) {
  return new Promise((resolve, reject) => {
    const server = http.createServer(app);
    server.listen(0, '127.0.0.1', () => resolve({ server, port: server.address().port }));
    server.on('error', reject);
  });
}

async function boot() {
  const tempDir = makeTempDir('paper-die-plans-');
  process.env.DB_PATH = path.join(tempDir, 'paper.db');
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'dieplans@example.test';
  process.env.PAPER_SUPER_ADMIN_PASSWORD = 'OwnerPass1234';
  delete require.cache[require.resolve('../server.js')];
  const backend = require('../server.js');
  await backend.resetAndSeedDemoData();
  const { server, port } = await listen(backend.app);
  const baseUrl = `http://127.0.0.1:${port}`;
  const login = await fetch(`${baseUrl}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: 'dieplans@example.test', password: 'OwnerPass1234' }),
  }).then((r) => r.json());
  assert.ok(login.token);
  return {
    backend,
    server,
    baseUrl,
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${login.token}` },
  };
}

function api(ctx, method, route, body, headers = ctx.headers) {
  return fetch(`${ctx.baseUrl}${route}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  }).then(async (r) => ({ status: r.status, body: await r.json() }));
}

test('each die a part is made on keeps its own raw plan', async (t) => {
  const ctx = await boot();
  t.after(() => new Promise((resolve) => ctx.server.close(resolve)));
  const group = await ctx.backend.get("SELECT id, unit_id FROM groups WHERE system_key IS NULL AND group_type = 'item' LIMIT 1");
  const part = await ctx.backend.saveItem({ name: 'Patti', groupId: group.id, unitId: group.unit_id });
  const oldDie = (await api(ctx, 'POST', '/api/dies', { toolCode: 'PT-2014', status: 'active', ownership: 'inHouse' })).body.die;
  const newDie = (await api(ctx, 'POST', '/api/dies', { toolCode: 'PT-2024', status: 'active', ownership: 'inHouse' })).body.die;

  const empty = await api(ctx, 'GET', `/api/items/${part.id}/die-raw-plans`);
  assert.equal(empty.status, 200);
  assert.deepEqual(empty.body.plans, []);

  const strip = { lastForm: 'strip', formChosen: true, forms: { strip: { widthNm: 120000000 } } };
  const sheet = { lastForm: 'sheet', formChosen: true, sheetWidthInches: 48 };
  assert.equal((await api(ctx, 'PUT', `/api/items/${part.id}/die-raw-plans/${oldDie.id}`, { baseline: sheet })).status, 200);
  const saved = await api(ctx, 'PUT', `/api/items/${part.id}/die-raw-plans/${newDie.id}`, { baseline: strip });
  assert.equal(saved.status, 200, JSON.stringify(saved.body));
  assert.deepEqual(saved.body.plan.baseline, strip);

  // Written again: replaced, not added.
  const again = { ...strip, forms: { strip: { widthNm: 125000000 } } };
  await api(ctx, 'PUT', `/api/items/${part.id}/die-raw-plans/${newDie.id}`, { baseline: again });

  const listed = await api(ctx, 'GET', `/api/items/${part.id}/die-raw-plans`);
  assert.deepEqual(
    listed.body.plans.map((p) => [p.dieId, p.baseline.lastForm]),
    [[Number(oldDie.id), 'sheet'], [Number(newDie.id), 'strip']],
  );
  assert.equal(listed.body.plans[1].baseline.forms.strip.widthNm, 125000000);

  // The part's own plan is untouched by any of it.
  const row = await ctx.backend.get('SELECT pen_paper_baseline FROM items WHERE id = ?', [part.id]).catch(() => null);
  if (row) assert.ok(!String(row.pen_paper_baseline || '').includes('125000000'));

  // Refused: a die that does not exist, no plan, a part that does not exist.
  assert.equal((await api(ctx, 'PUT', `/api/items/${part.id}/die-raw-plans/999999`, { baseline: strip })).status, 404);
  assert.equal((await api(ctx, 'PUT', `/api/items/${part.id}/die-raw-plans/${newDie.id}`, {})).status, 400);
  assert.equal((await api(ctx, 'GET', '/api/items/999999/die-raw-plans')).status, 404);
  assert.equal((await api(ctx, 'GET', `/api/items/${part.id}/die-raw-plans`, undefined, {})).status, 401);

  // A part deleted takes its die plans with it.
  await api(ctx, 'DELETE', `/api/items/${part.id}`);
  assert.equal((await ctx.backend.get('SELECT COUNT(*) AS n FROM item_die_raw_plans WHERE item_id = ?', [part.id])).n, 0);
});

// Production reads the die's plan (owner, 2026-12-04): Master Data for a part
// answers from the plan of the die its active route names.
test('Master Data reads the plan of the die the active route names', async (t) => {
  const ctx = await boot();
  t.after(() => new Promise((resolve) => ctx.server.close(resolve)));
  const group = await ctx.backend.get("SELECT id, unit_id FROM groups WHERE system_key IS NULL AND group_type = 'item' LIMIT 1");
  const part = await ctx.backend.saveItem({ name: 'Route Patti', groupId: group.id, unitId: group.unit_id });
  const oldDie = (await api(ctx, 'POST', '/api/dies', { toolCode: 'RP-2014', status: 'active', ownership: 'inHouse' })).body.die;
  const newDie = (await api(ctx, 'POST', '/api/dies', { toolCode: 'RP-2024', status: 'active', ownership: 'inHouse' })).body.die;
  const resolve = () => api(ctx, 'GET', `/api/items/${part.id}/master-data/resolve?pipelineId=pl-route`);

  await api(ctx, 'PUT', `/api/items/${part.id}/die-raw-plans/${oldDie.id}`, { baseline: { inputKg: 300 } });
  const one = await resolve();
  assert.equal(one.status, 200, JSON.stringify(one.body));
  assert.equal(one.body.source, 'die', 'the only planned die answers');
  assert.equal(one.body.dieSource, 'only');
  assert.equal(one.body.baseline.inputKg, 300);

  await api(ctx, 'PUT', `/api/items/${part.id}/die-raw-plans/${newDie.id}`, { baseline: { inputKg: 400 } });
  const two = await resolve();
  assert.notEqual(two.body.source, 'die', 'two planned dies, no route: not guessed');
  assert.deepEqual(two.body.dieChoices, [Number(oldDie.id), Number(newDie.id)]);

  const stages = (await api(ctx, 'GET', '/api/process-stages')).body.stages;
  const stage = (code) => stages.find((s) => s.code === code).id;
  const route = await api(ctx, 'POST', `/api/items/${part.id}/routes`, {
    steps: [{ stageId: stage('die'), dieId: newDie.id }, { stageId: stage('delivery') }],
  });
  assert.equal(route.status, 200, JSON.stringify(route.body));

  const routed = await resolve();
  assert.equal(routed.body.source, 'die');
  assert.equal(routed.body.dieSource, 'route');
  assert.equal(routed.body.dieId, Number(newDie.id));
  assert.equal(routed.body.baseline.inputKg, 400);

  // Asked for by name, the other die's plan.
  const asked = await api(ctx, 'GET', `/api/items/${part.id}/master-data/resolve?pipelineId=pl-route&dieId=${oldDie.id}`);
  assert.equal(asked.body.dieSource, 'asked');
  assert.equal(asked.body.baseline.inputKg, 300);
});

// One die, two parts (2026-12-11): a die made for one part is picked on
// another. The die is shared; what each part is cut from on it is not.
test('two parts on one die keep their links and their own raw plans', async (t) => {
  const ctx = await boot();
  t.after(() => new Promise((resolve) => ctx.server.close(resolve)));
  const sample = (await api(ctx, 'GET', '/api/items')).body.items[0];
  const die = (await api(ctx, 'POST', '/api/dies', { toolCode: 'SHARED-1', status: 'active', ownership: 'inHouse' })).body.die;
  const dieId = Number(die.id);
  const base = { groupId: sample.groupId, unitId: sample.unitId };

  // Part A is made with the die, and its raw material is typed.
  const a = (await api(ctx, 'POST', '/api/items', { ...base, name: 'Shared A', displayName: 'Shared A', dieIds: [String(dieId)] })).body.item;
  const planA = { lastForm: 'sheet', formChosen: true, sheetWidthInches: 48 };
  assert.equal((await api(ctx, 'PUT', `/api/items/${a.id}/die-raw-plans/${dieId}`, { baseline: planA })).status, 200);

  // Part B is made without it, then the SAME die is put on it — the way the
  // sheet does it: the part's own die list, replaced whole.
  const made = await api(ctx, 'POST', '/api/items', { ...base, name: 'Shared B', displayName: 'Shared B' });
  assert.equal(made.status, 201, JSON.stringify(made.body));
  const b = made.body.item;
  const linked = await api(ctx, 'PATCH', `/api/items/${b.id}`, { ...base, name: 'Shared B', displayName: 'Shared B', dieIds: [String(dieId)] });
  assert.equal(linked.status, 200, JSON.stringify(linked.body));

  // Both parts are on the die; B's link did not take A's.
  const links = await ctx.backend.all('SELECT item_id FROM item_dies WHERE die_id = ? ORDER BY item_id', [dieId]);
  assert.deepEqual(links.map((row) => row.item_id), [a.id, b.id].sort((x, y) => x - y));
  for (const part of [a, b]) {
    const read = (await api(ctx, 'GET', `/api/items/${part.id}`)).body.item;
    assert.deepEqual(read.dies.map((d) => Number(d.id)), [dieId], `part ${part.id} lost the die`);
  }

  // B starts with no raw material for the die: A's is not B's.
  assert.deepEqual((await api(ctx, 'GET', `/api/items/${b.id}/die-raw-plans`)).body.plans, []);
  assert.deepEqual((await api(ctx, 'GET', `/api/items/${b.id}`)).body.item.dieRawPlans, []);

  // B's own is typed. Each part reads back only its own, from every door.
  const planB = { lastForm: 'strip', formChosen: true, forms: { strip: { widthNm: 120000000 } } };
  const saved = await api(ctx, 'PUT', `/api/items/${b.id}/die-raw-plans/${dieId}`, { baseline: planB });
  assert.equal(saved.status, 200, JSON.stringify(saved.body));
  assert.equal(saved.body.plan.itemId, b.id);
  const expected = [[a, planA], [b, planB]];
  for (const [part, plan] of expected) {
    const listed = (await api(ctx, 'GET', `/api/items/${part.id}/die-raw-plans`)).body.plans;
    assert.deepEqual(listed.map((p) => [p.itemId, p.dieId, p.baseline]), [[part.id, dieId, plan]]);
    const one = (await api(ctx, 'GET', `/api/items/${part.id}`)).body.item.dieRawPlans;
    assert.deepEqual(one.map((p) => [p.itemId, p.dieId, p.baseline]), [[part.id, dieId, plan]]);
  }
  const full = (await api(ctx, 'GET', '/api/items?full=1')).body.items;
  for (const [part, plan] of expected) {
    const inList = full.find((item) => item.id === part.id);
    assert.deepEqual(inList.dieRawPlans.map((p) => [p.itemId, p.dieId, p.baseline]), [[part.id, dieId, plan]]);
  }
  const rows = await ctx.backend.all('SELECT item_id, baseline_json FROM item_die_raw_plans WHERE die_id = ? ORDER BY item_id', [dieId]);
  assert.equal(rows.length, 2);

  // The die comes off B: A keeps its link and its plan.
  const off = await api(ctx, 'PATCH', `/api/items/${b.id}`, { ...base, name: 'Shared B', displayName: 'Shared B', dieIds: [] });
  assert.equal(off.status, 200, JSON.stringify(off.body));
  assert.deepEqual((await api(ctx, 'GET', `/api/items/${a.id}`)).body.item.dies.map((d) => Number(d.id)), [dieId]);
  assert.deepEqual(
    (await api(ctx, 'GET', `/api/items/${a.id}/die-raw-plans`)).body.plans.map((p) => p.baseline),
    [planA],
  );
});
