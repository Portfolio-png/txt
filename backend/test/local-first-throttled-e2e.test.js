'use strict';

const assert = require('node:assert/strict');
const http = require('node:http');
const path = require('node:path');
const test = require('node:test');
const { createThrottledLink } = require('./benchmarks/throttle-proxy');
const { makeTempDir } = require('./helpers/temp-dir');

// Docs/architecture/18-local-first-writes.md: E2E on a throttled link
// (backend/test/benchmarks/throttle-proxy.js) — a client's bandwidth drops to
// 0 Mbps (link cuts out mid-transfer) and comes back on a slow shop-floor line;
// the queued write retries with its idempotency key and lands once.

async function boot() {
  const tempDir = makeTempDir('paper-throttled-e2e-');
  process.env.DB_PATH = path.join(tempDir, 'paper.db');
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'throttled@paper.test';
  process.env.PAPER_SUPER_ADMIN_PASSWORD = 'OwnerPass1234';
  delete require.cache[require.resolve('../server.js')];
  const backend = require('../server.js');
  await backend.resetAndSeedDemoData('scenario_a');
  const server = http.createServer(backend.app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const targetPort = server.address().port;
  const directBase = `http://127.0.0.1:${targetPort}`;
  const login = await fetch(`${directBase}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: 'throttled@paper.test', password: 'OwnerPass1234' }),
  }).then((r) => r.json());
  return {
    backend,
    server,
    targetPort,
    token: login.token,
  };
}

test('queued write while link drops to 0 Mbps retries over throttled link and lands once', async (t) => {
  const ctx = await boot();
  t.after(() => new Promise((resolve) => ctx.server.close(resolve)));

  // Start at 0 Mbps (link closed): client cannot reach the server and queues
  // the write with its idempotency key and occurred-at timestamp.
  const deadPort = await (async () => {
    const probe = http.createServer();
    await new Promise((resolve) => probe.listen(0, '127.0.0.1', resolve));
    const port = probe.address().port;
    await new Promise((resolve) => probe.close(resolve));
    return port;
  })();

  const group = await ctx.backend.get(
    "SELECT id, unit_id FROM groups WHERE is_archived = 0 AND group_structure = 'hierarchical' AND unit_id IS NOT NULL ORDER BY id LIMIT 1",
  );
  assert.ok(group && group.id, 'seeded group exists');

  const occurredAt = new Date(Date.now() - 5 * 60 * 1000).toISOString();
  const idempotencyKey = 'throttled-e2e-item-key-1';
  const payload = JSON.stringify({
    name: 'Throttled Bracket',
    groupId: group.id,
    unitId: group.unit_id,
  });

  await assert.rejects(
    () =>
      fetch(`http://127.0.0.1:${deadPort}/api/items`, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          Authorization: `Bearer ${ctx.token}`,
          'X-Idempotency-Key': idempotencyKey,
          'X-Paper-Occurred-At': occurredAt,
        },
        body: payload,
      }),
    /ECONNREFUSED|fetch failed/,
  );

  // Line comes back at 256 kbps, 120 ms RTT, 5% packet loss.
  const link = await createThrottledLink({
    targetPort: ctx.targetPort,
    bandwidthBps: 256 * 1000,
    rttMs: 120,
    lossRate: 0.05,
    seed: 11,
  });
  t.after(async () => { await link.close(); });

  const sendOverLink = () =>
    fetch(`http://127.0.0.1:${link.port}/api/items`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${ctx.token}`,
        'X-Idempotency-Key': idempotencyKey,
        'X-Paper-Occurred-At': occurredAt,
      },
      body: payload,
    }).then(async (r) => ({ status: r.status, headers: r.headers, body: await r.json() }));

  // First send lands on the throttled link.
  const first = await sendOverLink();
  assert.equal(first.status, 201, JSON.stringify(first.body));
  const changeId = Number(first.headers.get('x-paper-change-id'));
  assert.ok(Number.isInteger(changeId) && changeId > 0);
  const createdId = first.body.item.id;

  // Simulate a lost response at 0 Mbps: the client replays the exact same
  // queued entry with the same X-Idempotency-Key once the link returns again.
  const replay = await sendOverLink();
  assert.equal(replay.status, 201);
  assert.equal(replay.body.item.id, createdId, 'idempotency key returns the same item');

  const rows = await ctx.backend.all(
    "SELECT id FROM items WHERE name = 'Throttled Bracket'",
  );
  assert.equal(rows.length, 1, 'only one item exists in the database');

  // The replica catches up from its old cursor and sees the full item record.
  const changes = await fetch(`http://127.0.0.1:${link.port}/api/changes?since=${changeId - 1}`, {
    headers: { Authorization: `Bearer ${ctx.token}` },
  }).then((r) => r.json());
  assert.ok(
    changes.changes.some((c) => c.table_name === 'items' && Number(c.record_id) === Number(createdId)),
    'changelog carries the created item',
  );
});
