'use strict';

// Fills an empty CNC (Linesight job shop) server with a demo: two clients, one
// pipeline with choices on the floor, and two orders whose parts stand at
// different stages. Run on the demo PC the first time the demo starts, so the
// times on screen ("2 h left") are of that day.
//
//   node scripts/cnc-demo-seed.js http://localhost:18080 <email> <password>
//
// Everything goes through the server's own API, the way the app does it.

const base = (process.argv[2] || 'http://localhost:18080').replace(/\/$/, '');
const email = process.argv[3] || process.env.PAPER_SUPER_ADMIN_EMAIL;
const password = process.argv[4] || process.env.PAPER_SUPER_ADMIN_PASSWORD;

const HOUR = 3600;
const DAY = 24 * HOUR;

const op = (key, name, notifyAfterS = null) => ({ key, kind: 'operation', name, notifyAfterS });

/// Material (the client sends it, or we buy it), Pre-processing, Turning on
/// one of two machines, Milling, Polishing.
const turnedParts = () => ({
  nodes: [
    { key: 'start', kind: 'start', name: 'Start' },
    { key: 'mat', kind: 'decision', name: 'Material', decidedWhen: 'floor' },
    op('client', 'Client procured', 2 * DAY),
    op('self', 'Self procured', 2 * DAY),
    { key: 'matd', kind: 'merge', name: '' },
    op('pre', 'Pre-processing', DAY),
    { key: 'turn', kind: 'decision', name: 'Turning', decidedWhen: 'floor' },
    op('lathe', 'CNC Lathe-1', 4 * HOUR),
    op('traub', 'Traub', 4 * HOUR),
    { key: 'turned', kind: 'merge', name: '' },
    op('mill', 'Milling', DAY),
    op('pol', 'Polishing', 6 * HOUR),
    { key: 'end', kind: 'end', name: 'End product' },
  ],
  lines: [
    { from: 'start', to: 'mat', label: '' },
    { from: 'mat', to: 'client', label: 'Client procured' },
    { from: 'mat', to: 'self', label: 'Self procured' },
    { from: 'client', to: 'matd', label: '' },
    { from: 'self', to: 'matd', label: '' },
    { from: 'matd', to: 'pre', label: '' },
    { from: 'pre', to: 'turn', label: '' },
    { from: 'turn', to: 'lathe', label: 'CNC Lathe-1' },
    { from: 'turn', to: 'traub', label: 'Traub' },
    { from: 'lathe', to: 'turned', label: '' },
    { from: 'traub', to: 'turned', label: '' },
    { from: 'turned', to: 'mill', label: '' },
    { from: 'mill', to: 'pol', label: '' },
    { from: 'pol', to: 'end', label: '' },
  ],
});

async function main() {
  if (!email || !password) throw new Error('Say the super admin email and password.');
  // The server answers "still starting" for a while after it opens its port.
  let login = null;
  for (let tries = 0; tries < 90; tries += 1) {
    login = await fetch(`${base}/api/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email, password }),
    })
      .then((res) => res.json())
      .catch(() => null);
    if (login?.token) break;
    await new Promise((resolve) => setTimeout(resolve, 1000));
  }
  if (!login?.token) throw new Error(`Sign-in refused: ${JSON.stringify(login)}`);
  const call = async (method, route, body) => {
    const res = await fetch(`${base}${route}`, {
      method,
      headers: { Authorization: `Bearer ${login.token}`, 'Content-Type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    const json = await res.json().catch(() => null);
    if (!res.ok) throw new Error(`${method} ${route} → ${res.status} ${JSON.stringify(json)}`);
    return json;
  };

  const existing = await call('GET', '/api/work-orders');
  const list = existing.workOrders || existing.data || [];
  if (Array.isArray(list) && list.length > 0) {
    console.log(`[demo] ${list.length} work orders already here; nothing added.`);
    return;
  }

  let res = await call('POST', '/api/process-stages/pipelines/drawn', { name: 'Turned parts' });
  const pipelineId = res.pipeline.id;
  await call('PUT', `/api/process-stages/pipelines/${pipelineId}/draft`, turnedParts());
  await call('POST', `/api/process-stages/pipelines/${pipelineId}/publish`);

  const client = async (name) => {
    const made = await call('POST', '/api/clients', { name });
    return made.client?.id || made.id;
  };
  const asha = await client('Asha Industries');
  const shree = await client('Shree Engineering');

  res = await call('POST', '/api/work-orders/intake', {
    clientId: asha,
    orderNo: 'SO-1042',
    parts: [
      { partName: 'Bracket', quantity: 10, pipelineId },
      { partName: 'Shaft', quantity: 24, pipelineId },
      { partName: 'Lid', quantity: 6, pipelineId },
      { partName: 'Pin', quantity: 40, pipelineId },
    ],
  });
  const [bracket, shaft, , pin] = res.workOrders.map((one) => one.id);
  await call('POST', '/api/work-orders/intake', {
    clientId: shree,
    orderNo: 'SO-1043',
    parts: [{ partName: 'Flange', quantity: 12, pipelineId }],
  });

  const divide = (id, nodeKey, ways) => call('POST', `/api/work-orders/${id}/lots/divide`, { nodeKey, ways });
  const report = (id, nodeKey, state, pieces, extra = {}) =>
    call('POST', `/api/work-orders/${id}/lots/report`, { nodeKey, state, pieces, source: 'desktop', ...extra });

  // Bracket: the client's material, pre-processed, now on Traub with six done.
  await divide(bracket, 'mat', [10, 0]);
  await report(bracket, 'client', 'done', 10, { weightMg: 52_000_000, note: 'Came with the client\'s challan.' });
  await report(bracket, 'pre', 'done', 10, { weightMg: 51_000_000 });
  await divide(bracket, 'turn', [0, 10]);
  await report(bracket, 'traub', 'working', 6, { weightMg: 29_000_000, note: 'Chuck jaws changed.' });

  // Shaft: material bought by us, now at Pre-processing.
  await divide(shaft, 'mat', [0, 24]);
  await report(shaft, 'self', 'done', 24, { weightMg: 118_000_000 });

  // Lid: waiting for the owner to say where its material comes from.

  // Pin: through Turning on the lathe and Milling, now at Polishing.
  await divide(pin, 'mat', [40, 0]);
  await report(pin, 'client', 'done', 40, { weightMg: 6_000_000 });
  await report(pin, 'pre', 'done', 40);
  await divide(pin, 'turn', [40, 0]);
  await report(pin, 'lathe', 'done', 40);
  await report(pin, 'mill', 'done', 40);

  // Flange (SO-1043): just came in.
  console.log('[demo] Two orders, five parts and the "Turned parts" pipeline added.');
}

main().catch((error) => {
  console.error(`[demo] ${error.message}`);
  process.exit(1);
});
