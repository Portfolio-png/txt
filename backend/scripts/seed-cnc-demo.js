'use strict';

// Sample clients, machines, benches, people, pipelines and orders for a CNC workspace,
// to look at the flow with something in it. All of it is made up.
//
//   node scripts/seed-cnc-demo.js                       http://localhost:18080
//   node scripts/seed-cnc-demo.js http://localhost:9000
//
// It signs in and saves the way the app does, with the server running, so the
// server's rules apply and an open app shows it at once. It only adds: what is
// already there by name or order number is left as it is, so it can be run
// again. It signs in as the development super admin unless PAPER_SEED_EMAIL
// and PAPER_SEED_PASSWORD say otherwise, and only to a server on this
// computer whose workspace is CNC.

const baseUrl = (process.argv[2] || 'http://localhost:18080').replace(/\/+$/, '');

const MACHINES = [
  { name: 'Haas VF-2', assetId: 'CNC-01', makeModel: 'Haas VF-2', status: 'active' },
  { name: 'BFW Agni 45', assetId: 'CNC-02', makeModel: 'BFW Agni 45', status: 'active' },
  { name: 'Ace Jobber XL', assetId: 'CNC-03', makeModel: 'Ace Jobber XL', status: 'active' },
  { name: 'Radial drill', assetId: 'DRL-01', makeModel: 'Batliboi BR-618', status: 'active' },
  { name: 'Polishing machine', assetId: 'POL-01', makeModel: '', status: 'active' },
  { name: 'Surface grinder', assetId: 'GRD-01', makeModel: 'HMT SFW-1', status: 'maintenance' },
];

const BENCHES = ['Deburring bench', 'Inspection bench', 'Packing bench'];

const CLIENTS = ['Sample Autotech', 'Sample Hydraulics', 'Sample Pumps', 'Sample Robotics'];

const PEOPLE = [
  { name: 'Sample Operator A', role: 'VMC operator' },
  { name: 'Sample Operator B', role: 'Lathe operator' },
  { name: 'Sample Operator C', role: 'Finishing' },
];

const PIPELINES = [
  { name: 'Turned parts', stages: ['Material processing', 'Turning', 'Drilling', 'Polishing'] },
  { name: 'Milled parts', stages: ['Material processing', 'Milling', 'Drilling', 'Post-processing'] },
  { name: 'Prototype', stages: ['Pre-processing', 'Milling', 'Inspection'] },
  { name: 'Turned and milled parts', stages: ['Material processing', 'Turning', 'Milling', 'Drilling', 'Inspection', 'Packing'] },
];

const day = (offset) => new Date(Date.now() + offset * 86400000).toISOString().slice(0, 10);

// `give`: pieces handed to each machine. `made`: pieces each has finished.
// `stage`: the stage the part is put at. `without`: stages left out.
const ORDERS = [
  { orderNo: 'S-101', client: 'Sample Autotech', pipeline: 'Milled parts', due: 7,
    parts: [{ partName: 'Gearbox cover', quantity: 40 }, { partName: 'Mounting plate', quantity: 80 }] },
  { orderNo: 'S-102', client: 'Sample Hydraulics', pipeline: 'Turned parts', without: ['Drilling'], due: 5,
    parts: [{ partName: 'Piston rod', quantity: 60, stage: 'Turning', give: { 'Ace Jobber XL': 60 } }] },
  { orderNo: 'S-103', client: 'Sample Pumps', pipeline: 'Milled parts', due: 3,
    parts: [{ partName: 'Pump housing', quantity: 100, stage: 'Milling',
      give: { 'Haas VF-2': 50, 'BFW Agni 45': 30 }, made: { 'Haas VF-2': 18, 'BFW Agni 45': 12 } }] },
  { orderNo: 'S-104', client: 'Sample Robotics', pipeline: 'Prototype', due: 2,
    parts: [
      { partName: 'Gripper jaw', quantity: 4, stage: 'Milling', give: { 'Haas VF-2': 4 }, made: { 'Haas VF-2': 1 } },
      { partName: 'Sensor bracket', quantity: 6 },
    ] },
  { orderNo: 'S-105', client: 'Sample Autotech', pipeline: 'Standard', without: ['Pre-processing', 'Turning'], due: 10,
    parts: [{ partName: 'Adapter block', quantity: 25, stage: 'Polishing', give: { 'Polishing machine': 25 }, made: { 'Polishing machine': 10 } }] },
  { orderNo: 'S-106', client: 'Sample Hydraulics', pipeline: 'Turned parts', due: 1,
    parts: [{ partName: 'Valve spool', quantity: 30, stage: 'Turning', give: { 'Ace Jobber XL': 30 }, made: { 'Ace Jobber XL': 30 } }] },
  { orderNo: 'S-107', client: 'Sample Pumps', pipeline: 'Turned parts', due: -1,
    parts: [{ partName: 'Impeller shaft', quantity: 20, stage: 'Turning', give: { 'Ace Jobber XL': 20 }, made: { 'Ace Jobber XL': 20 }, dispatch: true }] },
  { orderNo: 'S-108', client: 'Sample Robotics', pipeline: 'Milled parts', due: 14, status: 'draft',
    parts: [{ partName: 'Base frame', quantity: 10 }] },
];

// What each part's stages left behind, in grams: [stage, machine, grams].
const SCRAP = {
  'S-102 Piston rod': [['Material processing', null, 3200]],
  'S-103 Pump housing': [
    ['Material processing', null, 5400],
    ['Milling', 'Haas VF-2', 22350],
    ['Milling', 'BFW Agni 45', 14900],
  ],
  'S-104 Gripper jaw': [['Milling', 'Haas VF-2', 1150]],
  'S-105 Adapter block': [
    ['Material processing', null, 2600],
    ['Milling', 'BFW Agni 45', 17800],
    ['Drilling', 'Radial drill', 1900],
    ['Polishing', 'Polishing machine', 120],
  ],
  'S-106 Valve spool': [['Material processing', null, 1800], ['Turning', 'Ace Jobber XL', 11250]],
  'S-107 Impeller shaft': [['Turning', 'Ace Jobber XL', 19600], ['Drilling', 'Radial drill', 850]],
};

let token = '';

async function call(method, route, body) {
  const res = await fetch(`${baseUrl}${route}`, {
    method,
    headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: `Bearer ${token}` } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = {};
  try {
    json = JSON.parse(text);
  } catch (_) {
    // Not JSON: the status and the text below say what came back.
  }
  if (!res.ok) throw new Error(`${method} ${route}: ${res.status} ${json.error || text.slice(0, 200)}`);
  return json;
}

const same = (a, b) => String(a || '').trim().toLowerCase() === String(b || '').trim().toLowerCase();

/// Every wanted record by name: the one already there, or a new one.
async function ensure(label, route, listKey, oneKey, wanted) {
  const there = (await call('GET', route))[listKey];
  if (!Array.isArray(there)) throw new Error(`GET ${route} has no ${listKey}.`);
  const byName = new Map();
  let added = 0;
  for (const record of wanted) {
    let row = there.find((r) => same(r.name, record.name));
    if (!row) {
      row = (await call('POST', route, record))[oneKey];
      added += 1;
    }
    byName.set(record.name, row);
  }
  console.log(`[seed] ${label}: ${added} added, ${wanted.length - added} already there`);
  return byName;
}

async function main() {
  const host = new URL(baseUrl).hostname;
  if (!['localhost', '127.0.0.1', '[::1]'].includes(host)) {
    throw new Error(`Sample data is only for a server on this computer, not ${host}.`);
  }
  const login = await call('POST', '/api/auth/login', {
    email: process.env.PAPER_SEED_EMAIL || 'super@paper.local',
    password: process.env.PAPER_SEED_PASSWORD || 'Paper@12345',
  });
  token = login.token;
  const mode = login.workspace?.mode;
  if (mode !== 'cnc') throw new Error(`This server's workspace is ${mode || 'not set'}, not cnc.`);

  const clients = await ensure('clients', '/api/clients', 'clients', 'client', CLIENTS.map((name) => ({ name })));
  const machines = await ensure('machines', '/api/machines', 'machines', 'machine', MACHINES);
  await ensure('benches', '/api/work-orders/benches', 'benches', 'bench', BENCHES.map((name) => ({ name })));
  await ensure('people', '/api/employees', 'employees', 'employee', PEOPLE);
  const pipelines = await ensure('pipelines', '/api/process-stages/pipelines', 'pipelines', 'pipeline', PIPELINES);
  for (const p of (await call('GET', '/api/process-stages/pipelines')).pipelines) pipelines.set(p.name, p);

  const taken = (await call('GET', '/api/work-orders')).workOrders;
  let added = 0;
  for (const order of ORDERS) {
    if (taken.some((wo) => same(wo.orderNo, order.orderNo))) continue;
    const pipeline = pipelines.get(order.pipeline);
    if (!pipeline) throw new Error(`There is no ${order.pipeline} pipeline.`);
    const without = order.without || [];
    await call('POST', '/api/work-orders/intake', {
      clientId: clients.get(order.client).id,
      orderNo: order.orderNo,
      poNumber: `PO-${order.orderNo}`,
      poDate: day(order.due - 14),
      startDate: day(order.due - 12),
      endDate: day(order.due),
      status: order.status || 'notStarted',
      pipelineId: pipeline.id,
      skipStageIds: pipeline.stages.filter((s) => without.includes(s.name)).map((s) => s.stageId ?? s.id),
      parts: order.parts.map(({ partName, quantity }) => ({ partName, quantity })),
    });
    const jobs = (await call('GET', `/api/work-orders?orderNo=${order.orderNo}`)).workOrders;
    for (const part of order.parts) {
      const job = jobs.find((wo) => same(wo.itemName, part.partName));
      const route = `/api/work-orders/${job.id}`;
      if (part.stage) {
        const { seq } = job.stages.find((s) => s.name === part.stage);
        await call('PUT', `${route}/stage`, { seq });
      }
      for (const [name, quantity] of Object.entries(part.give || {})) {
        await call('PUT', `${route}/machines/${machines.get(name).id}`, { quantity });
      }
      for (const [name, completedDelta] of Object.entries(part.made || {})) {
        await call('PATCH', `${route}/progress`, { machineId: machines.get(name).id, completedDelta });
      }
      if (part.dispatch) await call('POST', `${route}/dispatch`, {});
    }
    added += 1;
  }
  console.log(`[seed] orders: ${added} added, ${ORDERS.length - added} already there`);

  // On its own, so orders added before there was scrap are given theirs. A
  // part that has any is left as it is.
  let weighed = 0;
  for (const job of (await call('GET', '/api/work-orders')).workOrders) {
    const entries = SCRAP[`${job.orderNo} ${job.itemName}`];
    if (!entries) continue;
    if (!Array.isArray(job.scrap)) {
      throw new Error('This server does not keep scrap yet: restart it with the new code, then run this again.');
    }
    if (job.scrap.length) continue;
    for (const [stage, machine, grams] of entries) {
      await call('POST', `/api/work-orders/${job.id}/scrap`, {
        weightMg: grams * 1000,
        stageId: job.stages.find((one) => one.name === stage).stageId,
        ...(machine ? { machineId: machines.get(machine).id } : {}),
      });
      weighed += 1;
    }
  }
  console.log(`[seed] scrap: ${weighed} weights added`);
}

main().catch((error) => {
  console.error(`[seed] failed: ${error.message}`);
  process.exitCode = 1;
});
