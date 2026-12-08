'use strict';

const assert = require('node:assert/strict');
const http = require('node:http');
const path = require('node:path');
const test = require('node:test');
const { makeTempDir } = require('./helpers/temp-dir');

// Owner, 2026-12-08: "gst number can turn out same if address are different.
// we are a manufactoring inventory software. just show the error in action
// center. don't haul the import for those rows".

async function boot() {
  const tempDir = makeTempDir('paper-import-problems-');
  process.env.DB_PATH = path.join(tempDir, 'paper.db');
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'importer@example.test';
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
    body: JSON.stringify({ email: 'importer@example.test', password: 'OwnerPass1234' }),
  }).then((r) => r.json());
  const headers = { 'Content-Type': 'application/json', Authorization: `Bearer ${login.token}` };
  const call = (method, route, body) =>
    fetch(`${baseUrl}${route}`, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
    }).then(async (r) => ({ status: r.status, body: await r.json() }));
  return { server, call };
}

const GST = '27AAACA1234A1Z5';

for (const kind of ['clients', 'vendors']) {
  test(`${kind}: one GST at two addresses is two branches; the same address is a duplicate`, async (t) => {
    const { server, call } = await boot();
    t.after(() => new Promise((resolve) => server.close(resolve)));

    const first = await call('POST', `/api/${kind}`, { name: 'Acme Pune', gstNumber: GST, address: 'Plot 4, MIDC Bhosari, Pune' });
    assert.equal(first.status, 201, JSON.stringify(first.body));

    const branch = await call('POST', `/api/${kind}`, { name: 'Acme Nashik', gstNumber: GST, address: 'Gala 9, Satpur, Nashik' });
    assert.equal(branch.status, 201, JSON.stringify(branch.body));

    // Same GST, same place written a little differently: refused.
    const again = await call('POST', `/api/${kind}`, { name: 'Acme Pune 2', gstNumber: GST, address: 'plot 4 midc bhosari pune' });
    assert.equal(again.status, 409, JSON.stringify(again.body));
    assert.match(again.body.error, /same GST number at the same address/);

    // The name alone is still unique.
    const sameName = await call('POST', `/api/${kind}`, { name: 'Acme Nashik', address: 'Elsewhere' });
    assert.equal(sameName.status, 409, JSON.stringify(sameName.body));
  });
}

test('import problems: filed from an import, listed in the Action Center, dismissed', async (t) => {
  const { server, call } = await boot();
  t.after(() => new Promise((resolve) => server.close(resolve)));

  const filed = await call('POST', '/api/clients/import-problems', {
    fileName: 'Client-sales.xlsx',
    problems: [
      { rowNumber: 4, partyName: 'Acme', error: 'A client with the same name already exists.' },
      { rowNumber: 9, partyName: 'Borewell', error: 'Name is required.' },
    ],
  });
  assert.equal(filed.status, 200, JSON.stringify(filed.body));
  assert.equal(filed.body.recorded, 2);
  assert.equal((await call('POST', '/api/vendors/import-problems', {
    fileName: 'Purchase Creditors.xlsx',
    problems: [{ rowNumber: 2, partyName: 'Crane', error: 'Bad PIN' }],
  })).status, 200);

  const listed = await call('GET', '/api/action-center/import-problems');
  assert.equal(listed.status, 200);
  assert.equal(listed.body.problems.length, 3);
  const acme = listed.body.problems.find((p) => p.partyName === 'Acme');
  assert.deepEqual(
    { kind: acme.kind, fileName: acme.fileName, rowNumber: acme.rowNumber, error: acme.error },
    { kind: 'clients', fileName: 'Client-sales.xlsx', rowNumber: 4, error: 'A client with the same name already exists.' },
  );
  assert.equal(listed.body.problems.find((p) => p.partyName === 'Crane').kind, 'vendors');

  assert.equal((await call('DELETE', `/api/action-center/import-problems/${acme.id}`)).status, 200);
  assert.equal((await call('GET', '/api/action-center/import-problems')).body.problems.length, 2);
  assert.equal((await call('DELETE', '/api/action-center/import-problems')).status, 200);
  assert.equal((await call('GET', '/api/action-center/import-problems')).body.problems.length, 0);
});
