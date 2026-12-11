'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

async function boot({ workspaceMode = 'cnc' } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-work-orders-'));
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
    const text = await res.text();
    let json = null;
    try {
      json = JSON.parse(text);
    } catch (_) {}
    return { status: res.status, body: json, text };
  };

  const close = async () => {
    await new Promise((resolve) => server.close(resolve));
    await backend.closeDb();
    fs.rmSync(dir, { recursive: true, force: true });
  };
  return { call, close };
}

test('Work Orders: auto-created from Quote conversion, machine queue, piece progress, and idempotent dispatch', async () => {
  const ctx = await boot({ workspaceMode: 'cnc' });

  try {
    // 1. Seed a client and two CNC machines.
    const cRes = await ctx.call('POST', '/api/clients', { name: 'Precision Auto' });
    assert.equal(cRes.status, 201, JSON.stringify(cRes.body));
    const clientId = cRes.body.client?.id || cRes.body.id;

    const mRes = await ctx.call('POST', '/api/machines', {
      name: 'HAAS VF-2',
      assetId: 'CNC-VF2',
      status: 'active',
    });
    assert.ok(mRes.status === 200 || mRes.status === 201, JSON.stringify(mRes.body));
    const machineId = mRes.body.machine?.id || mRes.body.id;

    const m2Res = await ctx.call('POST', '/api/machines', {
      name: 'Mazak Lathe',
      assetId: 'CNC-LATHE',
      status: 'active',
    });
    assert.ok(m2Res.status === 200 || m2Res.status === 201, JSON.stringify(m2Res.body));
    const machine2Id = m2Res.body.machine?.id || m2Res.body.id;

    // 2. Create a quote and convert it to an order.
    const qRes = await ctx.call('POST', '/api/quotes', {
      clientId,
      lines: [
        {
          title: 'Spindle Flange',
          cadFileKey: 'generic/test/spindle.stl',
          cadFileName: 'spindle.stl',
          cadFormat: 'STL',
          materialName: 'EN19',
          machineId,
          machineName: 'HAAS VF-2',
          routeSteps: [
            { seq: 1, stageName: 'CNC Milling', machineId, machineName: 'HAAS VF-2', estimatedMinutes: 45 },
            { seq: 2, stageName: 'Deburr & QC', estimatedMinutes: 10 },
          ],
          quantity: 10,
          unitPrice: 750,
          setupFee: 500,
        },
      ],
    });
    assert.equal(qRes.status, 201, JSON.stringify(qRes.body));
    const quoteId = qRes.body.quote.id;

    const convRes = await ctx.call('POST', `/api/quotes/${quoteId}/convert-to-order`, {
      poNumber: 'PO-WO-1',
    });
    assert.equal(convRes.status, 201, JSON.stringify(convRes.body));

    // 3. Work orders were auto-created for each CNC route step.
    const woList = await ctx.call('GET', '/api/work-orders');
    assert.equal(woList.status, 200, JSON.stringify(woList.body));
    assert.equal(woList.body.workOrders.length, 2);

    const step1 = woList.body.workOrders.find((w) => w.stepSeq === 1);
    assert.ok(step1, 'Step 1 work order created');
    assert.equal(step1.targetQty, 10);
    assert.equal(step1.machineId, Number(machineId));
    assert.equal(step1.status, 'queued');

    // 4. Reassign machine + record pieces done & scrap.
    const assignRes = await ctx.call('PATCH', `/api/work-orders/${step1.id}/machine`, {
      machineId: machine2Id,
    });
    assert.equal(assignRes.status, 200, JSON.stringify(assignRes.body));
    assert.equal(assignRes.body.workOrder.machineId, Number(machine2Id));

    const p1 = await ctx.call('PATCH', `/api/work-orders/${step1.id}/progress`, {
      completedDelta: 6,
      scrapDelta: 1,
      note: 'Shift A batch',
    });
    assert.equal(p1.status, 200, JSON.stringify(p1.body));
    assert.equal(p1.body.workOrder.completedQty, 6);
    assert.equal(p1.body.workOrder.scrapQty, 1);
    assert.equal(p1.body.workOrder.status, 'in_progress');

    const p2 = await ctx.call('PATCH', `/api/work-orders/${step1.id}/progress`, {
      completedDelta: 4,
    });
    assert.equal(p2.status, 200);
    assert.equal(p2.body.workOrder.completedQty, 10);
    assert.equal(p2.body.workOrder.status, 'done');

    // 5. Idempotent dispatch creates a Delivery Challan and links it.
    const d1 = await ctx.call('POST', `/api/work-orders/${step1.id}/dispatch`, {
      quantity: 10,
      notes: 'Ready for customer pickup',
    });
    assert.ok(d1.status === 200 || d1.status === 201, JSON.stringify(d1.body));
    assert.equal(d1.body.alreadyDispatched, false);
    assert.equal(d1.body.workOrder.status, 'dispatched');
    assert.ok(d1.body.challanId > 0);

    const d2 = await ctx.call('POST', `/api/work-orders/${step1.id}/dispatch`, {
      quantity: 10,
    });
    assert.equal(d2.status, 200);
    assert.equal(d2.body.alreadyDispatched, true);
    assert.equal(d2.body.challanId, d1.body.challanId);

    // 6. Verify detail includes progress & dispatch logs.
    const detailRes = await ctx.call('GET', `/api/work-orders/${step1.id}`);
    assert.equal(detailRes.status, 200);
    assert.ok(detailRes.body.workOrder.logs.length >= 4);
  } finally {
    await ctx.close();
  }
});
