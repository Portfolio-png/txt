'use strict';

const assert = require('node:assert/strict');
const http = require('node:http');
const path = require('node:path');
const test = require('node:test');
const express = require('express');
const sqlite3 = require('sqlite3');
const { makeTempDir } = require('./helpers/temp-dir');
const {
  createApiVersions, checkUpcasters, compilePath, parseVersion, API_VERSION, SEEN_SCHEMA,
} = require('../kernel/api-versions');
const { createIdempotency, SCHEMA: IDEMPOTENCY_SCHEMA } = require('../kernel/idempotency');

// A write made offline waits in the app's outbox while the server is updated.
// It says which API version it was written for, and the server converts it
// (kernel/api-versions.js) — or keeps it waiting, or hands it to a person —
// but never applies it in a shape it does not read.

// --- the rules, on their own -------------------------------------------------

test('no header is version 1; a number is itself; anything else is refused', () => {
  assert.equal(parseVersion(undefined), 1);
  assert.equal(parseVersion(''), 1);
  assert.equal(parseVersion(' 3 '), 3);
  assert.equal(parseVersion('two'), null);
  assert.equal(parseVersion('1.5'), null);
});

test('a path pattern matches its own paths and nothing longer', () => {
  const m = compilePath('/api/challans/:id/issue');
  assert.ok(m.test('/api/challans/12/issue'));
  assert.ok(m.test('/api/challans/12/issue/'));
  assert.ok(!m.test('/api/challans/12/issue/again'));
  assert.ok(!m.test('/api/challans'));
});

test('a converter list with a mistake fails at boot, not on a request', () => {
  const ok = { from: 1, method: 'post', path: '/api/x', up: (b) => b };
  assert.equal(checkUpcasters([ok], { currentVersion: 2, oldestConvertible: 1 })[0].method, 'POST');
  assert.throws(() => checkUpcasters([{ ...ok, from: 2 }], { currentVersion: 2, oldestConvertible: 1 }), /outside/);
  assert.throws(() => checkUpcasters([{ ...ok, up: null }], { currentVersion: 2, oldestConvertible: 1 }), /up\(body\)/);
  assert.throws(() => checkUpcasters([{ ...ok, method: 'GET' }], { currentVersion: 2, oldestConvertible: 1 }), /method/);
  assert.throws(() => checkUpcasters([{ ...ok, path: 'x' }], { currentVersion: 2, oldestConvertible: 1 }), /path/);
});

test('the shipped converter list is valid for the shipped version', () => {
  assert.doesNotThrow(() => createApiVersions({ upcasters: require('../kernel/api-upcasters') }));
});

test('a body is converted one version at a time, only on its own route', () => {
  const versions = createApiVersions({
    currentVersion: 3,
    oldestConvertible: 1,
    upcasters: [
      { from: 1, method: 'POST', path: '/api/things', up: ({ qty, ...rest }) => ({ ...rest, quantity: qty }) },
      { from: 2, method: 'POST', path: '/api/things', up: ({ quantity, ...rest }) => ({ ...rest, amount: { value: quantity } }) },
      { from: 1, method: 'POST', path: '/api/other', up: () => { throw new Error('must not run'); } },
    ],
  });
  assert.deepEqual(versions.convert('POST', '/api/things', { qty: 4, name: 'a' }, 1).body, { name: 'a', amount: { value: 4 } });
  assert.deepEqual(versions.convert('POST', '/api/things', { quantity: 4 }, 2).body, { amount: { value: 4 } });
  assert.deepEqual(versions.convert('POST', '/api/things', { amount: { value: 4 } }, 3).body, { amount: { value: 4 } });
  assert.deepEqual(versions.convert('PUT', '/api/things', { qty: 4 }, 1).body, { qty: 4 }, 'another method is another route');
});

// --- the order in the chain: gate → idempotency → upcast ---------------------

async function miniServer({ currentVersion, upcasters, oldestConvertible = 1 }) {
  const dir = makeTempDir('paper-api-versions-');
  const db = new sqlite3.Database(path.join(dir, 'mini.db'));
  const run = (sql, params = []) => new Promise((resolve, reject) => {
    db.run(sql, params, function done(error) { if (error) reject(error); else resolve({ changes: this.changes }); });
  });
  const get = (sql, params = []) => new Promise((resolve, reject) => {
    db.get(sql, params, (error, row) => (error ? reject(error) : resolve(row)));
  });
  const all = (sql, params = []) => new Promise((resolve, reject) => {
    db.all(sql, params, (error, rows) => (error ? reject(error) : resolve(rows)));
  });
  await run(IDEMPOTENCY_SCHEMA);
  await run(SEEN_SCHEMA);

  const versions = createApiVersions({ run, all, currentVersion, oldestConvertible, upcasters });
  const idempotency = createIdempotency({ run, get });
  const received = [];
  const app = express();
  app.use(express.json());
  app.use((req, _res, next) => { req.user = { id: 7 }; next(); });
  app.use('/api', versions.gate);
  app.use('/api', idempotency.middleware);
  app.use('/api', versions.upcast);
  app.post('/api/things', (req, res) => {
    received.push(req.body);
    res.status(201).json({ success: true, thing: { id: received.length, ...req.body } });
  });

  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;
  const send = async (body, { version, key } = {}) => {
    const response = await fetch(`${base}/api/things`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        ...(version == null ? {} : { 'X-Paper-Api-Version': String(version) }),
        ...(key ? { 'X-Idempotency-Key': key } : {}),
      },
      body: JSON.stringify(body),
    });
    return {
      status: response.status,
      json: await response.json(),
      replayed: response.headers.get('idempotent-replayed') === 'true',
      serverVersion: response.headers.get('x-paper-api-version'),
      converted: response.headers.get('x-paper-api-converted'),
    };
  };
  const close = () => new Promise((resolve) => server.close(() => db.close(resolve)));
  return { send, received, versions, close };
}

const renameQty = {
  from: 1, method: 'POST', path: '/api/things',
  up(body) {
    if (!body || body.quantity !== undefined) return body;
    const { qty, ...rest } = body;
    return { ...rest, quantity: qty };
  },
};

test('a write queued at version 1 reaches a version-2 handler in the version-2 shape', async (t) => {
  const s = await miniServer({ currentVersion: 2, upcasters: [renameQty] });
  t.after(s.close);
  const answer = await s.send({ qty: 3 }, { version: 1, key: 'entry-0001' });
  assert.equal(answer.status, 201);
  assert.deepEqual(s.received, [{ quantity: 3 }]);
  assert.equal(answer.serverVersion, '2');
  assert.match(answer.converted, /1->2 POST \/api\/things/);

  // No header: written by a build from before the header — version 1.
  await s.send({ qty: 5 });
  assert.deepEqual(s.received[1], { quantity: 5 });

  // Already in the new shape under an old number: left alone.
  await s.send({ quantity: 9 }, { version: 1 });
  assert.deepEqual(s.received[2], { quantity: 9 });
});

test('the same queued write sent before and after the server update applies once (fingerprint of the body as sent)', async (t) => {
  // The first send's answer is lost; the app updates nothing and sends the
  // same entry again — now to a server that converts it. Hashing the
  // converted body would call that "a reused key" (422).
  const s = await miniServer({ currentVersion: 2, upcasters: [renameQty] });
  t.after(s.close);
  const first = await s.send({ qty: 3 }, { version: 1, key: 'entry-0002' });
  const again = await s.send({ qty: 3 }, { version: 1, key: 'entry-0002' });
  assert.equal(again.status, 201);
  assert.equal(again.replayed, true);
  assert.deepEqual(again.json, first.json);
  assert.equal(s.received.length, 1);
});

test('an app newer than the server: refused, NOT remembered by idempotency, so the same entry lands once the server is updated', async (t) => {
  const old = await miniServer({ currentVersion: 1, upcasters: [] });
  t.after(old.close);
  const refused = await old.send({ quantity: 3 }, { version: 2, key: 'entry-0003' });
  assert.equal(refused.status, 409);
  assert.equal(refused.json.code, 'api_version_ahead');
  assert.equal(old.received.length, 0, 'nothing applied in a shape the server does not read');

  // The same key again, still too new: the same "wait", not a replay of a kept answer.
  const still = await old.send({ quantity: 3 }, { version: 2, key: 'entry-0003' });
  assert.equal(still.replayed, false);
  assert.equal(still.json.code, 'api_version_ahead');
});

test('the refusal is not kept: after it, the same key is free for the write', async (t) => {
  const s = await miniServer({ currentVersion: 1, upcasters: [] });
  t.after(s.close);
  await s.send({ quantity: 3 }, { version: 2, key: 'entry-0004' });
  // Same server, the app now sends at a version it reads (stands in for the
  // server having been updated): the key was never taken by the refusal.
  const landed = await s.send({ quantity: 3 }, { version: 1, key: 'entry-0004' });
  assert.equal(landed.status, 201);
  assert.equal(landed.replayed, false);
  assert.equal(s.received.length, 1);
});

test('a version whose converter was removed goes to a person, not to the handler', async (t) => {
  const s = await miniServer({ currentVersion: 3, oldestConvertible: 2, upcasters: [] });
  t.after(s.close);
  const answer = await s.send({ qty: 3 }, { version: 1, key: 'entry-0005' });
  assert.equal(answer.status, 409);
  assert.equal(answer.json.code, 'api_version_too_old');
  assert.match(answer.json.error, /check it and save it again/);
  assert.equal(s.received.length, 0);
});

test('a body a converter cannot read is refused with its reason', async (t) => {
  const strict = { ...renameQty, up(body) { if (body.qty == null) throw new Error('qty is missing'); return { quantity: body.qty }; } };
  const s = await miniServer({ currentVersion: 2, upcasters: [strict] });
  t.after(s.close);
  const answer = await s.send({ nothing: true }, { version: 1 });
  assert.equal(answer.status, 400);
  assert.equal(answer.json.code, 'api_version_conversion_failed');
  assert.match(answer.json.error, /qty is missing/);
  assert.equal(s.received.length, 0);
});

test('who still sends which version is remembered, once per user and version per ten minutes', async (t) => {
  const s = await miniServer({ currentVersion: 2, upcasters: [renameQty] });
  t.after(s.close);
  await s.send({ qty: 1 }, { version: 1 });
  await s.send({ qty: 1 }, { version: 1 });
  await s.send({ quantity: 1 }, { version: 2 });
  await new Promise((resolve) => setTimeout(resolve, 50));
  const seen = await s.versions.seen();
  assert.deepEqual(seen.map((r) => [r.version, r.users]), [[1, 1], [2, 1]]);
});

// --- the real server -----------------------------------------------------------

async function bootServer() {
  const tempDir = makeTempDir('paper-api-versions-server-');
  process.env.DB_PATH = path.join(tempDir, 'paper.db');
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'versions@paper.test';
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
    body: JSON.stringify({ email: 'versions@paper.test', password: 'OwnerPass1234' }),
  }).then((r) => r.json());
  const call = async (method, route, body, headers = {}) => {
    const response = await fetch(`${baseUrl}${route}`, {
      method,
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${login.token}`, ...headers },
      body: body == null ? undefined : JSON.stringify(body),
    });
    const text = await response.text();
    let json = null;
    try { json = JSON.parse(text); } catch (_) { /* not JSON */ }
    return { status: response.status, json, text, version: response.headers.get('x-paper-api-version') };
  };
  return { backend, server, call };
}

test('the server: a too-new write is refused before anything runs, its key stays free, and the versions are reported', async (t) => {
  const ctx = await bootServer();
  t.after(() => new Promise((resolve) => ctx.server.close(resolve)));
  const body = {
    type: 'delivery', challanNo: 'VER-CH-1', date: '2026-12-04', status: 'draft',
    customerName: 'Walk-in Customer', maintainStocks: false, items: [],
  };
  const count = async () => Number((await ctx.backend.get(
    "SELECT COUNT(*) AS n FROM delivery_challans WHERE challan_no = 'VER-CH-1'",
  )).n);

  const ahead = await ctx.call('POST', '/api/challans', body, {
    'X-Paper-Api-Version': String(API_VERSION + 1), 'X-Idempotency-Key': 'ver-entry-0001',
  });
  assert.equal(ahead.status, 409, ahead.text);
  assert.equal(ahead.json.code, 'api_version_ahead');
  assert.equal(ahead.version, String(API_VERSION));
  assert.equal(await count(), 0);

  const landed = await ctx.call('POST', '/api/challans', body, {
    'X-Paper-Api-Version': String(API_VERSION), 'X-Idempotency-Key': 'ver-entry-0001',
  });
  assert.equal(landed.status, 201, landed.text);
  assert.equal(await count(), 1);

  const bad = await ctx.call('POST', '/api/challans', body, { 'X-Paper-Api-Version': 'latest' });
  assert.equal(bad.status, 400);
  assert.equal(bad.json.code, 'api_version_invalid');

  // Reads are never refused for a version — a newer app still sees its data.
  const read = await ctx.call('GET', '/api/challans', null, { 'X-Paper-Api-Version': String(API_VERSION + 1) });
  assert.equal(read.status, 200);

  const status = await ctx.call('GET', '/api/system/status');
  assert.equal(status.json.oldestConvertibleApiVersion, 1);

  await new Promise((resolve) => setTimeout(resolve, 50));
  const report = await ctx.call('GET', '/api/system/api-versions');
  assert.equal(report.status, 200, report.text);
  assert.equal(report.json.apiVersion, API_VERSION);
  assert.equal(report.json.absentHeaderMeans, 1);
  assert.deepEqual(report.json.upcasters, []);
  assert.ok(report.json.seen.some((r) => r.version === API_VERSION && r.users >= 1), JSON.stringify(report.json.seen));
});
