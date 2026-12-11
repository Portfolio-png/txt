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

// Owner, 2026-12-12: "for our orders we don't need an item ... we'll collect
// them as unique". An order is taken in from the customer's file, the CNC
// program, the client, pieces and PO; nobody makes a part first.
test('Work Orders: an order is taken in from a file with no part made first', async () => {
  const ctx = await boot({ workspaceMode: 'cnc' });
  try {
    const cRes = await ctx.call('POST', '/api/clients', { name: 'Precision Auto' });
    const clientId = cRes.body.client?.id || cRes.body.id;
    const mRes = await ctx.call('POST', '/api/machines', {
      name: 'HAAS VF-2',
      assetId: 'CNC-VF2',
      status: 'active',
    });
    const machineId = mRes.body.machine?.id || mRes.body.id;

    const refused = [
      [{ quantity: 200 }, 'client_required'],
      [{ clientId, quantity: 0 }, 'quantity_invalid'],
      [{ clientId, quantity: '12.5' }, 'quantity_invalid'],
      [{ clientId, quantity: 200, poDate: '2026-02-31' }, 'po_date_invalid'],
      [{ clientId, quantity: 200, machineId: 999999 }, 'machine_invalid'],
    ];
    for (const [body, code] of refused) {
      const res = await ctx.call('POST', '/api/work-orders/intake', body);
      assert.equal(res.status, 400, JSON.stringify(res.body));
      assert.equal(res.body.code, code);
    }
    const none = await ctx.call('GET', '/api/work-orders');
    assert.equal(none.body.workOrders.length, 0, 'a refused order leaves nothing behind');

    const body = {
      clientId,
      quantity: 200,
      poNumber: 'PO-7781',
      poDate: '2026-12-10',
      cadFileKey: 'generic/test/bracket.step',
      cadFileName: 'bracket.step',
      programFileKey: 'generic/test/bracket.nc',
      programFileName: 'bracket.nc',
      machineId,
    };
    const first = await ctx.call('POST', '/api/work-orders/intake', body);
    assert.ok(first.status === 200 || first.status === 201, JSON.stringify(first.body));
    const wo = first.body.workOrder;
    assert.equal(wo.itemName, 'bracket', 'named after the file');
    assert.equal(wo.targetQty, 200);
    assert.equal(wo.clientName, 'Precision Auto');
    assert.equal(wo.machineName, 'HAAS VF-2');
    assert.equal(wo.poNumber, 'PO-7781');
    assert.equal(wo.poDate, '2026-12-10');
    assert.equal(wo.programFileName, 'bracket.nc');
    assert.equal(wo.cadFileName, 'bracket.step');
    assert.ok(wo.itemId > 0 && wo.orderItemId > 0, 'the part and the order line were made for it');
    assert.match(wo.orderNo, /^ORD-\d{4}-\d{4}$/);

    // The same file again is another order with its own part record.
    const second = await ctx.call('POST', '/api/work-orders/intake', { ...body, quantity: 500, machineId: undefined });
    assert.ok(second.status === 200 || second.status === 201, JSON.stringify(second.body));
    assert.notEqual(second.body.workOrder.itemId, wo.itemId);
    assert.notEqual(second.body.workOrder.orderNo, wo.orderNo);
    assert.equal(second.body.workOrder.machineId, null, 'no machine yet is allowed');

    // The order book reads it like any other order.
    const orders = await ctx.call('GET', `/api/orders`);
    const line = (orders.body.orders || orders.body).find((o) => o.id === wo.orderItemId);
    assert.ok(line, 'the order line is in the order book');
    assert.equal(Number(line.quantity), 200);

    // The program is often written later: attached, replaced, and logged.
    const later = await ctx.call('PATCH', `/api/work-orders/${second.body.workOrder.id}/details`, {
      programFileKey: 'generic/test/bracket-v2.nc',
      programFileName: 'bracket-v2.nc',
    });
    assert.equal(later.status, 200, JSON.stringify(later.body));
    assert.equal(later.body.workOrder.programFileName, 'bracket-v2.nc');
    assert.equal(later.body.workOrder.poNumber, 'PO-7781', 'what was not sent is kept');
    assert.ok(later.body.workOrder.logs.some((l) => l.eventType === 'program_attached'));

    // It dispatches against its own order line, as a converted quote's does.
    const done = await ctx.call('PATCH', `/api/work-orders/${wo.id}/progress`, { completedQty: 200, status: 'done' });
    assert.equal(done.status, 200, JSON.stringify(done.body));
    const out = await ctx.call('POST', `/api/work-orders/${wo.id}/dispatch`, { quantity: 200 });
    assert.equal(out.status, 200, JSON.stringify(out.body));
    assert.ok(out.body.challanId > 0);

    // From the order form: one order, its own code and dates, as a draft,
    // and each 3D file its own part with its own program, pieces and machine.
    const badPart = await ctx.call('POST', '/api/work-orders/intake', {
      clientId,
      parts: [
        { cadFileKey: 'generic/test/a.step', cadFileName: 'a.step', quantity: 5 },
        { cadFileKey: 'generic/test/b.step', cadFileName: 'b.step', quantity: 0 },
      ],
    });
    assert.equal(badPart.status, 400);
    assert.equal(badPart.body.code, 'quantity_invalid');
    assert.match(badPart.body.error, /^Part 2:/, 'says which part');
    const before = await ctx.call('GET', '/api/work-orders');
    const countBefore = before.body.workOrders.length;

    const form = await ctx.call('POST', '/api/work-orders/intake', {
      clientId,
      orderNo: 'CNC-0042',
      status: 'draft',
      startDate: '2026-12-12',
      endDate: '2026-12-20',
      poNumber: 'PO-9001',
      parts: [
        {
          cadFileKey: 'generic/test/housing.step',
          cadFileName: 'housing.step',
          programFileKey: 'generic/test/housing.nc',
          programFileName: 'housing.nc',
          quantity: 200,
          machineId,
        },
        {
          cadFileKey: 'generic/test/lid.stl',
          cadFileName: 'lid.stl',
          programFileKey: 'generic/test/lid.nc',
          programFileName: 'lid.nc',
          quantity: 500,
        },
      ],
    });
    assert.ok(form.status === 200 || form.status === 201, JSON.stringify(form.body));
    const [housing, lid] = form.body.workOrders;
    assert.equal(form.body.workOrders.length, 2);
    assert.equal(form.body.workOrder.id, housing.id, 'the first part answers as workOrder');
    assert.equal(housing.orderNo, 'CNC-0042');
    assert.equal(lid.orderNo, 'CNC-0042', 'one order');
    assert.equal(housing.itemName, 'housing');
    assert.equal(lid.itemName, 'lid');
    assert.equal(housing.programFileName, 'housing.nc');
    assert.equal(lid.programFileName, 'lid.nc');
    assert.equal(housing.targetQty, 200);
    assert.equal(lid.targetQty, 500);
    assert.equal(housing.machineName, 'HAAS VF-2');
    assert.equal(lid.machineId, null);
    assert.notEqual(housing.itemId, lid.itemId);
    assert.notEqual(housing.orderItemId, lid.orderItemId, 'a line each');
    const after = await ctx.call('GET', '/api/work-orders');
    assert.equal(after.body.workOrders.length, countBefore + 2, 'the refused order left nothing');
    const book = await ctx.call('GET', `/api/orders`);
    const lines = (book.body.orders || book.body).filter((o) => o.orderNo === 'CNC-0042');
    assert.deepEqual(lines.map((l) => Number(l.quantity)).sort((x, y) => x - y), [200, 500]);
    for (const line of lines) {
      assert.equal(line.status, 'draft');
      assert.equal(String(line.startDate).slice(0, 10), '2026-12-12');
      assert.equal(String(line.endDate).slice(0, 10), '2026-12-20');
    }
  } finally {
    await ctx.close();
  }
});
