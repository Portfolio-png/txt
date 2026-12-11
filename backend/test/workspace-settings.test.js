'use strict';

// The workspace type (doc 19): which kind of factory a client SQLite
// database serves. Provisioned per database (via WORKSPACE_MODE on boot or
// scripts/set-workspace-mode.js), read-only for the app (at sign-in and
// GET /api/workspace), and never toggled from a client UI.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

async function boot({ envMode } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-workspace-'));
  const dbPath = path.join(dir, 'paper.db');
  process.env.DB_PATH = dbPath;
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'owner@paper.test';
  process.env.PAPER_SUPER_ADMIN_PASSWORD = 'OwnerPass1234';
  if (envMode !== undefined) {
    process.env.WORKSPACE_MODE = envMode;
  } else {
    delete process.env.WORKSPACE_MODE;
  }
  delete require.cache[require.resolve('../server.js')];
  const backend = require('../server.js');
  await backend.resetAndSeedDemoData('scenario_a');
  const server = http.createServer(backend.app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const baseUrl = `http://127.0.0.1:${server.address().port}`;
  const signIn = async (email, password) => {
    const response = await fetch(`${baseUrl}/api/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email, password }),
    });
    return { status: response.status, body: await response.json() };
  };
  const as = (token) => async (method, route, body) => {
    const response = await fetch(`${baseUrl}${route}`, {
      method,
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    return { status: response.status, body: await response.json() };
  };
  const owner = await signIn('owner@paper.test', 'OwnerPass1234');
  assert.equal(owner.status, 200, JSON.stringify(owner.body));
  const close = async () => {
    delete process.env.WORKSPACE_MODE;
    await new Promise((resolve) => server.close(resolve));
    fs.rmSync(dir, { recursive: true, force: true });
  };
  return { backend, baseUrl, dbPath, signIn, as, owner, call: as(owner.body.token), close };
}

test('a database nobody has configured defaults to manufacturing and carries a stable dbId', async (t) => {
  const ctx = await boot();
  t.after(ctx.close);

  const ws = ctx.owner.body.workspace;
  assert.equal(ws.mode, 'manufacturing');
  assert.equal(ws.version, 0);
  assert.equal(ws.updatedAt, null);
  assert.deepEqual(ws.flags, {});
  assert.match(ws.dbId, /^db_[0-9a-f]{16}$/);

  const read = await ctx.call('GET', '/api/workspace');
  assert.equal(read.status, 200);
  assert.deepEqual(read.body.workspace, ws);

  const me = await ctx.call('GET', '/api/auth/me');
  assert.deepEqual(me.body.workspace, ws);

  // Re-initializing the same database keeps the exact same dbId.
  await ctx.backend.initDb();
  const afterReboot = await ctx.call('GET', '/api/workspace');
  assert.equal(afterReboot.body.workspace.dbId, ws.dbId);
});

test('two separate databases on the same server get distinct dbIds', async (t) => {
  const ctxA = await boot();
  const dbIdA = ctxA.owner.body.workspace.dbId;
  await ctxA.close();

  const ctxB = await boot({ envMode: 'cnc' });
  t.after(ctxB.close);
  const dbIdB = ctxB.owner.body.workspace.dbId;

  assert.notEqual(dbIdA, dbIdB);
  assert.equal(ctxB.owner.body.workspace.mode, 'cnc');
});

test('WORKSPACE_MODE=cnc configures the database at boot without changing existing data', async (t) => {
  const ctx = await boot({ envMode: 'cnc' });
  t.after(ctx.close);

  assert.equal(ctx.owner.body.workspace.mode, 'cnc');
  assert.equal(ctx.owner.body.workspace.version, 1);

  const read = await ctx.call('GET', '/api/workspace');
  assert.equal(read.status, 200);
  assert.equal(read.body.workspace.mode, 'cnc');

  // If WORKSPACE_MODE is omitted on a later boot, the DB keeps what was stored.
  delete process.env.WORKSPACE_MODE;
  await ctx.backend.initDb();
  const readAgain = await ctx.call('GET', '/api/workspace');
  assert.equal(readAgain.body.workspace.mode, 'cnc');
});

test('an invalid WORKSPACE_MODE refuses to boot instead of guessing manufacturing', async (t) => {
  const ctx = await boot();
  t.after(ctx.close);

  process.env.WORKSPACE_MODE = 'bakery';
  await assert.rejects(
    () => ctx.backend.initDb(),
    /Invalid WORKSPACE_MODE="bakery"/,
  );
  delete process.env.WORKSPACE_MODE;
});

test('client apps cannot mutate workspace mode over HTTP (PUT /api/workspace is not exposed)', async (t) => {
  const ctx = await boot();
  t.after(ctx.close);

  const res = await fetch(`${ctx.baseUrl}/api/workspace`, {
    method: 'PUT',
    headers: {
      Authorization: `Bearer ${ctx.owner.body.token}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ mode: 'cnc' }),
  });
  assert.equal(res.status, 404);
  assert.equal((await ctx.call('GET', '/api/workspace')).body.workspace.mode, 'manufacturing');
});

test('set-workspace-mode.js sets a database file directly for operator provisioning', async (t) => {
  const ctx = await boot();
  t.after(ctx.close);

  const scriptPath = path.join(__dirname, '..', 'scripts', 'set-workspace-mode.js');
  const out = execFileSync(process.execPath, [scriptPath, '--db', ctx.dbPath, '--mode', 'cnc'], {
    encoding: 'utf8',
  });
  const parsed = JSON.parse(out);
  assert.equal(parsed.workspace.mode, 'cnc');
  assert.equal(parsed.workspace.dbId, ctx.owner.body.workspace.dbId);

  const read = await ctx.call('GET', '/api/workspace');
  assert.equal(read.body.workspace.mode, 'cnc');
});

test('an existing database gains workspace_settings at start, with its data untouched', async (t) => {
  const ctx = await boot();
  t.after(ctx.close);
  const itemsBefore = (await ctx.backend.get('SELECT COUNT(*) AS n FROM items')).n;
  assert.ok(itemsBefore > 0);
  await ctx.backend.run('DROP TABLE workspace_settings');

  await ctx.backend.initDb();

  const read = await ctx.call('GET', '/api/workspace');
  assert.equal(read.body.workspace.mode, 'manufacturing');
  assert.match(read.body.workspace.dbId, /^db_[0-9a-f]{16}$/);
  assert.equal((await ctx.backend.get('SELECT COUNT(*) AS n FROM items')).n, itemsBefore);
});
