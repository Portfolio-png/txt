const assert = require('node:assert/strict');
const http = require('node:http');
const path = require('node:path');
const test = require('node:test');
const { makeTempDir } = require('./helpers/temp-dir');

// Clear Data must reach the apps' replicas (owner, 2026-12-02: "after clearing
// the data, the data in the drop downs stays there … the dies are not deleted,
// the machines are not deleted").
//
// The server did delete them. The apps never heard: the wipe drops the
// changelog triggers and empties the changelog, whose ids are AUTOINCREMENT, so
// a replica caught up to head N found only the few rows re-seeded at N+1… and
// kept every die, machine and client it had. Now the wipe leaves a hole at N+1
// — which the client's catch-up reads as pruned history and answers with a
// fresh copy — holds the live push while it runs, and tells and closes every
// open event stream.

function listen(app) {
  return new Promise((resolve, reject) => {
    const server = http.createServer(app);
    server.listen(0, '127.0.0.1', () => resolve({ server, port: server.address().port }));
    server.on('error', reject);
  });
}

async function boot() {
  const tempDir = makeTempDir('paper-workspace-reset-');
  process.env.DB_PATH = path.join(tempDir, 'paper.db');
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'reset@example.test';
  process.env.PAPER_SUPER_ADMIN_PASSWORD = 'OwnerPass1234';
  delete require.cache[require.resolve('../server.js')];
  const backend = require('../server.js');
  await backend.resetAndSeedDemoData();
  const { server, port } = await listen(backend.app);
  const baseUrl = `http://127.0.0.1:${port}`;
  const login = await fetch(`${baseUrl}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: 'reset@example.test', password: 'OwnerPass1234' }),
  }).then((r) => r.json());
  assert.ok(login.token, 'expected a login token');
  return {
    backend,
    server,
    baseUrl,
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${login.token}` },
  };
}

function api(ctx, method, route, body) {
  return fetch(`${ctx.baseUrl}${route}`, {
    method,
    headers: ctx.headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  }).then(async (r) => ({ status: r.status, body: await r.json() }));
}

/// Opens the event stream and collects it until the server ends it.
async function openStream(ctx) {
  const response = await fetch(`${ctx.baseUrl}/api/events?since=0`, { headers: ctx.headers });
  assert.equal(response.status, 200);
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let text = '';
  const ended = (async () => {
    for (;;) {
      const { value, done } = await reader.read();
      if (done) return text;
      text += decoder.decode(value, { stream: true });
    }
  })();
  // Let the opening head message through before anything happens.
  await new Promise((resolve) => setTimeout(resolve, 100));
  return { ended, cancel: () => reader.cancel().catch(() => {}) };
}

test('Clear Data leaves a hole every replica takes a fresh copy from, and tells open streams', async (t) => {
  const ctx = await boot();
  t.after(() => new Promise((resolve) => ctx.server.close(resolve)));
  const { backend } = ctx;

  // What the dropdowns showed: a die and a machine.
  const die = await api(ctx, 'POST', '/api/dies', { toolCode: 'RESET-DIE', status: 'active', ownership: 'inHouse' });
  assert.ok([200, 201].includes(die.status), JSON.stringify(die.body));
  const machine = await api(ctx, 'POST', '/api/machines', { name: 'Reset press', assetId: 'RP-1', status: 'active' });
  assert.ok([200, 201].includes(machine.status), JSON.stringify(machine.body));
  await backend.drainChangelog();

  // A replica fully caught up: its cursor is the head.
  const cursor = (await api(ctx, 'GET', '/api/changes?since=0&limit=1')).body.head;
  assert.ok(cursor > 0);

  const stream = await openStream(ctx);
  t.after(stream.cancel);
  const pushed = [];
  const onChange = (event) => pushed.push(event);
  backend.changeEmitter.on('table-change', onChange);
  t.after(() => backend.changeEmitter.off('table-change', onChange));

  assert.equal((await api(ctx, 'POST', '/api/admin/clear-data')).status, 200);
  await backend.drainChangelog();

  // Nothing the wipe wrote was pushed row by row: a live app applying it would
  // move its cursor over the hole.
  assert.deepEqual(pushed, []);

  // The stream was told, then closed (so even a build that does not know the
  // event reconnects and catches up).
  const said = await Promise.race([
    stream.ended,
    new Promise((_, reject) => setTimeout(() => reject(new Error('stream was not closed')), 3000)),
  ]);
  assert.match(said, /"event":"workspace_reset"/);

  // The catch-up from that cursor: the next change it needs (cursor + 1) is
  // older than the oldest the server holds — the client's own rule for
  // "history pruned, take a fresh copy" (ReplicaCatchUp).
  const page = (await api(ctx, 'GET', `/api/changes?since=${cursor}`)).body;
  assert.ok(page.oldestAvailable > cursor + 1, JSON.stringify(page));
  assert.equal(page.changes[0].table_name, 'workspace');
  assert.equal(page.changes[0].event_type, 'DELETE');

  // And the fresh copy has no die, no machine.
  const bootstrap = (await api(ctx, 'GET', '/api/replica/bootstrap')).body;
  assert.deepEqual(bootstrap.lists.dies, []);
  assert.deepEqual(bootstrap.lists.machines, []);
  assert.ok(bootstrap.head >= page.oldestAvailable);

  // The live push is back on for what happens next.
  await api(ctx, 'POST', '/api/machines', { name: 'After press', assetId: 'AP-1', status: 'active' });
  await backend.drainChangelog();
  assert.ok(pushed.some((event) => event.table === 'machines'), JSON.stringify(pushed));
});

test('a second wipe leaves a second hole', async (t) => {
  const ctx = await boot();
  t.after(() => new Promise((resolve) => ctx.server.close(resolve)));
  assert.equal((await api(ctx, 'POST', '/api/admin/clear-data')).status, 200);
  const cursor = (await api(ctx, 'GET', '/api/changes?since=0&limit=1')).body.head;
  assert.equal((await api(ctx, 'POST', '/api/admin/clear-data')).status, 200);
  const page = (await api(ctx, 'GET', `/api/changes?since=${cursor}`)).body;
  assert.ok(page.oldestAvailable > cursor + 1, JSON.stringify(page));
});
