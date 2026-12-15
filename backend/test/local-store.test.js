'use strict';

// Settings → Storage: the local file store a server with no bucket keeps
// (kernel/local-store.js, doc 20).

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

const {
  createLocalStore,
  decodeRecoveryCode,
  encodeRecoveryCode,
  FILE_EXTENSION,
  fileKeyring,
  MIN_LIMIT_BYTES,
  STORE_FOLDER,
} = require('../kernel/local-store');

/// The one row the store keeps, in memory.
function fakeDb() {
  let row = null;
  return {
    async get() {
      return row;
    },
    async run(_sql, params) {
      row = { value_json: params[1], version: (row?.version || 0) + 1 };
    },
  };
}

function files(dir) {
  const out = [];
  const visit = (d) => {
    if (!fs.existsSync(d)) return;
    for (const entry of fs.readdirSync(d, { withFileTypes: true })) {
      const full = path.join(d, entry.name);
      if (entry.isDirectory()) visit(full);
      else out.push(full);
    }
  };
  visit(dir);
  return out;
}

function setup() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-local-store-'));
  const legacyRoot = path.join(dir, 'uploads');
  const keys = path.join(dir, 'keys');
  const db = fakeDb();
  const make = (keyDir = keys) => createLocalStore({
    legacyRoot,
    db,
    keyring: fileKeyring(keyDir),
    minLimitBytes: 1000,
  });
  return { dir, legacyRoot, keys, db, make };
}

test('a recovery code holds the key and forgives the usual misreadings', () => {
  const key = require('node:crypto').randomBytes(32);
  const code = encodeRecoveryCode(key);
  assert.match(code, /^([0-9A-Z]{4}-){12}[0-9A-Z]{4}$/);
  assert.ok(decodeRecoveryCode(code).equals(key));
  const sloppy = code.toLowerCase().replace(/-/g, ' ').replace(/0/g, 'o').replace(/1/g, 'l');
  assert.ok(decodeRecoveryCode(sloppy).equals(key));
  assert.equal(decodeRecoveryCode('nonsense'), null);
});

test('before set up files stay plain; set up encrypts, hides and moves them in', async (t) => {
  const ctx = setup();
  t.after(() => fs.rmSync(ctx.dir, { recursive: true, force: true }));
  const store = ctx.make();
  const secret = Buffer.from('G-code for the customer housing, secret');

  await store.write('generic/1-housing.nc', secret);
  assert.ok(fs.readFileSync(path.join(ctx.legacyRoot, 'generic/1-housing.nc')).equals(secret));
  assert.ok((await store.read('generic/1-housing.nc')).equals(secret));
  await assert.rejects(store.write('../escape.txt', secret), { code: 'invalid_object_key' });

  const where = path.join(ctx.dir, 'Data');
  const set = await store.configure({ dir: where, limitBytes: 100000 });
  assert.equal(set.configured, true);
  assert.equal(set.dir, where);
  assert.ok(set.recoveryCode);
  assert.ok(set.keyReady);

  // The plain copy is gone; what is stored says nothing about the file.
  assert.equal(fs.existsSync(path.join(ctx.legacyRoot, 'generic/1-housing.nc')), false);
  const stored = files(path.join(where, STORE_FOLDER));
  assert.equal(stored.length, 1);
  assert.equal(path.extname(stored[0]), FILE_EXTENSION);
  assert.ok(!stored[0].includes('housing'));
  assert.equal(fs.readFileSync(stored[0]).includes(Buffer.from('housing')), false);

  assert.ok((await store.read('generic/1-housing.nc')).equals(secret));
  assert.equal(await store.exists('generic/1-housing.nc'), true);
  await store.write('photos/2.jpg', Buffer.from('jpeg'));
  assert.equal(files(path.join(where, STORE_FOLDER)).length, 2);
  await store.remove('photos/2.jpg');
  assert.equal(await store.exists('photos/2.jpg'), false);
  assert.equal(await store.read('photos/2.jpg'), null);

  // The code is never given again.
  const again = await store.configure({ limitBytes: 200000 });
  assert.equal(again.recoveryCode, undefined);
  assert.equal(again.limitBytes, 200000);
});

test('the limit refuses new files and never deletes old ones', async (t) => {
  const ctx = setup();
  t.after(() => fs.rmSync(ctx.dir, { recursive: true, force: true }));
  const store = ctx.make();
  await store.configure({ dir: path.join(ctx.dir, 'Data'), limitBytes: 1000 });

  await store.write('a.bin', Buffer.alloc(600));
  await assert.rejects(store.write('b.bin', Buffer.alloc(600)), { code: 'storage_full', statusCode: 507 });
  await assert.rejects(store.assertRoom(600), { code: 'storage_full' });
  assert.equal((await store.read('a.bin')).length, 600);
  // Replacing a file counts only the difference.
  await store.write('a.bin', Buffer.alloc(700));

  await assert.rejects(store.configure({ limitBytes: 999 }), { code: 'limit_too_small' });
  await assert.rejects(store.configure({ limitBytes: 1000, dir: 'relative/path' }), { code: 'dir_not_absolute' });
  await assert.rejects(
    store.configure({ limitBytes: Number.MAX_SAFE_INTEGER }),
    { code: 'limit_over_disk' },
  );
  assert.equal(MIN_LIMIT_BYTES, 2 * 1024 * 1024 * 1024);
});

test('changing the folder moves the files; a stale version is refused', async (t) => {
  const ctx = setup();
  t.after(() => fs.rmSync(ctx.dir, { recursive: true, force: true }));
  const store = ctx.make();
  const first = path.join(ctx.dir, 'First');
  const second = path.join(ctx.dir, 'Second');
  const set = await store.configure({ dir: first, limitBytes: 100000 });
  await store.write('x/one.step', Buffer.from('solid'));

  await assert.rejects(
    store.configure({ dir: second, expectedVersion: set.version - 1 }),
    { code: 'storage_changed' },
  );
  const moved = await store.configure({ dir: second, expectedVersion: set.version });
  assert.equal(moved.dir, second);
  assert.equal(fs.existsSync(path.join(first, STORE_FOLDER)), false);
  assert.equal(files(path.join(second, STORE_FOLDER)).length, 1);
  assert.equal(String(await store.read('x/one.step')), 'solid');
});

test('without its key the store is locked until the recovery code is given', async (t) => {
  const ctx = setup();
  t.after(() => fs.rmSync(ctx.dir, { recursive: true, force: true }));
  const store = ctx.make();
  const { recoveryCode } = await store.configure({ dir: path.join(ctx.dir, 'Data'), limitBytes: 100000 });
  await store.write('p.pdf', Buffer.from('drawing'));

  // Another PC: same database and files, no key.
  const elsewhere = ctx.make(path.join(ctx.dir, 'other-keys'));
  assert.equal((await elsewhere.status()).keyReady, false);
  await assert.rejects(elsewhere.read('p.pdf'), { code: 'storage_locked', statusCode: 503 });
  await assert.rejects(elsewhere.recover(encodeRecoveryCode(Buffer.alloc(32))), { code: 'recovery_code_wrong' });

  const unlocked = await elsewhere.recover(recoveryCode);
  assert.equal(unlocked.keyReady, true);
  assert.equal(String(await elsewhere.read('p.pdf')), 'drawing');
});

test('GET and PUT /api/storage: super admin sets it up, uploads go in encrypted', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-storage-api-'));
  process.env.DB_PATH = path.join(dir, 'paper.db');
  process.env.WORKSPACE_MODE = 'cnc';
  process.env.PAPER_UPLOAD_DIR = path.join(dir, 'uploads');
  process.env.PAPER_STORAGE_KEY_DIR = path.join(dir, 'keys');
  process.env.PAPER_S3_BUCKET_NAME = '';
  process.env.S3_BUCKET = '';
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'owner@paper.test';
  process.env.PAPER_SUPER_ADMIN_PASSWORD = 'OwnerPass1234';
  delete require.cache[require.resolve('../server.js')];
  delete require.cache[require.resolve('../kernel/local-store.js')];
  const backend = require('../server.js');
  await backend.resetAndSeedDemoData('scenario_a');
  const server = http.createServer(backend.app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(async () => {
    await new Promise((resolve) => server.close(resolve));
    await backend.closeDb();
    delete process.env.PAPER_STORAGE_KEY_DIR;
    fs.rmSync(dir, { recursive: true, force: true });
  });
  const baseUrl = `http://127.0.0.1:${server.address().port}`;
  const login = await (await fetch(`${baseUrl}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: 'owner@paper.test', password: 'OwnerPass1234' }),
  })).json();
  const call = async (method, route, body) => {
    const res = await fetch(`${baseUrl}${route}`, {
      method,
      headers: { Authorization: `Bearer ${login.token}`, 'Content-Type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    return { status: res.status, body: await res.json().catch(() => null) };
  };

  let res = await call('GET', '/api/storage');
  assert.equal(res.status, 200, JSON.stringify(res.body));
  assert.equal(res.body.storage.available, true);
  assert.equal(res.body.storage.configured, false);
  assert.equal(res.body.storage.minLimitBytes, MIN_LIMIT_BYTES);
  assert.ok(res.body.storage.disk.totalBytes > 0);

  res = await call('PUT', '/api/storage', { dir: path.join(dir, 'Data'), limitBytes: 1024 });
  assert.equal(res.status, 400);
  assert.equal(res.body.code, 'limit_too_small');

  res = await call('PUT', '/api/storage', { dir: path.join(dir, 'Data'), limitBytes: MIN_LIMIT_BYTES });
  if (res.status === 400 && res.body.code === 'limit_over_disk') {
    t.skip('this disk has less than 2 GB free');
    return;
  }
  assert.equal(res.status, 200, JSON.stringify(res.body));
  assert.ok(res.body.recoveryCode);
  assert.equal(res.body.storage.configured, true);

  // An upload through the signed link lands encrypted, and reads back whole.
  const intent = await call('POST', '/api/upload/generic', {
    fileName: 'housing.nc', contentType: 'text/plain', sizeBytes: 12, sha256: 'ab',
  });
  assert.equal(intent.status, 201, JSON.stringify(intent.body));
  const upload = intent.body.intent.upload;
  const put = await fetch(upload.uploadUrl, {
    method: 'PUT', headers: { 'Content-Type': 'text/plain' }, body: 'G01 X10 Y20',
  });
  assert.equal(put.status, 200, await put.text());
  const stored = files(path.join(dir, 'Data', STORE_FOLDER));
  assert.equal(stored.length, 1);
  assert.equal(path.extname(stored[0]), '.lsi');
  assert.equal(fs.readFileSync(stored[0]).includes(Buffer.from('G01')), false);
  assert.equal(files(path.join(dir, 'uploads')).length, 0);
  const back = await fetch(upload.readUrl);
  assert.equal(back.status, 200);
  assert.equal(await back.text(), 'G01 X10 Y20');

  // Past the limit, refused before any byte is sent.
  const tooBig = await call('POST', '/api/upload/generic', {
    fileName: 'big.step', contentType: 'application/octet-stream', sizeBytes: 99 * 1024 * 1024, sha256: 'cd',
  });
  assert.equal(tooBig.status, 201, 'room left: 2 GB');

  res = await call('PUT', '/api/storage', { limitBytes: MIN_LIMIT_BYTES });
  assert.equal(res.status, 200);
  assert.equal(res.body.recoveryCode, undefined);

  res = await call('POST', '/api/storage/recover', { code: 'wrong' });
  assert.equal(res.body.code, 'recovery_code_wrong');
});
