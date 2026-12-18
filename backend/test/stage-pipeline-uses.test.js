'use strict';

// What a pipeline's stage is done with (owner, 2026-12-17: "the user will
// create it themselves. Under stages, we need a new addition button" and "the
// thing itself with Machine, Bench, Other"). Kept with the pipeline in
// stage_pipeline_uses; every rule is the server's, so no screen has to keep it.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

async function boot() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-stage-uses-'));
  process.env.DB_PATH = path.join(dir, 'paper.db');
  process.env.WORKSPACE_MODE = 'cnc';
  process.env.PAPER_UPLOAD_DIR = path.join(dir, 'uploads');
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
  const login = await fetch(`${baseUrl}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: 'owner@paper.test', password: 'OwnerPass1234' }),
  }).then((res) => res.json());
  assert.ok(login.token, 'expected a login token');
  const call = async (method, route, body) => {
    const res = await fetch(`${baseUrl}${route}`, {
      method,
      headers: { Authorization: `Bearer ${login.token}`, 'Content-Type': 'application/json' },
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

test('a stage of a pipeline keeps the machines, benches and other things it is done with', async () => {
  const ctx = await boot();
  try {
    const machine = async (name, status = 'active') => {
      const res = await ctx.call('POST', '/api/machines', { name, assetId: name, status });
      assert.ok(res.status < 300, JSON.stringify(res.body));
      return Number(res.body.machine?.id || res.body.id);
    };
    const vmc = await machine('VMC 1');
    const old = await machine('Old lathe', 'decommissioned');
    const deburr = (await ctx.call('POST', '/api/work-orders/benches', { name: 'Deburr bench' })).body.bench;

    const make = (body) => ctx.call('POST', '/api/process-stages/pipelines', body);
    const list = async () => (await ctx.call('GET', '/api/process-stages/pipelines')).body.pipelines;
    const usesOf = (pipeline, stage) => pipeline.stages.find((one) => one.name === stage).uses;

    let res = await make({
      name: 'Plates',
      stages: [
        'Material processing',
        {
          name: 'Turning',
          uses: [
            { kind: 'machine', id: vmc },
            { kind: 'bench', id: deburr.id },
            { kind: 'other', name: '  Vernier   check ' },
          ],
        },
        { name: 'Milling', uses: [] },
      ],
    });
    assert.equal(res.status, 201, JSON.stringify(res.body));
    let plates = res.body.pipeline;
    // In the order they were added; called what their lists call them.
    assert.deepEqual(usesOf(plates, 'Turning'), [
      { kind: 'machine', id: vmc, name: 'VMC 1', gone: false },
      { kind: 'bench', id: deburr.id, name: 'Deburr bench', gone: false },
      { kind: 'other', id: null, name: 'Vernier check', gone: false },
    ]);
    assert.deepEqual(usesOf(plates, 'Material processing'), []);
    assert.deepEqual(usesOf(plates, 'Milling'), []);
    // Read back the same.
    assert.deepEqual(
      (await list()).find((one) => one.id === plates.id).stages,
      plates.stages,
    );

    // The rules are the server's, and a refused save changes nothing.
    const edit = (stages) => ctx.call('PUT', `/api/process-stages/pipelines/${plates.id}`, { name: 'Plates', stages });
    for (const [uses, status, code] of [
      [[{ kind: 'robot', id: vmc }], 400, 'stage_use_kind'],
      [[{ kind: 'machine', id: 999999 }], 404, 'machine_not_found'],
      [[{ kind: 'machine' }], 404, 'machine_not_found'],
      [[{ kind: 'bench', id: 999999 }], 404, 'bench_not_found'],
      [[{ kind: 'other', name: '   ' }], 400, 'stage_use_name'],
      [[{ kind: 'other', name: 'x'.repeat(61) }], 400, 'stage_use_long'],
      [[{ kind: 'machine', id: old }], 409, 'machine_decommissioned'],
      [[{ kind: 'machine', id: vmc }, { kind: 'machine', id: vmc }], 409, 'stage_use_twice'],
      [[{ kind: 'other', name: 'Gauge' }, { kind: 'other', name: 'GAUGE' }], 409, 'stage_use_twice'],
      [Array.from({ length: 13 }, (_, i) => ({ kind: 'other', name: `Tool ${i}` })), 400, 'stage_uses_many'],
    ]) {
      res = await edit(['Material processing', { name: 'Turning', uses }]);
      assert.equal(res.status, status, `${code}: ${JSON.stringify(res.body)}`);
      assert.equal(res.body.code, code);
    }
    assert.deepEqual((await list()).find((one) => one.id === plates.id).stages, plates.stages);

    // A renamed machine is called its new name; a bench taken off its list
    // is still there, said to be gone, never quietly dropped.
    // Saving with its id changes that machine; what is left out is kept.
    res = await ctx.call('POST', '/api/machines', { id: vmc, name: 'VMC One' });
    assert.ok(res.status < 300, JSON.stringify(res.body));
    res = await ctx.call('DELETE', `/api/work-orders/benches/${deburr.id}`);
    assert.ok(res.status < 300, JSON.stringify(res.body));
    plates = (await list()).find((one) => one.id === plates.id);
    assert.deepEqual(usesOf(plates, 'Turning').map((use) => [use.name, use.gone]), [
      ['VMC One', false],
      ['Deburr bench', true],
      ['Vernier check', false],
    ]);
    // Saved again as it is read, the gone bench is refused: it has to be
    // taken off (the app draws it so).
    res = await edit(['Material processing', { name: 'Turning', uses: usesOf(plates, 'Turning') }]);
    assert.equal(res.body.code, 'bench_not_found');

    // Moving a stage moves what it is done with; a stage said by name alone
    // has nothing under it.
    res = await edit([
      { name: 'Turning', uses: [{ kind: 'machine', id: vmc }, { kind: 'other', name: 'Vernier check' }] },
      'Material processing',
    ]);
    assert.equal(res.status, 200, JSON.stringify(res.body));
    assert.deepEqual(res.body.pipeline.stages.map((s) => [s.name, s.uses.map((u) => u.name)]), [
      ['Turning', ['VMC One', 'Vernier check']],
      ['Material processing', []],
    ]);
    // Track says what each stage was done with, and is now.
    const track = JSON.stringify((await ctx.call('GET', `/api/track/stage_pipelines/${plates.id}`)).body.events);
    assert.ok(track.includes('Turning (VMC One, Vernier check) > Material processing'), track);
    assert.ok(track.includes('Turning (VMC One, Deburr bench, Vernier check)'), track);
    res = await edit(['Turning', 'Material processing']);
    assert.ok(res.body.pipeline.stages.every((s) => s.uses.length === 0));

    // An order is still given the pipeline's stages as before.
    const standard = (await list()).find((one) => one.isDefault);
    assert.ok(standard.stages.every((s) => Array.isArray(s.uses) && s.uses.length === 0));
  } finally {
    await ctx.close();
  }
});
