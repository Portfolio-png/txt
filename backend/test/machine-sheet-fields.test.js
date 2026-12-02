const assert = require('node:assert/strict');
const http = require('node:http');
const path = require('node:path');
const test = require('node:test');
const { makeTempDir } = require('./helpers/temp-dir');

const {
  buildMachineNo,
  nextFreeMachineNo,
} = require('../modules/machines/machine-identity');

// What a machine sheet records beside the machine (migrations/049), and the
// number it is known by: the type's initials, then the next in that type — the
// fourth power press is PP-4.
//
// The first assertion is the load-bearing one: it fails loudly if the columns
// never reached the test database.

function listen(app) {
  return new Promise((resolve, reject) => {
    const server = http.createServer(app);
    server.listen(0, '127.0.0.1', () => {
      resolve({ server, port: server.address().port });
    });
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
  return {
    backend,
    server,
    baseUrl,
    headers: {
      'Content-Type': 'application/json',
      Authorization: `Bearer ${login.token}`,
    },
  };
}

async function saveMachine(ctx, body) {
  const response = await fetch(`${ctx.baseUrl}/api/machines`, {
    method: 'POST',
    headers: ctx.headers,
    body: JSON.stringify(body),
  });
  return { status: response.status, body: await response.json() };
}

/// A machine type. There are none on a fresh database — the picker's "Add New"
/// is the only thing that ever creates one, which is the point.
async function makeType(ctx, name) {
  const response = await fetch(`${ctx.baseUrl}/api/groups`, {
    method: 'POST',
    headers: ctx.headers,
    body: JSON.stringify({ name, groupType: 'machine', groupStructure: 'hierarchical' }),
  });
  assert.equal(response.status, 201, await response.clone().text());
  return (await response.json()).group;
}

// --- the shared rule, asserted here and in machine_no_test.dart -------------
const NUMBER_FIXTURE = [
  { type: 'Power Press', next: 4, no: 'PP-4' },
  { type: 'Punching M', next: 1, no: 'PM-1' },
  { type: 'Hand Press', next: 12, no: 'HP-12' },
  { type: 'Jigs & Fixtures', next: 2, no: 'JF-2' },
  { type: 'Feeder', next: 3, no: 'F-3' },
  { type: '', next: 4, no: '' },
  { type: 'Power Press', next: 0, no: '' },
];

test('a machine number is the type initials and the next in that type', () => {
  for (const row of NUMBER_FIXTURE) {
    assert.equal(
      buildMachineNo({ groupName: row.type, nextNumber: row.next }),
      row.no,
      `${row.type} / ${row.next}`,
    );
  }
});

test('the machine sheet round-trips, and the number comes from the type', async () => {
  const ctx = await boot('paper-machine-sheet-', 'machine-owner@paper.local');
  try {
    const type = await makeType(ctx, 'Power Press');

    const created = await saveMachine(ctx, {
      name: 'Press 4',
      groupId: type.id,
      machineMake: 'Mayank',
      manufacturedYear: 2011,
      feederMake: 'Jay Shanti',
      runningHours: 5001,
      strokesPerMinute: 110,
      capacityKind: 'rated',
      capacityKgf: 35000,
      dieFeedType: 'Progressive',
      status: 'active',
      primaryPhotoUrl: '',
    });
    assert.equal(created.status, 200, JSON.stringify(created.body));
    const machine = created.body.machine;

    // Derived from the type, not stamped with the clock — and every line below
    // fails if migration 049 never ran.
    assert.equal(machine.assetId, 'PP-1', 'the first press of its type');
    assert.equal(machine.machineMake, 'Mayank');
    assert.equal(machine.manufacturedYear, 2011);
    assert.equal(machine.feederMake, 'Jay Shanti');
    assert.equal(machine.runningHours, 5001);
    assert.equal(machine.strokesPerMinute, 110);
    assert.equal(machine.capacityKind, 'rated');
    assert.equal(machine.capacityKgf, 35000);
    assert.equal(machine.dieFeedType, 'Progressive');

    // The list read carries it too.
    const listed = await fetch(`${ctx.baseUrl}/api/machines`, { headers: ctx.headers })
      .then((r) => r.json());
    const fromList = listed.machines.find((row) => row.id === machine.id);
    assert.equal(fromList.machineMake, 'Mayank');
    assert.equal(fromList.capacityKgf, 35000);

    // The second press of the same type takes the next number.
    const second = await saveMachine(ctx, {
      name: 'Press 5',
      groupId: type.id,
      status: 'active',
      primaryPhotoUrl: '',
    });
    assert.equal(second.status, 200, JSON.stringify(second.body));
    assert.equal(second.body.machine.assetId, 'PP-2');

    // Never read and read as zero are different rows.
    assert.equal(second.body.machine.runningHours, null);
    assert.equal(second.body.machine.capacityKgf, null);
    assert.equal(second.body.machine.capacityKind, '');
  } finally {
    await closeServer(ctx.server);
  }
});

test('free hand is a recorded answer, not a missing one', async () => {
  const ctx = await boot('paper-machine-freehand-', 'machine-free@paper.local');
  try {
    const type = await makeType(ctx, 'Hand Press');
    const created = await saveMachine(ctx, {
      name: 'Bench',
      groupId: type.id,
      capacityKind: 'free_hand',
      status: 'active',
      primaryPhotoUrl: '',
    });
    assert.equal(created.status, 200, JSON.stringify(created.body));
    assert.equal(created.body.machine.capacityKind, 'free_hand');
    // No figure rides along with it — the two would be two answers.
    assert.equal(created.body.machine.capacityKgf, null);

    const withFigure = await saveMachine(ctx, {
      id: String(created.body.machine.id),
      capacityKind: 'free_hand',
      capacityKgf: 35000,
    });
    assert.equal(withFigure.body.machine.capacityKgf, null);

    // A kind nobody defined is a 400, not a machine filed under nonsense.
    const nonsense = await saveMachine(ctx, {
      name: 'Odd',
      groupId: type.id,
      capacityKind: 'enormous',
      status: 'active',
      primaryPhotoUrl: '',
    });
    assert.equal(nonsense.status, 400, JSON.stringify(nonsense.body));
  } finally {
    await closeServer(ctx.server);
  }
});

test('a save that says nothing about the sheet keeps it', async () => {
  const ctx = await boot('paper-machine-preserve-', 'machine-preserve@paper.local');
  try {
    const type = await makeType(ctx, 'Power Press');
    const created = await saveMachine(ctx, {
      name: 'Press 4',
      groupId: type.id,
      machineMake: 'Mayank',
      manufacturedYear: 2011,
      feederMake: 'Jay Shanti',
      runningHours: 5001,
      strokesPerMinute: 110,
      capacityKind: 'rated',
      capacityKgf: 35000,
      dieFeedType: 'Progressive',
      status: 'active',
      primaryPhotoUrl: '',
      reportNotes: 'Grease the ram weekly',
    });
    assert.equal(created.status, 200, JSON.stringify(created.body));
    const id = String(created.body.machine.id);

    // The Machines screen saving a note, mentioning none of the sheet. Before
    // this change that blanked every column it left out.
    const quiet = await saveMachine(ctx, { id, reportNotes: 'Grease twice' });
    assert.equal(quiet.status, 200, JSON.stringify(quiet.body));
    const after = quiet.body.machine;
    assert.equal(after.reportNotes, 'Grease twice');
    assert.equal(after.name, 'Press 4');
    assert.equal(after.assetId, 'PP-1');
    assert.equal(after.machineMake, 'Mayank');
    assert.equal(after.manufacturedYear, 2011);
    assert.equal(after.feederMake, 'Jay Shanti');
    assert.equal(after.runningHours, 5001);
    assert.equal(after.strokesPerMinute, 110);
    assert.equal(after.capacityKgf, 35000);
    assert.equal(after.dieFeedType, 'Progressive');

    // Clearing still works — '' is a value, absence is not.
    const cleared = await saveMachine(ctx, { id, machineMake: '' });
    assert.equal(cleared.body.machine.machineMake, '');
    assert.equal(cleared.body.machine.feederMake, 'Jay Shanti');

    // And an update naming a machine that is not there says so.
    const missing = await saveMachine(ctx, { id: '999999', reportNotes: 'nope' });
    assert.equal(missing.status, 404, JSON.stringify(missing.body));
  } finally {
    await closeServer(ctx.server);
  }
});

test('a taken machine number is refused by name, with a free one offered', async () => {
  const ctx = await boot('paper-machine-clash-', 'machine-clash@paper.local');
  try {
    const type = await makeType(ctx, 'Power Press');
    const first = await saveMachine(ctx, {
      name: 'Press 1',
      groupId: type.id,
      status: 'active',
      primaryPhotoUrl: '',
    });
    assert.equal(first.body.machine.assetId, 'PP-1');

    // Typing a number another machine holds.
    const clash = await saveMachine(ctx, {
      name: 'Press 2',
      assetId: 'PP-1',
      groupId: type.id,
      status: 'active',
      primaryPhotoUrl: '',
    });
    assert.equal(clash.status, 409, JSON.stringify(clash.body));
    assert.equal(clash.body.code, 'machine_asset_id_duplicate');
    // The series is a run of numbers, so the offer is the next number — not
    // "PP-1-2", which would read as a machine that does not exist.
    assert.equal(clash.body.suggestedAssetId, 'PP-2');
    assert.match(clash.body.error, /already used by machine #/);

    // Taking the offer works, and the next clash moves on again.
    const second = await saveMachine(ctx, {
      name: 'Press 2',
      assetId: 'PP-2',
      groupId: type.id,
      status: 'active',
      primaryPhotoUrl: '',
    });
    assert.equal(second.status, 200, JSON.stringify(second.body));
    assert.equal(
      await nextFreeMachineNo('PP-1', { get: ctx.backend.get }),
      'PP-3',
    );

    // A machine keeping its own number is not a clash with itself.
    const renamed = await saveMachine(ctx, {
      id: String(first.body.machine.id),
      assetId: 'PP-1',
      machineMake: 'SKA',
    });
    assert.equal(renamed.status, 200, JSON.stringify(renamed.body));
    assert.equal(renamed.body.machine.machineMake, 'SKA');
  } finally {
    await closeServer(ctx.server);
  }
});

test('a part carries the whole sheet of every machine it runs on', async () => {
  const ctx = await boot('paper-machine-on-part-', 'machine-part@paper.local');
  try {
    const press = await makeType(ctx, 'Power Press');
    const punch = await makeType(ctx, 'Punching M');

    const one = await saveMachine(ctx, {
      name: 'Press 4',
      groupId: press.id,
      machineMake: 'Mayank',
      capacityKind: 'rated',
      capacityKgf: 35000,
      strokesPerMinute: 110,
      status: 'active',
      primaryPhotoUrl: '',
    });
    const two = await saveMachine(ctx, {
      name: 'Punch 1',
      groupId: punch.id,
      machineMake: 'SKA',
      status: 'active',
      primaryPhotoUrl: '',
    });

    const items = await fetch(`${ctx.baseUrl}/api/items`, { headers: ctx.headers })
      .then((r) => r.json());
    const part = items.items[0];
    assert.ok(part, 'the demo seed should leave at least one item');

    const linked = await fetch(`${ctx.baseUrl}/api/items/${part.id}`, {
      method: 'PATCH',
      headers: ctx.headers,
      body: JSON.stringify({
        name: part.name,
        displayName: part.displayName,
        groupId: part.groupId,
        unitId: part.unitId,
        machineIds: [one.body.machine.id, two.body.machine.id],
      }),
    });
    assert.equal(linked.status, 200, await linked.clone().text());
    const machines = (await linked.json()).item.machines;
    assert.equal(machines.length, 2);

    const pressRow = machines.find((row) => row.assetId === 'PP-1');
    assert.ok(pressRow, 'the press is on the part');
    // The whole sheet, so the screen listing them can say what tells them
    // apart without a second fetch.
    assert.equal(pressRow.machineType, 'Power Press');
    assert.equal(pressRow.machineMake, 'Mayank');
    assert.equal(pressRow.capacityKgf, 35000);
    assert.equal(pressRow.strokesPerMinute, 110);
    assert.equal(machines.find((row) => row.assetId === 'PM-1').machineType, 'Punching M');
  } finally {
    await closeServer(ctx.server);
  }
});

test('capabilities are stored, and a save that leaves them out keeps them', async () => {
  // The form's Capabilities section was sent on every save and read nowhere:
  // there was no column, so it was empty on the next load.
  const ctx = await boot('paper-machine-capabilities-', 'machine-caps@paper.local');
  try {
    const type = await makeType(ctx, 'Hydraulic Press');
    const capabilities = [{ name: 'Blanking', maxThicknessMm: 3 }];
    const created = await saveMachine(ctx, {
      name: 'Press 9',
      groupId: type.id,
      status: 'active',
      capabilities,
    });
    assert.equal(created.status, 200, JSON.stringify(created.body));
    assert.deepEqual(created.body.machine.capabilities, capabilities);

    const quiet = await saveMachine(ctx, {
      id: created.body.machine.id,
      name: 'Press 9',
      groupId: type.id,
      status: 'active',
    });
    assert.deepEqual(quiet.body.machine.capabilities, capabilities);
  } finally {
    await closeServer(ctx.server);
  }
});

test('a machine keeps its weight and motor as typed; absent keeps, empty clears', async () => {
  // The Create Machine dialog's Motor card (owner, 2026-11-30).
  const ctx = await boot('paper-machine-motor-', 'machine-motor@paper.local');
  try {
    const save = (body) =>
      fetch(`${ctx.baseUrl}/api/machines`, {
        method: 'POST',
        headers: ctx.headers,
        body: JSON.stringify(body),
      }).then(async (r) => ({ status: r.status, body: await r.json() }));
    const made = await save({
      name: 'Press 1',
      assetId: 'MOTOR-1',
      status: 'active',
      machineWeight: ' 1500 ',
      machineContact: 'Ramesh  98220 11223',
      motorHp: '7.5',
      motorMake: 'Crompton',
      motorPhase: '3 phase',
      motorRpm: '1440',
      pulleySize: '12 in',
    });
    assert.equal(made.status, 200, JSON.stringify(made.body));
    const m = made.body.machine;
    assert.equal(m.machineWeight, '1500');
    assert.equal(m.machineContact, 'Ramesh 98220 11223', 'kept as typed, spaces tidied');

    // The contact's drop-down (2026-12-01): number, email, address.
    const contact = await save({
      id: m.id, name: 'Press 1', assetId: 'MOTOR-1', status: 'active',
      machineContact: 'Ramesh',
      machineContactPhone: '+91 98220 11223',
      machineContactEmail: 'ramesh@mayank.in',
      machineContactAddress: 'Plot 14, MIDC Bhosari, Pune 411026 — beside the ' + 'x'.repeat(30),
    });
    assert.equal(contact.status, 200, JSON.stringify(contact.body));
    assert.equal(contact.body.machine.machineContactPhone, '+91 98220 11223');
    assert.equal(contact.body.machine.machineContactEmail, 'ramesh@mayank.in');
    assert.ok(contact.body.machine.machineContactAddress.length > 60, 'an address runs past 60');
    const badEmail = await save({ id: m.id, name: 'Press 1', assetId: 'MOTOR-1', status: 'active', machineContactEmail: 'ramesh at mayank' });
    assert.equal(badEmail.status, 400);
    assert.equal(m.motorHp, '7.5');
    assert.equal(m.motorMake, 'Crompton');
    assert.equal(m.motorPhase, '3 phase');
    assert.equal(m.motorRpm, '1440');
    assert.equal(m.pulleySize, '12 in');

    // Absent: kept. Empty: cleared.
    const again = await save({ id: m.id, name: 'Press 1', assetId: 'MOTOR-1', status: 'active', motorRpm: '' });
    assert.equal(again.body.machine.motorHp, '7.5', 'absent keeps');
    assert.equal(again.body.machine.motorRpm, '', 'empty clears');

    const tooLong = await save({ id: m.id, name: 'Press 1', assetId: 'MOTOR-1', status: 'active', motorMake: 'x'.repeat(61) });
    assert.equal(tooLong.status, 400);

    // The motor's own date of manufacture (2026-12-01): absent keeps, null
    // clears, not-a-date is refused, and it is not the machine's D.O.M.
    const dated = await save({ id: m.id, name: 'Press 1', assetId: 'MOTOR-1', status: 'active', motorMadeOn: '2019-02-11' });
    assert.equal(dated.status, 200, JSON.stringify(dated.body));
    assert.equal(dated.body.machine.motorMadeOn, '2019-02-11');
    assert.equal(dated.body.machine.manufacturedOn, null);
    const kept = await save({ id: m.id, name: 'Press 1', assetId: 'MOTOR-1', status: 'active' });
    assert.equal(kept.body.machine.motorMadeOn, '2019-02-11', 'absent keeps');
    const badDate = await save({ id: m.id, name: 'Press 1', assetId: 'MOTOR-1', status: 'active', motorMadeOn: '11/02/2019' });
    assert.equal(badDate.status, 400);
    const cleared = await save({ id: m.id, name: 'Press 1', assetId: 'MOTOR-1', status: 'active', motorMadeOn: null });
    assert.equal(cleared.body.machine.motorMadeOn, null, 'null clears');
  } finally {
    await closeServer(ctx.server);
  }
});

test('a contact has several numbers, emails and addresses; the first is the single one', async () => {
  // Owner, 2026-12-02: "there can be multiple mobile numbers, email, address
  // for machine contact".
  const ctx = await boot('paper-machine-contact-lists-', 'machine-contact-lists@paper.local');
  try {
    const made = await saveMachine(ctx, {
      name: 'Press 7',
      assetId: 'CONTACT-7',
      status: 'active',
      machineContact: 'Ramesh',
      machineContactPhones: [' 98220 11223 ', '', '98220 11223', '020 2712 0000'],
      machineContactEmails: ['ramesh@mayank.in', 'service@mayank.in'],
      machineContactAddresses: [
        { line1: 'Plot 14', line2: 'MIDC Bhosari', city: 'Pune', pincode: '411026' },
        { line1: '', city: '' },
        { line1: 'Shop 3', city: 'Nashik', pincode: '422007' },
      ],
    });
    assert.equal(made.status, 200, JSON.stringify(made.body));
    const m = made.body.machine;
    assert.deepEqual(m.machineContactPhones, ['98220 11223', '020 2712 0000'], 'trimmed, blanks and repeats dropped');
    assert.deepEqual(m.machineContactEmails, ['ramesh@mayank.in', 'service@mayank.in']);
    assert.deepEqual(m.machineContactAddresses.map((a) => a.city), ['Pune', 'Nashik'], 'an empty address dropped');
    // The first of each is the single field everything older reads.
    assert.equal(m.machineContactPhone, '98220 11223');
    assert.equal(m.machineContactEmail, 'ramesh@mayank.in');
    assert.equal(m.machineContactAddressParts.city, 'Pune');
    assert.equal(m.machineContactAddress, 'Plot 14, MIDC Bhosari, Pune - 411026');

    // Absent keeps; a bad email or PIN is refused by name.
    const kept = await saveMachine(ctx, { id: m.id, name: 'Press 7', assetId: 'CONTACT-7', status: 'active' });
    assert.deepEqual(kept.body.machine.machineContactPhones, ['98220 11223', '020 2712 0000']);
    const badEmail = await saveMachine(ctx, { id: m.id, name: 'Press 7', assetId: 'CONTACT-7', status: 'active', machineContactEmails: ['nope'] });
    assert.equal(badEmail.status, 400);
    assert.match(badEmail.body.error, /not an email/);
    const badPin = await saveMachine(ctx, {
      id: m.id, name: 'Press 7', assetId: 'CONTACT-7', status: 'active',
      machineContactAddresses: [{ line1: 'X', pincode: '12' }],
    });
    assert.equal(badPin.status, 400);

    // An older app writes only the single number: it leads the list.
    const older = await saveMachine(ctx, {
      id: m.id, name: 'Press 7', assetId: 'CONTACT-7', status: 'active', machineContactPhone: '99999 00000',
    });
    assert.deepEqual(older.body.machine.machineContactPhones, ['99999 00000', '98220 11223', '020 2712 0000']);

    // [] clears, the single one with it.
    const cleared = await saveMachine(ctx, {
      id: m.id, name: 'Press 7', assetId: 'CONTACT-7', status: 'active',
      machineContactPhones: [], machineContactAddresses: [],
    });
    assert.deepEqual(cleared.body.machine.machineContactPhones, []);
    assert.equal(cleared.body.machine.machineContactPhone, '');
    assert.deepEqual(cleared.body.machine.machineContactAddresses, []);
    assert.equal(cleared.body.machine.machineContactAddress, '');
  } finally {
    await closeServer(ctx.server);
  }
});

test('a feeder keeps its size: length and breadth, min and max, in whole nanometres', async () => {
  // Owner, 2026-12-02: a feeder's capacity is a length and a breadth, each
  // from a minimum to a maximum, in mm.
  const ctx = await boot('paper-machine-feeder-size-', 'machine-feeder-size@paper.local');
  const mm = (n) => n * 1000000;
  try {
    const made = await saveMachine(ctx, {
      name: 'F-1', assetId: 'F-1', status: 'active', feedUnit: 'mm',
      feedLengthMinNm: mm(100), feedLengthMaxNm: mm(300), feedBreadthMinNm: mm(20), feedBreadthMaxNm: mm(150),
    });
    assert.equal(made.status, 200, JSON.stringify(made.body));
    const m = made.body.machine;
    assert.deepEqual(
      [m.feedLengthMinNm, m.feedLengthMaxNm, m.feedBreadthMinNm, m.feedBreadthMaxNm, m.feedUnit],
      [mm(100), mm(300), mm(20), mm(150), 'mm'],
    );
    const id = m.id;
    const base = { id, name: 'F-1', assetId: 'F-1', status: 'active' };
    assert.equal((await saveMachine(ctx, base)).body.machine.feedLengthMaxNm, mm(300), 'absent keeps');
    const upsideDown = await saveMachine(ctx, { ...base, feedLengthMinNm: mm(400) });
    assert.equal(upsideDown.status, 400, 'min above the max it already has');
    assert.match(upsideDown.body.error, /minimum length is more than its maximum/);
    assert.equal((await saveMachine(ctx, { ...base, feedBreadthMinNm: 1.5 })).status, 400, 'a fraction refused');
    const cleared = await saveMachine(ctx, { ...base, feedLengthMinNm: null, feedLengthMaxNm: null });
    assert.equal(cleared.body.machine.feedLengthMinNm, null);
    assert.equal(cleared.body.machine.feedBreadthMaxNm, mm(150), 'the rest kept');
  } finally {
    await closeServer(ctx.server);
  }
});

test('the old single feed width goes when its feeder is edited, and its columns with the last one', async () => {
  // Owner, 2026-12-02: "for old columns … delete those columns when edit is
  // clicked for that feeder and new entries will be entered".
  const ctx = await boot('paper-machine-old-feed-width-', 'machine-old-width@paper.local');
  const mm = (n) => n * 1000000;
  const columns = async () =>
    (await ctx.backend.all("SELECT name FROM pragma_table_info('machines') WHERE name LIKE 'feed_width%' ORDER BY name"))
      .map((c) => c.name);
  try {
    // A database the short-lived build ran on: the two columns, two feeders with a width.
    await ctx.backend.run('ALTER TABLE machines ADD COLUMN feed_width_nm INTEGER');
    await ctx.backend.run("ALTER TABLE machines ADD COLUMN feed_width_unit TEXT NOT NULL DEFAULT 'mm'");
    const a = (await saveMachine(ctx, { name: 'F-1', assetId: 'F-1', status: 'active' })).body.machine;
    const b = (await saveMachine(ctx, { name: 'F-2', assetId: 'F-2', status: 'active' })).body.machine;
    await ctx.backend.run('UPDATE machines SET feed_width_nm = ? WHERE id IN (?, ?)', [mm(300), a.id, b.id]);

    // F-1 edited with its new size: its old width is gone; F-2 still has one, so the columns stay.
    const edited = await saveMachine(ctx, { id: a.id, name: 'F-1', assetId: 'F-1', status: 'active', feedLengthMaxNm: mm(300) });
    assert.equal(edited.status, 200, JSON.stringify(edited.body));
    assert.equal((await ctx.backend.get('SELECT feed_width_nm AS w FROM machines WHERE id = ?', [a.id])).w, null);
    assert.deepEqual(await columns(), ['feed_width_nm', 'feed_width_unit']);

    // The last one edited: the columns go.
    await saveMachine(ctx, { id: b.id, name: 'F-2', assetId: 'F-2', status: 'active', feedBreadthMaxNm: mm(150) });
    assert.deepEqual(await columns(), []);
    // And a later save has nothing to do.
    assert.equal((await saveMachine(ctx, { id: b.id, name: 'F-2', assetId: 'F-2', status: 'active', feedBreadthMinNm: mm(20) })).status, 200);
  } finally {
    await closeServer(ctx.server);
  }
});

test('a compressor keeps its spec sheet as typed', async () => {
  // Owner, 2026-12-02: a default Compressors group, its machines carrying the
  // fields makers' catalogues list.
  const ctx = await boot('paper-machine-compressor-', 'machine-compressor@paper.local');
  try {
    const group = await ctx.backend.get("SELECT id, group_type FROM groups WHERE system_key = 'machines.compressors'");
    assert.equal(group.group_type, 'machine');
    const spec = {
      compressorType: 'Reciprocating', compressorStages: 'Two stage', compressorLubrication: 'Oil-lubricated',
      compressorDrive: 'Belt', workingPressure: '8', maxPressure: '10', airDelivery: '27.2', tankCapacity: '500',
      noiseLevel: '78',
    };
    const made = await saveMachine(ctx, { name: 'C-1', assetId: 'C-1', status: 'active', groupId: group.id, ...spec });
    assert.equal(made.status, 200, JSON.stringify(made.body));
    for (const [k, v] of Object.entries(spec)) assert.equal(made.body.machine[k], v, k);
    const kept = await saveMachine(ctx, { id: made.body.machine.id, name: 'C-1', assetId: 'C-1', status: 'active' });
    assert.equal(kept.body.machine.airDelivery, '27.2', 'absent keeps');
  } finally {
    await closeServer(ctx.server);
  }
});
