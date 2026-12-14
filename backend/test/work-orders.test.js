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

// Owner, 2026-12-13: "1. order is created 2. then that order is handed out to
// machines ... assign order with custom pcs to machines in shop floor".
test('Work Orders: an order\'s pieces are handed out to machines, and its part saved as an item', async () => {
  const ctx = await boot({ workspaceMode: 'cnc' });
  try {
    const cRes = await ctx.call('POST', '/api/clients', { name: 'Precision Auto' });
    const clientId = cRes.body.client?.id || cRes.body.id;
    const machine = async (name, status = 'active') => {
      const res = await ctx.call('POST', '/api/machines', { name, assetId: name, status });
      return Number(res.body.machine?.id || res.body.id);
    };
    const vmc1 = await machine('VMC 1');
    const vmc2 = await machine('VMC 2');
    const down = await machine('Lathe', 'maintenance');

    const made = await ctx.call('POST', '/api/work-orders/intake', {
      clientId,
      orderNo: 'CNC-7',
      parts: [{
        cadFileKey: 'generic/test/housing.step', cadFileName: 'housing.step',
        programFileKey: 'generic/test/housing.nc', programFileName: 'housing.nc',
        quantity: 200,
      }],
    });
    const wo = made.body.workOrder;
    assert.deepEqual(wo.machines, [], 'an order is made with nothing handed out');
    const orderStatus = async () => {
      const res = await ctx.call('GET', '/api/orders');
      return (res.body.orders || res.body).find((o) => o.id === wo.orderItemId).status;
    };
    assert.equal(await orderStatus(), 'inProgress', 'saving the order starts its pipeline');

    const hand = (machineId, quantity) =>
      ctx.call('PUT', `/api/work-orders/${wo.id}/machines/${machineId}`, { quantity });
    const holds = (res) => res.body.workOrder.machines.map((m) => [m.machineName, m.quantity, m.completedQty, m.status]);

    // Any number of pieces, to any machine that works.
    let res = await hand(vmc1, 120);
    assert.equal(res.status, 200, JSON.stringify(res.body));
    assert.deepEqual(holds(res), [['VMC 1', 120, 0, 'queued']]);
    assert.equal(res.body.workOrder.machineId, vmc1);
    res = await hand(vmc1, 120);
    assert.deepEqual(holds(res), [['VMC 1', 120, 0, 'queued']], 'sent twice is once');
    res = await hand(vmc2, 81);
    assert.equal(res.status, 409);
    assert.equal(res.body.code, 'not_enough_left');
    assert.match(res.body.error, /Only 80 more pieces of housing/);
    res = await hand(down, 10);
    assert.equal(res.body.code, 'machine_not_available');
    res = await hand(999999, 10);
    assert.equal(res.body.code, 'machine_invalid');
    for (const bad of ['12.5', -1, '']) {
      res = await hand(vmc2, bad);
      assert.equal(res.status, 400, `${bad} is not a number of pieces`);
    }
    res = await hand(vmc2, 80);
    assert.deepEqual(holds(res), [['VMC 1', 120, 0, 'queued'], ['VMC 2', 80, 0, 'queued']]);
    assert.equal(res.body.workOrder.machineId, null, 'no one machine');
    assert.equal(res.body.workOrder.machineName, 'VMC 1, VMC 2');
    const queue = await ctx.call('GET', `/api/work-orders?machineId=${vmc2}`);
    assert.equal(queue.body.workOrders.length, 1, 'it is in each machine\'s queue');
    assert.equal(res.body.workOrder.status, 'queued', 'handed out is not started');

    // Pieces are counted on the machine that made them.
    const progress = (body) => ctx.call('PATCH', `/api/work-orders/${wo.id}/progress`, body);
    res = await progress({ completedDelta: 5 });
    assert.equal(res.body.code, 'machine_required', 'shared: it has to be said which machine');
    res = await progress({ machineId: down, completedDelta: 5 });
    assert.equal(res.body.code, 'machine_not_holding');
    res = await progress({ machineId: vmc2, status: 'in_progress' });
    assert.equal(res.body.workOrder.status, 'in_progress');
    assert.equal(await orderStatus(), 'inProgress', 'the order book follows the floor');
    res = await progress({ machineId: vmc1, completedDelta: 40, scrapDelta: 2 });
    assert.deepEqual(holds(res), [['VMC 1', 120, 40, 'in_progress'], ['VMC 2', 80, 0, 'in_progress']]);
    assert.equal(res.body.workOrder.completedQty, 40);
    assert.equal(res.body.workOrder.scrapQty, 2);

    // Taking back never loses what was made.
    res = await hand(vmc1, 39);
    assert.equal(res.body.code, 'already_made');
    res = await hand(vmc1, 40);
    assert.deepEqual(holds(res)[0], ['VMC 1', 40, 40, 'done']);
    res = await ctx.call('PATCH', `/api/work-orders/${wo.id}/machine`, { machineId: vmc2 });
    assert.equal(res.body.code, 'split_across_machines');
    res = await hand(vmc2, 160);
    assert.equal(res.status, 200, 'the 80 taken back can go to the other');
    res = await progress({ machineId: vmc2, completedDelta: 160 });
    assert.equal(res.body.workOrder.status, 'done');
    assert.equal(res.body.workOrder.completedQty, 200);
    assert.equal(await orderStatus(), 'inProgress', 'made, and still to be inspected, packed and sent');
    const log = res.body.workOrder.logs.map((l) => l.eventType);
    assert.equal(log.filter((e) => e === 'machine_assigned').length, 3);
    assert.equal(log.filter((e) => e === 'machine_released').length, 1);

    // No item was made by anyone: the order's part is kept out of the master …
    const part = async () => (await ctx.call('GET', `/api/items/${wo.itemId}`)).body.item;
    assert.equal((await part()).orderOnly, true);
    const lookup = await ctx.call('GET', '/api/search?q=housing');
    assert.ok(!JSON.stringify(lookup.body).includes('housing (CNC-7)'), 'and out of the search');
    // … until it is saved as one, with its 3D file and program.
    let saved = await ctx.call('POST', `/api/work-orders/${wo.id}/save-as-item`, { name: 'Housing, left' });
    assert.equal(saved.status, 200, JSON.stringify(saved.body));
    assert.equal(saved.body.alreadySaved, false);
    const item = await part();
    assert.equal(item.orderOnly, false);
    assert.equal(item.name, 'Housing, left');
    assert.equal(item.displayName, 'Housing, left');
    assert.equal(item.cadFileName, 'housing.step');
    assert.deepEqual(item.attachments.map((a) => [a.label, a.fileName]), [['CNC program', 'housing.nc']]);
    saved = await ctx.call('POST', `/api/work-orders/${wo.id}/save-as-item`, { name: 'Another name' });
    assert.equal(saved.body.alreadySaved, true);
    assert.equal((await part()).name, 'Housing, left', 'saved once; the master is where it is renamed');
  } finally {
    await ctx.close();
  }
});

// Owner, 2026-12-14: "add a pipeline while entering the order, and there will
// be a standard or a default pipeline that will be used … once the order is
// saved, at that moment, that pipeline starts".
test('Pipelines: an order is given one, saving it starts it, and it ends when the order has gone', async () => {
  const ctx = await boot({ workspaceMode: 'cnc' });
  try {
    const cRes = await ctx.call('POST', '/api/clients', { name: 'Precision Auto' });
    const clientId = cRes.body.client?.id || cRes.body.id;
    const mRes = await ctx.call('POST', '/api/machines', { name: 'VMC 1', assetId: 'VMC 1', status: 'active' });
    const vmc = Number(mRes.body.machine?.id || mRes.body.id);
    const lines = async (orderNo) => {
      const res = await ctx.call('GET', '/api/orders');
      return (res.body.orders || res.body).filter((o) => o.orderNo === orderNo);
    };
    const take = (orderNo, more = {}) =>
      ctx.call('POST', '/api/work-orders/intake', {
        clientId, orderNo, parts: [{ partName: orderNo, quantity: 10 }], ...more,
      });
    const names = (wo) => wo.stages.map((s) => s.name);
    const statuses = (wo) => wo.stages.map((s) => s.status[0]).join('');
    const move = (wo, seq) => ctx.call('PUT', `/api/work-orders/${wo.id}/stage`, { seq });

    // The standard pipeline is there without anyone making it, once.
    const [a, b] = await Promise.all([
      ctx.call('GET', '/api/process-stages/pipelines'),
      ctx.call('GET', '/api/process-stages/pipelines'),
    ]);
    assert.equal(a.status, 200, JSON.stringify(a.body));
    assert.deepEqual(a.body.pipelines, b.body.pipelines);
    assert.equal(a.body.pipelines.length, 1);
    const [standard] = a.body.pipelines;
    assert.equal(standard.name, 'Standard');
    assert.equal(standard.isDefault, true);
    assert.deepEqual(
      standard.stages.map((s) => s.name),
      ['Material processing', 'Pre-processing', 'Turning', 'Milling', 'Drilling', 'Polishing', 'Post-processing'],
    );

    // Another one, its stages said by name: a known name is that stage.
    const make = (body) => ctx.call('POST', '/api/process-stages/pipelines', body);
    for (const [body, code] of [
      [{ name: '', stages: ['Turning'] }, 'pipeline_name_required'],
      [{ name: 'Turned', stages: [] }, 'pipeline_empty'],
      [{ name: 'Turned', stages: ['Turning', 'Balancing', 'turning'] }, 'route_stage_repeated'],
    ]) {
      const res = await make(body);
      assert.equal(res.status, 400, JSON.stringify(res.body));
      assert.equal(res.body.code, code);
    }
    const master = await ctx.call('GET', '/api/process-stages');
    assert.ok(!master.body.stages.some((s) => s.name === 'Balancing'), 'a refused pipeline adds no stage');
    assert.equal((await make({ name: 'standard', stages: ['Turning'] })).body.code, 'pipeline_exists');
    const turned = (await make({ name: 'Turned', stages: ['pre-processing', 'Turning', 'Anodising'] })).body.pipeline;
    assert.deepEqual(turned.stages.map((s) => s.name), ['Pre-processing', 'Turning', 'Anodising']);
    assert.equal(turned.stages[1].stageId, standard.stages[2].stageId);
    assert.equal(turned.isDefault, false);

    // An order that says nothing goes through the standard one, from the
    // first stage, from the moment it is saved.
    let res = await take('CNC-1');
    assert.equal(res.status, 200, JSON.stringify(res.body));
    let wo = res.body.workOrder;
    assert.ok(wo.logs.length && wo.logs.every((l) => l.actorUserId > 0), 'the log says who');
    assert.equal(wo.pipelineName, 'Standard');
    assert.equal(names(wo).length, 7);
    assert.equal(statuses(wo), 'iwwwwww');
    assert.ok(wo.stages[0].startedAt);
    assert.equal((await lines('CNC-1'))[0].status, 'inProgress');
    assert.equal((await ctx.call('GET', '/api/work-orders')).body.workOrders[0].stages.length, 7, 'the list carries it');

    // Choosing one that is not there makes nothing.
    res = await take('CNC-X', { pipelineId: 999999 });
    assert.equal(res.body.code, 'pipeline_invalid');
    assert.equal((await lines('CNC-X')).length, 0);

    // Moved by hand: said as the stage it is to be at, so twice is once.
    res = await move(wo, 2);
    assert.equal(statuses(res.body.workOrder), 'diwwwww');
    assert.ok(res.body.workOrder.stages[0].completedAt);
    res = await move(wo, 2);
    const events = (w) => w.logs.filter((l) => l.eventType.startsWith('stage_')).map((l) => `${l.eventType} ${l.note}`).reverse();
    assert.deepEqual(events(res.body.workOrder), ['stage_entered Material processing', 'stage_exited Material processing', 'stage_entered Pre-processing']);
    for (const bad of [0, 9, 'x', undefined]) {
      res = await move(wo, bad);
      assert.equal(res.status, 400, `${bad} is not a stage`);
    }

    // Put back at the first, a machine starting the part takes it to Turning;
    // the stage it jumped has no times. Its last piece takes it past.
    await move(wo, 1);
    await ctx.call('PUT', `/api/work-orders/${wo.id}/machines/${vmc}`, { quantity: 10 });
    res = await ctx.call('PATCH', `/api/work-orders/${wo.id}/progress`, { machineId: vmc, completedDelta: 4 });
    wo = res.body.workOrder;
    assert.equal(statuses(wo), 'ddiwwww');
    assert.equal(wo.stages[1].startedAt, null);
    assert.equal(wo.stages[1].completedAt, null);
    res = await ctx.call('PATCH', `/api/work-orders/${wo.id}/progress`, { machineId: vmc, completedDelta: 6 });
    assert.equal(statuses(res.body.workOrder), 'dddiwww');
    // Back for rework, and on again; the floor never pulls it back itself.
    res = await move(wo, 3);
    assert.equal(statuses(res.body.workOrder), 'ddiwwww');
    res = await move(wo, 6);
    res = await ctx.call('PATCH', `/api/work-orders/${wo.id}/progress`, { machineId: vmc, completedDelta: -1 });
    assert.equal(statuses(res.body.workOrder), 'dddddiw');

    // Sent: whatever stage it was at, the pipeline is over and so is the order.
    assert.equal((await lines('CNC-1'))[0].status, 'inProgress');
    res = await ctx.call('POST', `/api/work-orders/${wo.id}/dispatch`, {});
    assert.equal(res.status, 200, JSON.stringify(res.body));
    assert.equal(statuses(res.body.workOrder), 'ddddddd');
    assert.equal((await lines('CNC-1'))[0].status, 'completed');
    assert.equal((await move(wo, 1)).status, 409, 'nothing moves once it has gone');

    // A draft waits, and starts when it is taken on.
    res = await take('CNC-2', { status: 'draft', pipelineId: turned.id });
    wo = res.body.workOrder;
    assert.equal(wo.pipelineName, 'Turned');
    assert.equal(statuses(wo), 'www');
    let [line] = await lines('CNC-2');
    assert.equal(line.status, 'draft');
    res = await ctx.call('PATCH', `/api/orders/${line.id}/lifecycle`, { status: 'notStarted' });
    assert.equal(res.status, 200, JSON.stringify(res.body));
    assert.equal(res.body.order.status, 'inProgress');
    wo = (await ctx.call('GET', `/api/work-orders/${wo.id}`)).body.workOrder;
    assert.equal(statuses(wo), 'iww');

    // Another pipeline can be given while it is at the first stage, not after.
    const give = (pipelineId) => ctx.call('PUT', `/api/work-orders/${wo.id}/pipeline`, { pipelineId });
    res = await give(standard.id);
    assert.equal(statuses(res.body.workOrder), 'iwwwwww');
    res = await give(turned.id);
    assert.equal(statuses(res.body.workOrder), 'iww');
    await move(wo, 2);
    res = await give(standard.id);
    assert.equal(res.body.code, 'pipeline_under_way');
    assert.match(res.body.error, /CNC-2 is already at Turning/);

    // Changing a pipeline leaves the orders running on it as they were, and a
    // stage it goes through cannot be deleted.
    const edit = (id, body) => ctx.call('PUT', `/api/process-stages/pipelines/${id}`, body);
    res = await edit(turned.id, { name: 'Turned', stages: ['Turning', 'Anodising'], isDefault: true });
    assert.equal(res.status, 200, JSON.stringify(res.body));
    assert.equal(res.body.pipeline.isDefault, true);
    wo = (await ctx.call('GET', `/api/work-orders/${wo.id}`)).body.workOrder;
    assert.deepEqual(names(wo), ['Pre-processing', 'Turning', 'Anodising']);
    res = await ctx.call('DELETE', `/api/process-stages/${turned.stages[2].stageId}`);
    assert.equal(res.body.code, 'stage_in_use');
    res = await ctx.call('DELETE', `/api/process-stages/pipelines/${turned.id}`);
    assert.equal(res.body.code, 'pipeline_is_default');
    res = await take('CNC-3');
    assert.equal(res.body.workOrder.pipelineName, 'Turned', 'the default is what an order gets');
    res = await ctx.call('DELETE', `/api/process-stages/pipelines/${standard.id}`);
    assert.equal(res.status, 200, JSON.stringify(res.body));
    assert.equal((await ctx.call('GET', '/api/process-stages/pipelines')).body.pipelines.length, 1);

    // Every stage finished by hand is the order finished too.
    wo = (await take('CNC-4')).body.workOrder;
    res = await move(wo, 3);
    assert.equal(statuses(res.body.workOrder), 'dd');
    assert.equal((await lines('CNC-4'))[0].status, 'completed');
    res = await move(wo, 2);
    assert.equal((await lines('CNC-4'))[0].status, 'inProgress', 'and it can be taken back');
  } finally {
    await ctx.close();
  }
});

// Owner, 2026-12-14: "user can deselect any of this step then and there in
// order … and that custom pipeline will be the instance of that pipeline for
// that order".
test('An order leaves out the stages it does not need, and the pipeline stays as it is', async () => {
  const ctx = await boot({ workspaceMode: 'cnc' });
  try {
    const cRes = await ctx.call('POST', '/api/clients', { name: 'Atlas Pumps' });
    const clientId = cRes.body.client?.id || cRes.body.id;
    const mRes = await ctx.call('POST', '/api/machines', { name: 'Lathe 1', assetId: 'LATHE 1', status: 'active' });
    const lathe = Number(mRes.body.machine?.id || mRes.body.id);
    const [standard] = (await ctx.call('GET', '/api/process-stages/pipelines')).body.pipelines;
    const id = Object.fromEntries(standard.stages.map((s) => [s.name, s.stageId]));
    const take = (orderNo, skipped, more = {}) =>
      ctx.call('POST', '/api/work-orders/intake', {
        clientId, orderNo, parts: [{ partName: orderNo, quantity: 10 }],
        pipelineId: standard.id, skipStageIds: skipped.map((name) => id[name]), ...more,
      });
    const statuses = (wo) => wo.stages.map((s) => s.status[0]).join('');
    const move = async (wo, seq) =>
      (await ctx.call('PUT', `/api/work-orders/${wo.id}/stage`, { seq })).body.workOrder;
    const skip = (wo, ...skipped) =>
      ctx.call('PUT', `/api/work-orders/${wo.id}/skipped-stages`, { stageIds: skipped.map((name) => id[name]) });
    const line = async (orderNo) =>
      (await ctx.call('GET', '/api/orders')).body.orders.find((o) => o.orderNo === orderNo);

    // It starts at the first stage it does go through.
    let wo = (await take('SK-1', ['Material processing', 'Turning', 'Drilling'])).body.workOrder;
    assert.equal(statuses(wo), 'siswsww');
    assert.equal(wo.pipelineName, 'Standard');
    assert.equal(wo.stages[0].startedAt, null);
    const logged = wo.logs.map((l) => `${l.eventType} ${l.note}`);
    assert.ok(logged.includes('stage_skipped Turning'), logged.join(', '));
    assert.ok(wo.logs.every((l) => l.actorUserId > 0));
    const after = (await ctx.call('GET', '/api/process-stages/pipelines')).body.pipelines[0];
    assert.deepEqual(after, standard, 'the pipeline itself is not changed');
    assert.equal(statuses((await take('SK-2', [])).body.workOrder), 'iwwwwww', 'nor is the next order');

    // Put at a stage it does without, it lands at the next one it goes through.
    assert.equal(statuses(await move(wo, 3)), 'sdsisww');
    assert.equal(statuses(await move(wo, 5)), 'sdsdsiw');
    assert.equal(statuses(await move(wo, 2)), 'siswsww');

    // A machine takes it to the first cutting stage it has, and past it.
    await ctx.call('PUT', `/api/work-orders/${wo.id}/machines/${lathe}`, { quantity: 10 });
    const made = async (completedDelta) =>
      (await ctx.call('PATCH', `/api/work-orders/${wo.id}/progress`, { machineId: lathe, completedDelta })).body.workOrder;
    assert.equal(statuses(await made(4)), 'sdsisww');
    assert.equal(statuses(await made(6)), 'sdsdsiw');

    // Left out and put back after it was taken, only ahead of where it is.
    let res = await skip(wo, 'Material processing', 'Turning', 'Drilling', 'Post-processing');
    assert.equal(res.status, 200, JSON.stringify(res.body));
    assert.equal(statuses(res.body.workOrder), 'sdsdsis');
    res = await skip(wo, 'Material processing', 'Turning', 'Drilling');
    assert.equal(statuses(res.body.workOrder), 'sdsdsiw');
    for (const [skipped, stage] of [
      [['Material processing', 'Drilling'], 'Turning'],
      [['Material processing', 'Turning', 'Drilling', 'Polishing'], 'Polishing'],
    ]) {
      res = await skip(wo, ...skipped);
      assert.equal(res.status, 409);
      assert.equal(res.body.code, 'stage_reached');
      assert.match(res.body.error, new RegExp(`SK-1 is already at or past ${stage}`));
    }
    assert.equal((await ctx.call('PUT', `/api/work-orders/${wo.id}/skipped-stages`, {})).body.code, 'stages_required');

    // The last one it goes through finished is the order finished.
    assert.equal((await line('SK-1')).status, 'inProgress');
    await skip(wo, 'Material processing', 'Turning', 'Drilling', 'Post-processing');
    assert.equal(statuses(await move(wo, 7)), 'sdsdsds');
    assert.equal((await line('SK-1')).status, 'completed');

    // Nothing left is refused before anything is made.
    res = await take('SK-3', Object.keys(id));
    assert.equal(res.status, 400);
    assert.equal(res.body.code, 'stages_none_left');
    assert.equal(await line('SK-3'), undefined);

    // A draft is changed freely and starts at what is left of it.
    wo = (await take('SK-4', ['Milling'], { status: 'draft' })).body.workOrder;
    assert.equal(statuses(wo), 'wwwswww');
    res = await skip(wo, 'Material processing', 'Pre-processing');
    assert.equal(statuses(res.body.workOrder), 'sswwwww');
    assert.equal((await skip(wo, ...Object.keys(id))).body.code, 'stages_none_left');
    await ctx.call('PATCH', `/api/orders/${(await line('SK-4')).id}/lifecycle`, { status: 'notStarted' });
    wo = (await ctx.call('GET', `/api/work-orders/${wo.id}`)).body.workOrder;
    assert.equal(statuses(wo), 'ssiwwww');
    // At the first of them it can still be given another pipeline.
    res = await ctx.call('PUT', `/api/work-orders/${wo.id}/pipeline`, { pipelineId: standard.id });
    assert.equal(statuses(res.body.workOrder), 'iwwwwww');
  } finally {
    await ctx.close();
  }
});
