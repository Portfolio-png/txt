const assert = require('node:assert/strict');
const http = require('node:http');
const test = require('node:test');
const express = require('express');
const { createGracefulStop } = require('../kernel/graceful-stop');

// A restart lets the saves in progress finish (owner, 2026-12-02: "what
// happens if a client is using the app and the server is restarted").

function listen(app) {
  return new Promise((resolve) => {
    const server = http.createServer(app);
    server.listen(0, '127.0.0.1', () => resolve(server));
  });
}

const quiet = { warn() {}, error() {} };

test('a save running when the stop comes finishes before the database closes', async () => {
  const graceful = createGracefulStop({ waitMs: 3000, log: quiet });
  const app = express();
  app.use(graceful.middleware);
  let saved = 0;
  app.post('/api/slow', async (_req, res) => {
    await new Promise((r) => setTimeout(r, 400));
    saved += 1;
    res.json({ success: true });
  });
  const server = await listen(app);
  const base = `http://127.0.0.1:${server.address().port}`;

  const running = fetch(`${base}/api/slow`, { method: 'POST' }).then(async (r) => ({
    status: r.status,
    body: await r.json(),
  }));
  await new Promise((r) => setTimeout(r, 100));
  assert.equal(graceful.active, 1);

  let exitedWith = null;
  let dbClosedAfterSave = null;
  const stopped = graceful.stop(server, {
    closeDb: async () => {
      dbClosedAfterSave = saved === 1;
    },
    onExit: (code) => {
      exitedWith = code;
    },
  });
  assert.equal(graceful.stopping, true);

  const response = await running;
  assert.equal(response.status, 200, 'the running save finished');
  await stopped;
  assert.equal(exitedWith, 0);
  assert.equal(dbClosedAfterSave, true, 'the database closed after the save, not before');
});

test('while stopping, a request still arriving gets 503 server_restarting', async () => {
  const graceful = createGracefulStop({ waitMs: 200, log: quiet });
  const server = await listen(express());
  const stop = graceful.stop(server, { onExit: () => {} });
  const res = {
    statusCode: 0,
    headers: {},
    body: null,
    set(k, v) {
      this.headers[k] = v;
      return this;
    },
    status(c) {
      this.statusCode = c;
      return this;
    },
    json(b) {
      this.body = b;
      return this;
    },
  };
  graceful.middleware({ path: '/api/thing' }, res, () => assert.fail('must not run'));
  assert.equal(res.statusCode, 503);
  assert.equal(res.body.code, 'server_restarting');
  assert.equal(res.headers['Retry-After'], '2');
  await stop;
});

test('a request that never finishes does not hold the stop past its wait', async () => {
  const graceful = createGracefulStop({ waitMs: 300, log: quiet });
  const app = express();
  app.use(graceful.middleware);
  app.get('/api/hang', () => {});
  const server = await listen(app);
  const base = `http://127.0.0.1:${server.address().port}`;
  http.get(`${base}/api/hang`).on('error', () => {});
  await new Promise((r) => setTimeout(r, 100));
  const started = Date.now();
  let exited = false;
  await graceful.stop(server, {
    onExit: () => {
      exited = true;
    },
  });
  assert.ok(exited);
  assert.ok(Date.now() - started < 1500, 'gave up after its wait');
});
