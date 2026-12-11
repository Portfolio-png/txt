const assert = require('node:assert/strict');
const http = require('node:http');
const path = require('node:path');
const test = require('node:test');
const { makeTempDir } = require('./helpers/temp-dir');

// The lookup searches every master (owner, 2026-12-11): clients, vendors,
// departments, employees, machines and dies, each hit with its profile —
// and only the masters the user may read.

async function boot() {
  const tempDir = makeTempDir('paper-search-all-');
  process.env.DB_PATH = path.join(tempDir, 'paper.db');
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'lookup@example.test';
  process.env.PAPER_SUPER_ADMIN_PASSWORD = 'OwnerPass1234';
  delete require.cache[require.resolve('../server.js')];
  const backend = require('../server.js');
  await backend.resetAndSeedDemoData();
  const server = http.createServer(backend.app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const baseUrl = `http://127.0.0.1:${server.address().port}`;
  const signIn = async (email, password) => {
    const login = await fetch(`${baseUrl}/api/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email, password }),
    }).then((r) => r.json());
    assert.ok(login.token, JSON.stringify(login));
    return { 'Content-Type': 'application/json', Authorization: `Bearer ${login.token}` };
  };
  const headers = await signIn('lookup@example.test', 'OwnerPass1234');
  const call = (method, route, body, as = headers) =>
    fetch(`${baseUrl}${route}`, { method, headers: as, body: body === undefined ? undefined : JSON.stringify(body) })
      .then(async (r) => ({ status: r.status, body: await r.json() }));
  return { backend, server, baseUrl, headers, call, signIn };
}

test('one search finds every master, each with its profile', async (t) => {
  const ctx = await boot();
  t.after(() => new Promise((resolve) => ctx.server.close(resolve)));
  const ok = (res) => {
    assert.ok(res.status === 200 || res.status === 201, JSON.stringify(res.body));
    return res.body;
  };

  ok(await ctx.call('POST', '/api/clients', { name: 'Zenlook Fans', alias: 'ZLF', gstNumber: '27ZENLK1234F1Z5', phone: '98220 11223' }));
  ok(await ctx.call('POST', '/api/vendors', { name: 'Zenlook Steel Traders', phone: '020-555-0101', contactName: 'Meera' }));
  const department = ok(await ctx.call('POST', '/api/departments', { name: 'Zenlook Press Shop', description: 'Presses and dies' })).department;
  ok(await ctx.call('POST', '/api/employees', {
    name: 'Zenlook Ramesh', role: 'Operator', phone: '9000012345', departmentId: department.id,
    aadharNumber: '1234 5678 9012', panNumber: 'ABCDE1234F',
  }));
  ok(await ctx.call('POST', '/api/machines', { name: 'Zenlook Press 40T', assetId: 'ZL-M-1', status: 'operational' }));
  ok(await ctx.call('POST', '/api/dies', { toolCode: 'ZENLOOK-CD-1', status: 'active', ownership: 'inHouse', madeBy: 'Suresh', rackNo: 'R7' }));

  const found = ok(await ctx.call('GET', '/api/search/everything?q=zenlook'));
  const byType = Object.fromEntries(found.results.map((hit) => [hit.type, hit]));
  assert.deepEqual(
    Object.keys(byType).sort(),
    ['client', 'department', 'die', 'employee', 'machine', 'vendor'],
  );
  const line = (hit, label) => (hit.metadata.profile.find((row) => row.label === label) || {}).value;
  assert.equal(byType.client.label, 'Zenlook Fans');
  assert.equal(line(byType.client, 'GST'), '27ZENLK1234F1Z5');
  assert.equal(line(byType.vendor, 'Contact'), 'Meera');
  assert.equal(line(byType.department, 'People'), '1');
  assert.equal(line(byType.department, 'Operator'), 'Zenlook Ramesh');
  assert.equal(line(byType.employee, 'Department'), 'Zenlook Press Shop');
  assert.equal(line(byType.machine, 'Asset ID'), 'ZL-M-1');
  assert.equal(line(byType.die, 'Rack'), 'R7');

  // A profile never carries an ID number.
  const whole = JSON.stringify(found.results);
  assert.ok(!whole.includes('1234 5678 9012') && !whole.includes('123456789012'));
  assert.ok(!whole.includes('ABCDE1234F'));

  // A phone is found however it was typed; every word has to match.
  const byPhone = ok(await ctx.call('GET', '/api/search/everything?q=9822011223'));
  assert.deepEqual(byPhone.results.map((hit) => hit.label), ['Zenlook Fans']);
  const two = ok(await ctx.call('GET', '/api/search/everything?q=zenlook%20meera'));
  assert.deepEqual(two.results.map((hit) => hit.type), ['vendor']);
  assert.deepEqual(ok(await ctx.call('GET', '/api/search/everything?q=')).results, []);
  assert.equal((await ctx.call('GET', '/api/search/everything?q=zenlook', undefined, {})).status, 401);

  // Somebody who may not read people or parties is shown neither.
  const made = await ctx.call('POST', '/api/users', {
    name: 'Stores', email: 'stores@example.test', role: 'user', password: 'OtherPass1234', permissions: [],
  });
  assert.equal(made.status, 201, JSON.stringify(made.body));
  const grid = await ctx.call('PATCH', `/api/users/${made.body.user.id}/permissions`, {
    overrides: [
      { key: 'inventory.read', allowed: true },
      { key: 'machines.read', allowed: true },
      { key: 'people.read', allowed: false },
      { key: 'clients.read', allowed: false },
      { key: 'vendors.read', allowed: false },
      { key: 'dies.read', allowed: false },
    ],
  });
  assert.equal(grid.status, 200, JSON.stringify(grid.body));
  const stores = await ctx.signIn('stores@example.test', 'OtherPass1234');
  const limited = ok(await ctx.call('GET', '/api/search/everything?q=zenlook', undefined, stores));
  assert.deepEqual([...new Set(limited.results.map((hit) => hit.type))], ['machine']);
});
