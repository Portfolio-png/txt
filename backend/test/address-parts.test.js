const assert = require('node:assert/strict');
const http = require('node:http');
const path = require('node:path');
const test = require('node:test');
const { makeTempDir } = require('./helpers/temp-dir');
const { addressLine, readAddressParts } = require('../kernel/address-parts');

// Every address a person types is asked in its parts (owner, 2026-12-01: "do
// that address dissection across app, wherever user had to add address"):
// house and building, street and area, city, district, state, PIN code. Each
// record keeps the parts and writes its one-line address from them.

const parts = {
  line1: '12 Shanti Niwas',
  line2: 'MG Road',
  city: 'Pune',
  district: 'Pune',
  state: 'Maharashtra',
  pincode: '411001',
};
const line = '12 Shanti Niwas, MG Road, Pune, Pune, Maharashtra - 411001';

test('the one line, and what is refused', () => {
  assert.equal(addressLine(parts), line);
  assert.equal(addressLine({ ...parts, line2: '', district: '' }), '12 Shanti Niwas, Pune, Maharashtra - 411001');
  assert.equal(addressLine({ pincode: '411001' }), '411001');
  assert.deepEqual(readAddressParts(undefined), { parts: null });
  assert.match(readAddressParts({ pincode: '41100' }).refusal, /six digits/);
  assert.match(readAddressParts('Pune').refusal, /parts/);
  assert.equal(readAddressParts({ city: '  Navi   Mumbai ' }).parts.city, 'Navi Mumbai');
});

function listen(app) {
  return new Promise((resolve, reject) => {
    const server = http.createServer(app);
    server.listen(0, '127.0.0.1', () => resolve({ server, port: server.address().port }));
    server.on('error', reject);
  });
}

test('clients, contractors, vendors, die makers, the company and a machine contact keep the parts', async () => {
  const tempDir = makeTempDir('paper-address-parts-');
  process.env.DB_PATH = path.join(tempDir, 'paper.db');
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'address@paper.local';
  process.env.PAPER_SUPER_ADMIN_PASSWORD = 'OwnerPass1234';
  delete require.cache[require.resolve('../server.js')];
  const backend = require('../server.js');
  await backend.resetAndSeedDemoData();
  const { server, port } = await listen(backend.app);
  const base = `http://127.0.0.1:${port}`;
  const { token } = await fetch(`${base}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: 'address@paper.local', password: 'OwnerPass1234' }),
  }).then((r) => r.json());
  const call = async (method, url, body) => {
    const response = await fetch(`${base}${url}`, {
      method,
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    return { status: response.status, body: await response.json() };
  };
  const check = (record, what) => {
    assert.deepEqual(record.addressParts ?? record.address_parts, parts, what);
    assert.equal(record.address, line, what);
  };

  try {
    const client = await call('POST', '/api/clients', { name: 'Parts Client', addressParts: parts });
    assert.ok(client.status < 300, JSON.stringify(client.body));
    check(client.body.client, 'client');
    const kept = await call('PATCH', `/api/clients/${client.body.client.id}`, { phone: '98220' });
    check(kept.body.client, 'client: absent keeps');
    const bad = await call('PATCH', `/api/clients/${client.body.client.id}`, { addressParts: { pincode: '12' } });
    assert.equal(bad.status, 400);

    const contractor = await call('POST', `/api/clients/${client.body.client.id}/sub-contractors`, {
      name: 'Parts Contractor',
      addressParts: parts,
    });
    assert.ok(contractor.status < 300, JSON.stringify(contractor.body));
    check(contractor.body.subContractor, 'contractor');

    const vendor = await call('POST', '/api/vendors', { name: 'Parts Vendor', addressParts: parts });
    assert.ok(vendor.status < 300, JSON.stringify(vendor.body));
    check(vendor.body.vendor, 'vendor');

    const maker = await call('POST', '/api/die-makers', { name: 'Parts Toolroom', addressParts: parts });
    assert.ok(maker.status < 300, JSON.stringify(maker.body));
    check(maker.body.dieMaker, 'die maker');

    const profile = await call('PUT', '/api/company-profile', {
      companyName: 'Parts Works',
      addressParts: parts,
    });
    assert.ok(profile.status < 300, JSON.stringify(profile.body));
    const profileDto = profile.body.profile ?? profile.body.companyProfile ?? profile.body.data ?? profile.body;
    check(profileDto, 'company profile');

    const machine = await call('POST', '/api/machines', {
      name: 'Parts Press',
      assetId: 'PP-ADDR',
      status: 'active',
      machineContact: 'Ramesh',
      machineContactAddressParts: parts,
    });
    assert.equal(machine.status, 200, JSON.stringify(machine.body));
    assert.deepEqual(machine.body.machine.machineContactAddressParts, parts);
    assert.equal(machine.body.machine.machineContactAddress, line);
  } finally {
    server.closeAllConnections?.();
    await new Promise((resolve) => server.close(resolve));
  }
});
