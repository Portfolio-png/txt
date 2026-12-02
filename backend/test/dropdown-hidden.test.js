const assert = require('node:assert/strict');
const http = require('node:http');
const path = require('node:path');
const test = require('node:test');
const { makeTempDir } = require('./helpers/temp-dir');

// A wrong entry in a dropdown can be taken out of the list (owner,
// 2026-12-02): hidden for everyone; the records that carry it keep it.

test('a value hidden from a list is hidden for everyone, once, and can come back', async (t) => {
  const dir = makeTempDir('paper-dropdown-hidden-');
  process.env.DB_PATH = path.join(dir, 'paper.db');
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'lists@paper.local';
  process.env.PAPER_SUPER_ADMIN_PASSWORD = 'OwnerPass1234';
  delete require.cache[require.resolve('../server.js')];
  const backend = require('../server.js');
  await backend.resetAndSeedDemoData();
  const server = http.createServer(backend.app).listen(0);
  t.after(() => new Promise((r) => server.close(r)));
  const base = `http://127.0.0.1:${server.address().port}`;
  const login = await fetch(`${base}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: 'lists@paper.local', password: 'OwnerPass1234' }),
  }).then((r) => r.json());
  const headers = { 'Content-Type': 'application/json', Authorization: `Bearer ${login.token}` };
  const call = (method, body) =>
    fetch(`${base}/api/lists/hidden`, { method, headers, body: body ? JSON.stringify(body) : undefined })
      .then(async (r) => ({ status: r.status, body: await r.json() }));

  assert.deepEqual((await call('GET')).body.hidden, {});
  assert.equal((await call('POST', { list: 'machine-make-field', value: 'Mayankk' })).status, 201);
  assert.equal((await call('POST', { list: 'machine-make-field', value: 'MAYANKK' })).status, 201, 'once, whatever the case');
  assert.deepEqual((await call('GET')).body.hidden, { 'machine-make-field': ['Mayankk'] });
  assert.equal((await call('POST', { list: '', value: 'x' })).status, 400);

  assert.equal((await call('DELETE', { list: 'machine-make-field', value: 'mayankk' })).status, 200);
  assert.deepEqual((await call('GET')).body.hidden, {});
});
