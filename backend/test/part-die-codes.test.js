const assert = require('node:assert/strict');
const http = require('node:http');
const path = require('node:path');
const test = require('node:test');
const { makeTempDir } = require('./helpers/temp-dir');

// Part and die codes end in the record's own number (owner, 2026-12-18;
// Docs/architecture/20-part-and-die-codes.md): SADP-1234 for a part, SADP-D48
// for a die. The parts and dies made before that rule are renumbered once at
// boot; a code typed by hand stays; every old code is kept and still finds its
// record — typed, searched or scanned. A Mac still on the old app keeps
// building codes the old way, and those are "not told".

function listen(app) {
  return new Promise((resolve, reject) => {
    const server = http.createServer(app);
    server.listen(0, '127.0.0.1', () => resolve({ server, port: server.address().port }));
    server.on('error', reject);
  });
}

function closeServer(server) {
  return new Promise((resolve, reject) => {
    server.close((error) => (error ? reject(error) : resolve()));
  });
}

async function boot(prefix, email) {
  const tempDir = makeTempDir(prefix);
  process.env.DB_PATH = path.join(tempDir, 'paper.db');
  process.env.PAPER_SUPER_ADMIN_EMAIL = email;
  process.env.PAPER_SUPER_ADMIN_PASSWORD = 'OwnerPass1234';
  delete require.cache[require.resolve('../server.js')];
  const backend = require('../server.js');
  await backend.resetAndSeedDemoData();
  const { server, port } = await listen(backend.app);
  const baseUrl = `http://127.0.0.1:${port}`;
  const login = await fetch(`${baseUrl}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email, password: 'OwnerPass1234' }),
  }).then((r) => r.json());
  assert.ok(login.token, 'expected a login token');
  const headers = { 'Content-Type': 'application/json', Authorization: `Bearer ${login.token}` };
  const call = async (method, url, body) => {
    const response = await fetch(`${baseUrl}${url}`, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    return { status: response.status, body: await response.json() };
  };
  const sample = (await call('GET', '/api/items')).body.items[0];
  assert.ok(sample, 'the demo seed should leave at least one item');
  const makePart = async (name, extra = {}) => {
    const made = await call('POST', '/api/items', {
      name, displayName: name, groupId: sample.groupId, unitId: sample.unitId, ...extra,
    });
    assert.equal(made.status, 201, JSON.stringify(made.body));
    return made.body.item;
  };
  const saveDie = async (body) => {
    const saved = await call('POST', '/api/dies', { status: 'ready', ownership: 'inHouse', ...body });
    assert.equal(saved.status, 200, JSON.stringify(saved.body));
    return saved.body.die;
  };
  return { backend, server, call, sample, makePart, saveDie };
}

const lettersOf = (code) => code.slice(0, code.lastIndexOf('-'));
const scanned = async (ctx, code) => (await ctx.call('GET', `/api/scan/${encodeURIComponent(code)}`)).body.scan;

test('parts and dies made before the rule are renumbered once at boot, and keep their old codes', async () => {
  const ctx = await boot('paper-codes-renumber-', 'codes-renumber@paper.local');
  const { backend } = ctx;
  try {
    // Made now, then put back into the shapes the old server left them in.
    const old = await ctx.makePart('Renumber Patti');
    const letters = lettersOf(old.partCode);
    const lettered = await ctx.makePart('Lettered Patti', { partNo: 7, partNoSuffix: 'B' });
    const lettersB = lettersOf(lettered.partCode);
    const blank = await ctx.makePart('Blank Patti');
    const typed = await ctx.makePart('Typed Patti', { partCode: 'HAND-1' });
    await backend.run("UPDATE items SET part_no = 48, part_no_suffix = '', part_code = ? WHERE id = ?", [`${letters}48`, old.id]);
    await backend.run('UPDATE items SET part_code = ? WHERE id = ?', [`${lettersB}7B`, lettered.id]);
    await backend.run("UPDATE items SET part_code = '' WHERE id = ?", [blank.id]);

    const cut = await ctx.saveDie({ dieType: 'cutting', partId: old.id });
    const loose = await ctx.saveDie({ dieType: 'cutting' });
    const hand = await ctx.saveDie({ toolCode: 'OLD-DIE-1' });
    // Named after the part's old code but linked to nothing — as die 57 was
    // on a real database.
    const unlinked = await ctx.saveDie({ dieType: 'bending' });
    await backend.run('UPDATE dies SET tool_code = ? WHERE id = ?', [`CD${letters}48`, cut.id]);
    await backend.run(
      'INSERT OR IGNORE INTO item_dies (item_id, die_id, created_at) VALUES (?, ?, ?)',
      [old.id, cut.id, new Date().toISOString()],
    );
    await backend.run('UPDATE dies SET tool_code = ? WHERE id = ?', ['DIE-1765432100123', loose.id]);
    await backend.run('UPDATE dies SET tool_code = ? WHERE id = ?', [`BD${letters}48`, unlinked.id]);

    // Every real server has the ledger; the test database is made without it.
    await backend.run(`CREATE TABLE IF NOT EXISTS schema_migrations (
      name TEXT PRIMARY KEY, applied_at TEXT NOT NULL, outcome TEXT NOT NULL DEFAULT 'applied')`);
    await backend.run("DELETE FROM schema_migrations WHERE name = 'boot/part-die-codes-v1'");
    await backend.initDb();

    const part = async (id) => (await ctx.call('GET', `/api/items/${id}`)).body.item;
    const renumbered = await part(old.id);
    assert.equal(renumbered.partCode, `${letters}-${old.id}`, 'the old letters, a dash, its own number');
    assert.equal(renumbered.partNo, 48, 'the Part No is left alone');
    assert.deepEqual(renumbered.formerCodes, [`${letters}48`]);
    assert.equal((await part(lettered.id)).partCode, `${lettersB}-${lettered.id}`);
    assert.equal((await part(blank.id)).partCode, `${lettersOf(blank.partCode)}-${blank.id}`, 'never had one: given');
    assert.equal((await part(typed.id)).partCode, 'HAND-1', 'typed by hand: kept');
    assert.deepEqual((await part(typed.id)).formerCodes, []);

    const dies = (await ctx.call('GET', '/api/dies')).body.dies;
    const die = (id) => dies.find((row) => Number(row.id) === Number(id));
    assert.equal(die(cut.id).toolCode, `${letters}-D${cut.id}`, 'its part\'s letters, -D, its own number');
    assert.deepEqual(die(cut.id).formerCodes, [`CD${letters}48`]);
    assert.equal(die(loose.id).toolCode, `DIE-${loose.id}`, 'no part: DIE- and its number');
    assert.equal(die(hand.id).toolCode, 'OLD-DIE-1', 'typed by hand: kept');
    assert.equal(die(unlinked.id).toolCode, `${letters}-D${unlinked.id}`, 'found by the part code in its name');
    assert.deepEqual(die(unlinked.id).formerCodes, [`BD${letters}48`]);

    // Each change is in that record's history.
    const history = await backend.all(
      "SELECT changes_json FROM entity_activity_log WHERE entity_type = 'items' AND entity_id = ? AND action = 'updated'",
      [String(old.id)],
    );
    const said = history.map((row) => JSON.parse(row.changes_json || '[]')).flat();
    assert.ok(
      said.some((change) => change.from === `${letters}48` && change.to === `${letters}-${old.id}`),
      JSON.stringify(said),
    );
    const dieHistory = await backend.all(
      "SELECT changes_json FROM entity_activity_log WHERE entity_type = 'dies' AND entity_id = ?",
      [String(cut.id)],
    );
    assert.ok(dieHistory.some((row) => String(row.changes_json).includes(`CD${letters}48`)));

    // The old codes still find their record: scanned, searched, and named by a
    // pipeline node.
    const partScan = await scanned(ctx, `${letters}48`);
    assert.equal(partScan.found, true);
    assert.equal(partScan.entity.type, 'ITM');
    assert.equal(partScan.entity.id, String(old.id));
    const dieScan = await scanned(ctx, `CD${letters}48`);
    assert.equal(dieScan.found, true);
    assert.equal(dieScan.entity.type, 'DIE');
    assert.equal(dieScan.entity.id, String(cut.id));
    const newScan = await scanned(ctx, `${letters}-${old.id}`);
    assert.equal(newScan.entity.id, String(old.id), 'and so does the new one');

    const search = (await ctx.call('GET', `/api/search?q=${encodeURIComponent(`${letters}48`)}`)).body.results;
    assert.ok(search.some((hit) => String(hit.id).split('_')[0] === String(old.id)), 'search finds the part by its old code');
    const everything = (await ctx.call('GET', `/api/search/everything?q=${encodeURIComponent(`CD${letters}48`)}`)).body.results;
    assert.ok(everything.some((hit) => hit.type === 'die' && hit.id === String(cut.id)), 'and the die by its');
    const { row } = await backend.desk.as('dies').ask('dies.rows.byToolCode', { toolCode: `CD${letters}48` });
    assert.equal(Number(row?.id), Number(cut.id), 'a pipeline node naming the old code finds the die');

    // Once: a second boot changes nothing, even with an old shape back.
    await backend.run('UPDATE items SET part_code = ? WHERE id = ?', [`${letters}48`, old.id]);
    await backend.initDb();
    assert.equal((await part(old.id)).partCode, `${letters}48`);
  } finally {
    await closeServer(ctx.server);
    await backend.closeDb();
  }
});

test('a Mac on the old app is "not told"; a typed change keeps the old code', async () => {
  const ctx = await boot('paper-codes-old-app-', 'codes-old-app@paper.local');
  const { backend } = ctx;
  try {
    const patti = await ctx.makePart('Old App Patti');
    const letters = lettersOf(patti.partCode);

    // The old app names a die after the type and the part's code.
    const die = await ctx.saveDie({ dieType: 'cutting', partCode: patti.partCode, toolCode: `CD${patti.partCode}` });
    assert.equal(die.toolCode, `${letters}-D${die.id}`);
    const again = await ctx.saveDie({ id: String(die.id), dieType: 'cutting', partCode: patti.partCode, toolCode: `CD${patti.partCode}-2` });
    assert.equal(again.toolCode, die.toolCode, 'its -2 for a second die is not told either');
    const stamped = await ctx.saveDie({ dieType: 'bending', toolCode: `DIE-${Date.now()}` });
    assert.equal(stamped.toolCode, `DIE-${stamped.id}`, 'nor is DIE- and the time');

    // A code typed by hand replaces the given one, and the given one still
    // finds the die.
    const renamed = await ctx.saveDie({ id: String(die.id), toolCode: 'PATTI-CUT' });
    assert.equal(renamed.toolCode, 'PATTI-CUT');
    const listed = (await ctx.call('GET', '/api/dies')).body.dies.find((row) => Number(row.id) === Number(die.id));
    assert.deepEqual(listed.formerCodes, [die.toolCode]);
    assert.equal((await scanned(ctx, die.toolCode)).entity.id, String(die.id));

    // The same for a part.
    const typed = await ctx.call('PATCH', `/api/items/${patti.id}`, {
      name: 'Old App Patti', displayName: 'Old App Patti',
      groupId: ctx.sample.groupId, unitId: ctx.sample.unitId, partCode: 'patti-x',
    });
    assert.equal(typed.status, 200, JSON.stringify(typed.body));
    assert.equal(typed.body.item.partCode, 'PATTI-X');
    assert.deepEqual(typed.body.item.formerCodes, [patti.partCode]);
    assert.equal((await scanned(ctx, patti.partCode)).entity.id, String(patti.id));

    // A die made later, naming the part by the code it had, still finds it and
    // takes its letters.
    const later = await ctx.saveDie({ dieType: 'cutting', partCode: patti.partCode });
    assert.equal(later.toolCode, `${letters}-D${later.id}`);
  } finally {
    await closeServer(ctx.server);
    await backend.closeDb();
  }
});

test('a part code that reads like a scan prefix still finds the part', async () => {
  // DC is a challan's prefix; a part lettered DC is DC-12. With no check
  // character the code is read as the part it is stored on first.
  const ctx = await boot('paper-codes-prefix-', 'codes-prefix@paper.local');
  const { backend } = ctx;
  try {
    const part = await ctx.makePart('Prefix Patti', { partCode: 'DC-1' });
    assert.equal(part.partCode, 'DC-1');
    const scan = await scanned(ctx, 'DC-1');
    assert.equal(scan.found, true);
    assert.equal(scan.entity.type, 'ITM');
    assert.equal(scan.entity.id, String(part.id));
  } finally {
    await closeServer(ctx.server);
    await backend.closeDb();
  }
});

test('a preview sent on purpose keeps its letters; the number is the server\'s', async () => {
  // A spawned variant: its tree is flat, so only the app knows its code
  // carries the values (SADPB22). It sends SADPB22-… and gets SADPB22-<id>.
  const ctx = await boot('paper-codes-preview-', 'codes-preview@paper.local');
  const { backend } = ctx;
  try {
    const variant = await ctx.makePart('Patti Brass 22', { partCode: 'sadpb22-…' });
    assert.equal(variant.partCode, `SADPB22-${variant.id}`);
    // A saved part keeps its own code: a preview does not rename it.
    const again = await ctx.call('PATCH', `/api/items/${variant.id}`, {
      name: 'Patti Brass 22', displayName: 'Patti Brass 22',
      groupId: ctx.sample.groupId, unitId: ctx.sample.unitId, partCode: 'XYZ-…',
    });
    assert.equal(again.body.item.partCode, variant.partCode);
  } finally {
    await closeServer(ctx.server);
    await backend.closeDb();
  }
});
