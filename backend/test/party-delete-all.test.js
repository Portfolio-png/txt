'use strict';

const assert = require('node:assert/strict');
const http = require('node:http');
const path = require('node:path');
const test = require('node:test');
const { makeTempDir } = require('./helpers/temp-dir');

// Owner, 2026-12-08: "give me a delete all in the clients and vendors so
// production can refill these with new values or imports". Everything nothing
// names goes to the trash; what is still named stays and is said; the typed
// phrase is checked here, not only in the dialog.

async function boot() {
  const tempDir = makeTempDir('paper-delete-all-');
  process.env.DB_PATH = path.join(tempDir, 'paper.db');
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'deleteall@example.test';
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
    body: JSON.stringify({ email: 'deleteall@example.test', password: 'OwnerPass1234' }),
  }).then((r) => r.json());
  const headers = { 'Content-Type': 'application/json', Authorization: `Bearer ${login.token}` };
  const call = (method, route, body) =>
    fetch(`${baseUrl}${route}`, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
    }).then(async (r) => ({ status: r.status, body: await r.json() }));
  return { backend, server, call };
}

test('delete all clients: the phrase, the trash, the ones still named', async (t) => {
  const { backend, server, call } = await boot();
  t.after(() => new Promise((resolve) => server.close(resolve)));

  for (const name of ['Acme', 'Borewell', 'Crane']) {
    assert.equal((await call('POST', '/api/clients', { name })).status, 201);
  }
  const listed = (await call('GET', '/api/clients?status=all')).body.clients;
  const crane = listed.find((c) => c.name === 'Crane');
  // A sub-contractor names Crane: it must stay.
  assert.equal(
    (await call('POST', `/api/clients/${crane.id}/sub-contractors`, { name: 'Crane Works' })).status,
    201,
  );
  const before = (await backend.get('SELECT COUNT(*) AS c FROM clients')).c;

  const wrong = await call('POST', '/api/clients/delete-all', { confirm: 'delete all' });
  assert.equal(wrong.status, 400);
  assert.equal(wrong.body.code, 'confirm_phrase');
  assert.equal((await backend.get('SELECT COUNT(*) AS c FROM clients')).c, before, 'nothing deleted');
  assert.equal((await call('POST', '/api/clients/delete-all', {})).status, 400);

  const done = await call('POST', '/api/clients/delete-all', { confirm: 'DELETE ALL CLIENTS' });
  assert.equal(done.status, 200, JSON.stringify(done.body));
  assert.equal(done.body.deleted + done.body.kept.length, before);
  const keptCrane = done.body.kept.find((k) => k.name === 'Crane');
  assert.ok(keptCrane, 'a client a sub-contractor names stays');
  assert.match(keptCrane.reason, /sub-contractor/);
  assert.ok(!done.body.kept.some((k) => k.name === 'Acme' || k.name === 'Borewell'));
  for (const k of done.body.kept) assert.match(k.reason, /^named on /);

  const left = await backend.all('SELECT name FROM clients ORDER BY name');
  assert.deepEqual(
    left.map((r) => r.name),
    done.body.kept.map((k) => k.name).sort(),
    'exactly the kept ones are left',
  );
  const trashed = await backend.get(
    "SELECT COUNT(*) AS c FROM deleted_records WHERE table_name = 'clients'",
  );
  assert.equal(trashed.c, done.body.deleted, 'each one is in the trash, restorable');

  // The names are free for an import again.
  assert.equal((await call('POST', '/api/clients', { name: 'Acme' })).status, 201);
});

test('delete all vendors: the phrase, then every vendor to the trash', async (t) => {
  const { backend, server, call } = await boot();
  t.after(() => new Promise((resolve) => server.close(resolve)));

  for (const name of ['Shree Steel', 'Om Springs']) {
    assert.equal((await call('POST', '/api/vendors', { name })).status, 201);
  }
  const named = await backend.all(
    'SELECT v.id FROM vendors v WHERE EXISTS (SELECT 1 FROM delivery_challans d WHERE d.vendor_id = v.id)',
  ).catch(() => []);
  const before = (await backend.get('SELECT COUNT(*) AS c FROM vendors')).c;

  assert.equal((await call('POST', '/api/vendors/delete-all', { confirm: 'DELETE ALL CLIENTS' })).status, 400);
  assert.equal((await backend.get('SELECT COUNT(*) AS c FROM vendors')).c, before);

  const done = await call('POST', '/api/vendors/delete-all', { confirm: 'DELETE ALL VENDORS' });
  assert.equal(done.status, 200, JSON.stringify(done.body));
  assert.equal(done.body.deleted + done.body.kept.length, before);
  assert.equal(done.body.kept.length, named.length, 'only vendors on a challan stay');
  for (const k of done.body.kept) assert.match(k.reason, /challan/);
  const left = (await backend.get('SELECT COUNT(*) AS c FROM vendors')).c;
  assert.equal(left, named.length);
  assert.equal((await call('POST', '/api/vendors', { name: 'Shree Steel' })).status, 201);
});
