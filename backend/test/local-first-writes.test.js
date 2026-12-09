'use strict';

const assert = require('node:assert/strict');
const http = require('node:http');
const path = require('node:path');
const test = require('node:test');
const { makeTempDir } = require('./helpers/temp-dir');

// Docs/architecture/18-local-first-writes.md. A Mac saves at once and its queue
// sends later: the server must (1) say how far the changelog got with each
// write, so the queue knows when the replica holds it, and (2) record a queued
// write as happening when it was saved, not when it arrived.

async function boot() {
  const tempDir = makeTempDir('paper-local-first-');
  process.env.DB_PATH = path.join(tempDir, 'paper.db');
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'localfirst@example.test';
  process.env.PAPER_SUPER_ADMIN_PASSWORD = 'OwnerPass1234';
  delete require.cache[require.resolve('../server.js')];
  const backend = require('../server.js');
  await backend.resetAndSeedDemoData();
  const server = http.createServer(backend.app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const baseUrl = `http://127.0.0.1:${server.address().port}`;
  const login = await fetch(`${baseUrl}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: 'localfirst@example.test', password: 'OwnerPass1234' }),
  }).then((r) => r.json());
  const auth = { 'Content-Type': 'application/json', Authorization: `Bearer ${login.token}` };
  const call = (method, route, body, extra = {}) =>
    fetch(`${baseUrl}${route}`, {
      method,
      headers: { ...auth, ...extra },
      body: body === undefined ? undefined : JSON.stringify(body),
    }).then(async (r) => ({ status: r.status, headers: r.headers, body: await r.json() }));
  return { backend, server, call };
}

const settle = () => new Promise((resolve) => setTimeout(resolve, 150));

test('a write says how far the changelog got; a read does not', async (t) => {
  const { backend, server, call } = await boot();
  t.after(() => new Promise((resolve) => server.close(resolve)));

  const made = await call('POST', '/api/clients', { name: 'Acme' });
  assert.equal(made.status, 201);
  const changeId = Number(made.headers.get('x-paper-change-id'));
  assert.ok(Number.isInteger(changeId) && changeId > 0, `header was ${made.headers.get('x-paper-change-id')}`);
  const own = await backend.get(
    "SELECT MAX(id) AS id FROM changelog WHERE table_name = 'clients' AND record_id = ?",
    [made.body.client.id],
  );
  assert.ok(own.id <= changeId, 'the id covers the write itself');

  const refused = await call('POST', '/api/clients', { name: 'Acme' });
  assert.equal(refused.status, 409);
  assert.ok(refused.headers.get('x-paper-change-id'), 'a refusal carries one too');

  const read = await call('GET', '/api/clients');
  assert.equal(read.headers.get('x-paper-change-id'), null);

  // Production writes live outside /api, and are queued too (L29): the same
  // change id and the same idempotency, so a lost answer sent again is one
  // template, answered again — not a 500 that holds the queue for good.
  const tplKey = { 'X-Idempotency-Key': 'local-first-template-1' };
  const tpl = {
    id: 'tpl-local-first-1',
    name: 'Queued template',
    factoryId: 'f1',
    stageLabels: ['Input', 'Output'],
    laneLabels: ['Lane 1'],
    nodes: [{ id: 'n1', name: 'Input', processType: 'Input' }],
    flows: [],
  };
  const tplFirst = await call('POST', '/templates', tpl, tplKey);
  assert.equal(tplFirst.status, 201);
  assert.ok(tplFirst.headers.get('x-paper-change-id'), 'a production write says how far the changelog got');
  const tplAgain = await call('POST', '/templates', tpl, tplKey);
  assert.equal(tplAgain.status, 201);
  assert.equal(tplAgain.headers.get('idempotent-replayed'), 'true');
  assert.ok(tplAgain.headers.get('x-paper-change-id'));

  // A replay (the first answer was lost on the way) carries one too (L23).
  const key = { 'X-Idempotency-Key': 'local-first-replay-1' };
  const first = await call('POST', '/api/clients', { name: 'Replay Co' }, key);
  assert.equal(first.status, 201);
  const again = await call('POST', '/api/clients', { name: 'Replay Co' }, key);
  assert.equal(again.headers.get('idempotent-replayed'), 'true');
  assert.equal(again.status, 201);
  assert.deepEqual(again.body, first.body);
  assert.ok(
    Number(again.headers.get('x-paper-change-id')) >= Number(first.headers.get('x-paper-change-id')),
    `replay header was ${again.headers.get('x-paper-change-id')}`,
  );
});

test('a queued write is recorded when it was saved, not when it arrived', async (t) => {
  const { backend, server, call } = await boot();
  t.after(() => new Promise((resolve) => server.close(resolve)));

  const savedAt = new Date(Date.now() - 2 * 60 * 60 * 1000).toISOString();
  const made = await call('POST', '/api/clients', { name: 'Queued Co' }, { 'X-Paper-Occurred-At': savedAt });
  assert.equal(made.status, 201);
  await settle();
  const row = await backend.get(
    "SELECT created_at, details_json FROM entity_activity_log WHERE entity_type = 'clients' AND entity_id = ? AND action = 'created'",
    [String(made.body.client.id)],
  );
  assert.equal(row.created_at, savedAt);
  assert.ok(JSON.parse(row.details_json).receivedAt, 'when it arrived is kept beside it');

  // Nonsense, or a clock far ahead, is ignored: the server's own time.
  const ahead = new Date(Date.now() + 24 * 60 * 60 * 1000).toISOString();
  const other = await call('POST', '/api/clients', { name: 'Clock Ahead' }, { 'X-Paper-Occurred-At': ahead });
  await settle();
  const row2 = await backend.get(
    "SELECT created_at FROM entity_activity_log WHERE entity_type = 'clients' AND entity_id = ? AND action = 'created'",
    [String(other.body.client.id)],
  );
  assert.ok(Math.abs(Date.parse(row2.created_at) - Date.now()) < 60 * 1000);
});

test('a part\'s full record carries its raw plans and routes, and they announce the part', async (t) => {
  const { backend, server, call } = await boot();
  t.after(() => new Promise((resolve) => server.close(resolve)));

  const part = await backend.get('SELECT id FROM items ORDER BY id LIMIT 1');
  const die = (await call('POST', '/api/dies', { toolCode: 'LF-DIE', status: 'active', ownership: 'inHouse' })).body.die;
  assert.ok(die && die.id, 'a die');

  const empty = await call('GET', `/api/items/${part.id}`);
  assert.deepEqual(empty.body.item.dieRawPlans, []);
  assert.deepEqual(empty.body.item.routes, []);

  const head = async () => Number((await backend.get('SELECT MAX(id) AS id FROM changelog')).id);
  const announced = async (since) => (await backend.all(
    "SELECT record_id FROM changelog WHERE id > ? AND table_name = 'items'", [since],
  )).map((r) => Number(r.record_id));

  let since = await head();
  const plan = await call('PUT', `/api/items/${part.id}/die-raw-plans/${die.id}`, { baseline: { width: 120 } });
  assert.equal(plan.status, 200, JSON.stringify(plan.body));
  assert.ok((await announced(since)).includes(part.id), 'a raw plan saved is a change to the part');

  const stages = (await call('GET', '/api/process-stages')).body.stages;
  since = await head();
  const route = await call('POST', `/api/items/${part.id}/routes`, { steps: [stages[0].id, stages[1].id] });
  assert.equal(route.status, 200, JSON.stringify(route.body));
  assert.ok((await announced(since)).includes(part.id), 'a route saved is a change to the part');

  const full = (await call('GET', `/api/items/${part.id}`)).body.item;
  assert.deepEqual(full.dieRawPlans.map((p) => [p.dieId, p.baseline]), [[Number(die.id), { width: 120 }]]);
  assert.equal(full.routes.length, 1);
  assert.equal(full.routes[0].steps.length, 2);

  // The full list (the copy's first load) has them; the screens' list does not.
  const fullList = (await call('GET', '/api/items?full=1')).body.items;
  const inList = fullList.find((i) => i.id === part.id);
  assert.equal(inList.dieRawPlans.length, 1);
  assert.equal(inList.routes.length, 1);
  assert.ok('attachments' in inList, 'the record a save starts from');
  const short = (await call('GET', '/api/items')).body.items.find((i) => i.id === part.id);
  assert.equal(short.dieRawPlans, undefined);

  const boot1 = (await call('GET', '/api/replica/bootstrap?tables=items')).body;
  assert.equal(boot1.lists.items.find((i) => i.id === part.id).dieRawPlans.length, 1);
});

test('a save the server can never apply is refused, not failed (L31)', async (t) => {
  // The queue retries a 500 and stops at a refusal. A save that fails the same
  // way every time must therefore be a 4xx, or it holds every save behind it.
  const { backend, server, call } = await boot();
  t.after(() => new Promise((resolve) => server.close(resolve)));

  const noUnit = await call('POST', '/api/groups', { name: 'No unit group', groupType: 'item' });
  assert.equal(noUnit.status, 400, JSON.stringify(noUnit.body));
  assert.match(String(noUnit.body.error), /unit/i);

  const client = await call('POST', '/api/clients', { name: 'Deleted elsewhere' });
  assert.equal(client.status, 201);
  await backend.run('DELETE FROM clients WHERE id = ?', [client.body.client.id]);
  const orphan = await call('POST', `/api/clients/${client.body.client.id}/sub-contractors`, { name: 'Under a gone client' });
  assert.equal(orphan.status, 404, JSON.stringify(orphan.body));
  assert.equal(orphan.body.code, 'client_not_found');
});
