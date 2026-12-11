'use strict';

// Quotes & CAD upload/download verification (Doc 19 Milestone 2 + L1/L2).

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

async function boot({ workspaceMode = 'cnc' } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-quotes-'));
  const dbPath = path.join(dir, 'paper.db');
  const uploadDir = path.join(dir, 'uploads');
  process.env.DB_PATH = dbPath;
  process.env.WORKSPACE_MODE = workspaceMode;
  process.env.PAPER_UPLOAD_DIR = uploadDir;
  process.env.PAPER_S3_BUCKET_NAME = '';
  process.env.S3_BUCKET = '';
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'owner@paper.test';
  process.env.PAPER_SUPER_ADMIN_PASSWORD = 'OwnerPass1234';
  delete require.cache[require.resolve('../server.js')];
  const backend = require('../server.js');
  await backend.resetAndSeedDemoData('scenario_a');
  const server = http.createServer(backend.app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const baseUrl = `http://127.0.0.1:${server.address().port}`;

  const loginRes = await fetch(`${baseUrl}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: 'owner@paper.test', password: 'OwnerPass1234' }),
  });
  const login = await loginRes.json();
  assert.equal(loginRes.status, 200);
  const call = async (method, route, body) => {
    const res = await fetch(`${baseUrl}${route}`, {
      method,
      headers: {
        Authorization: `Bearer ${login.token}`,
        'Content-Type': 'application/json',
      },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    return { status: res.status, body: await res.json() };
  };

  const close = async () => {
    delete process.env.WORKSPACE_MODE;
    delete process.env.PAPER_UPLOAD_DIR;
    await new Promise((resolve) => server.close(resolve));
    fs.rmSync(dir, { recursive: true, force: true });
  };

  return { backend, baseUrl, call, token: login.token, close };
}

test('L2 + L1: CAD files upload to generic local store, attach to an item, and mint a working read-url', async (t) => {
  const ctx = await boot();
  t.after(ctx.close);

  const stlBody = Buffer.from('solid bracket\nendsolid bracket\n', 'utf8');
  const sha256 = crypto.createHash('sha256').update(stlBody).digest('hex');

  // Unsupported extension rejected before presigning.
  const badExt = await ctx.call('POST', '/api/upload/generic', {
    fileName: 'evil.html',
    contentType: 'text/html',
    sizeBytes: 100,
    sha256,
  });
  assert.equal(badExt.status, 415);

  const intent = await ctx.call('POST', '/api/upload/generic', {
    fileName: 'bracket.stl',
    contentType: 'model/stl',
    sizeBytes: stlBody.length,
    sha256,
  });
  assert.equal(intent.status, 201, JSON.stringify(intent.body));
  const { uploadUrl, objectKey } = intent.body.intent.upload;
  assert.ok(objectKey.startsWith('generic/'));

  const putRes = await fetch(uploadUrl, {
    method: 'PUT',
    headers: { 'Content-Type': 'model/stl' },
    body: stlBody,
  });
  assert.equal(putRes.status, 200);

  // Read back via generic object-read-url.
  const objRead = await ctx.call('POST', '/api/assets/object-read-url', { objectKey });
  assert.equal(objRead.status, 200, JSON.stringify(objRead.body));
  const fetched = await fetch(objRead.body.readUrl);
  assert.equal(fetched.status, 200);
  assert.equal(await fetched.text(), stlBody.toString('utf8'));

  // L1: Attach to a flat CAD item and call /api/items/:id/cad-file/read-url.
  const groupsRes = await ctx.call('GET', '/api/groups');
  const group = groupsRes.body.groups[0];
  const created = await ctx.call('POST', '/api/items', {
    name: 'Bracket STL',
    displayName: 'Bracket STL',
    quantity: 0,
    groupId: group.id,
    unitId: group.unitId,
    cadFileKey: objectKey,
    cadFileName: 'bracket.stl',
  });
  assert.equal(created.status, 201, JSON.stringify(created.body));
  const itemId = created.body.item.id;

  const cadUrl = await ctx.call('POST', `/api/items/${itemId}/cad-file/read-url`);
  assert.equal(cadUrl.status, 200, JSON.stringify(cadUrl.body));
  assert.equal(cadUrl.body.cadFileKey, objectKey);
  assert.equal(cadUrl.body.cadFileName, 'bracket.stl');
  const itemCad = await fetch(cadUrl.body.readUrl);
  assert.equal(itemCad.status, 200);
  assert.equal(await itemCad.text(), stlBody.toString('utf8'));
});

test('Quotes CRUD, status transitions, and idempotent convert-to-order with static CNC route', async (t) => {
  const ctx = await boot({ workspaceMode: 'cnc' });
  t.after(ctx.close);

  const clientRes = await ctx.call('POST', '/api/clients', { name: 'Apex Robotics' });
  assert.ok(clientRes.status === 200 || clientRes.status === 201);
  const clientId = clientRes.body.client.id;

  const machineRes = await ctx.call('POST', '/api/machines', {
    name: 'Haas VF-2 CNC',
    assetId: 'CNC-VF2',
    status: 'active',
  });
  assert.ok(machineRes.status === 200 || machineRes.status === 201, JSON.stringify(machineRes.body));
  const machineId = machineRes.body.machine.id;

  const created = await ctx.call('POST', '/api/quotes', {
    clientId,
    notes: '6061-T6 aluminum',
    lines: [
      {
        title: 'Motor Mount',
        cadFileName: 'mount.step',
        cadFormat: 'STEP',
        cadBounds: { xMm: 120, yMm: 80, zMm: 24 },
        materialName: 'Al 6061-T6',
        machineId,
        routeSteps: ['CNC Milling', 'Deburr & QC'],
        estimatedMinutes: 35,
        quantity: 10,
        unitPrice: 450,
        setupFee: 500,
      },
    ],
  });
  assert.equal(created.status, 201, JSON.stringify(created.body));
  const quote = created.body.quote;
  assert.equal(quote.status, 'draft');
  assert.equal(quote.totalAmount, 5000);
  assert.equal(quote.lines[0].machineName, 'Haas VF-2 CNC');
  assert.equal(quote.lines[0].lineTotal, 5000);

  // Move draft -> approved.
  const approved = await ctx.call('PATCH', `/api/quotes/${quote.id}/status`, { status: 'approved' });
  assert.equal(approved.status, 200);
  assert.equal(approved.body.quote.status, 'approved');

  // Convert to Order -> creates CAD part + order line + 2-step CNC route.
  const conv1 = await ctx.call('POST', `/api/quotes/${quote.id}/convert-to-order`, {
    poNumber: 'PO-CNC-77',
  });
  assert.equal(conv1.status, 201, JSON.stringify(conv1.body));
  assert.equal(conv1.body.alreadyConverted, false);
  assert.equal(conv1.body.quote.status, 'converted');
  assert.equal(conv1.body.orders.length, 1);
  assert.equal(conv1.body.orders[0].quantity, 10);
  assert.equal(conv1.body.orders[0].unitPrice, 500);
  const createdItemId = conv1.body.quote.lines[0].itemId;
  assert.ok(createdItemId > 0);

  // Route was saved on the flat CAD item with 2 steps.
  const routesRes = await ctx.call('GET', `/api/items/${createdItemId}/routes`);
  assert.equal(routesRes.status, 200, JSON.stringify(routesRes.body));
  assert.equal(routesRes.body.routes[0].steps.length, 2);
  assert.equal(routesRes.body.routes[0].steps[0].stage_name, 'CNC Milling');
  assert.equal(String(routesRes.body.routes[0].steps[0].machine_id), String(machineId));

  // Idempotent second call returns existing order without duplicating.
  const conv2 = await ctx.call('POST', `/api/quotes/${quote.id}/convert-to-order`, {
    poNumber: 'PO-CNC-77',
  });
  assert.equal(conv2.status, 200);
  assert.equal(conv2.body.alreadyConverted, true);
  assert.equal(conv2.body.orders[0].id, conv1.body.orders[0].id);

  // Editing a converted quote is refused.
  const editConverted = await ctx.call('PUT', `/api/quotes/${quote.id}`, {
    clientId,
    lines: [{ title: 'Changed', quantity: 1, unitPrice: 10 }],
  });
  assert.equal(editConverted.status, 409);

  // Changelog recorded the quote mutations.
  const cl = await ctx.backend.all("SELECT * FROM changelog WHERE table_name = 'quotes' AND record_id = ?", [quote.id]);
  assert.ok(cl.length >= 2);
});
