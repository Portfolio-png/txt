const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const http = require('node:http');
const path = require('node:path');
const test = require('node:test');
const { makeTempDir } = require('./helpers/temp-dir');

// An employee's photo, Aadhar card and PAN card, from the phone or this PC
// (owner, 2026-12-01: "for photo, aadhar card, pan card uploads give those two
// options of take from phone or upload from pc"). The photo is the employee's
// picture; each card is a named document, and lands on its own field.

function listen(app) {
  return new Promise((resolve, reject) => {
    const server = http.createServer(app);
    server.listen(0, '127.0.0.1', () => resolve({ server, port: server.address().port }));
    server.on('error', reject);
  });
}

const sha = (bytes) => crypto.createHash('sha256').update(bytes).digest('hex');
const jpeg = (text) => Buffer.concat([Buffer.from([0xff, 0xd8, 0xff]), Buffer.from(text)]);

test('an employee takes a photo and its ID cards from the PC, and asks the phone for them', async () => {
  const tempDir = makeTempDir('paper-employee-photos-');
  process.env.DB_PATH = path.join(tempDir, 'paper.db');
  process.env.PAPER_UPLOAD_DIR = path.join(tempDir, 'uploads');
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'staff-photos@paper.local';
  process.env.PAPER_SUPER_ADMIN_PASSWORD = 'OwnerPass1234';
  delete process.env.PAPER_S3_BUCKET_NAME;
  delete process.env.S3_BUCKET;
  delete require.cache[require.resolve('../server.js')];
  const backend = require('../server.js');
  await backend.resetAndSeedDemoData();
  const { server, port } = await listen(backend.app);
  const base = `http://127.0.0.1:${port}`;
  const token = (await (await fetch(`${base}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'X-Client-Platform': 'desktop' },
    body: JSON.stringify({ email: 'staff-photos@paper.local', password: 'OwnerPass1234' }),
  })).json()).token;
  const call = async (method, url, body) => {
    const response = await fetch(`${base}${url}`, {
      method,
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    return { status: response.status, body: await response.json() };
  };
  const upload = async ({ entityId, bytes, documentTitle, uploadType }) => {
    const intent = await call('POST', '/api/assets/upload-intent', {
      uploadType,
      entityType: 'employee',
      entityId,
      fileName: 'shot.jpg',
      contentType: 'image/jpeg',
      sizeBytes: bytes.length,
      sha256: sha(bytes),
      isPrimary: documentTitle == null,
      documentTitle,
    });
    assert.ok(intent.status < 300, JSON.stringify(intent.body));
    const { upload: target } = intent.body.intent;
    const put = await fetch(target.uploadUrl, { method: 'PUT', headers: target.headers, body: bytes });
    assert.equal(put.status, 200);
    const done = await call('POST', '/api/assets/upload-complete', {
      uploadSessionId: target.uploadSessionId,
      objectKey: target.objectKey,
    });
    assert.equal(done.status, 200, JSON.stringify(done.body));
  };
  const employeeNamed = async (id) =>
    (await call('GET', '/api/employees')).body.employees.find((e) => e.id === id);

  try {
    const dept = (await call('POST', '/api/departments', { name: 'Press Shop' })).body.department;
    const made = await call('POST', '/api/employees', { departmentId: dept.id, name: 'Sunil', role: 'Operator' });
    assert.equal(made.status, 201, JSON.stringify(made.body));
    const id = made.body.employee.id;

    // From the PC: the photo, then each card onto its own field.
    await upload({ entityId: id, bytes: jpeg('face'), uploadType: 'PARTY_IMAGE' });
    await upload({ entityId: id, bytes: jpeg('aadhar'), uploadType: 'PARTY_DOCUMENT', documentTitle: 'Aadhar Card' });
    await upload({ entityId: id, bytes: jpeg('pan'), uploadType: 'PARTY_DOCUMENT', documentTitle: 'PAN Card' });
    const after = await employeeNamed(id);
    for (const field of ['employeePhotoUrl', 'aadharPhotoUrl', 'panPhotoUrl']) {
      assert.match(after[field], /\/api\/assets\/view\//, field);
    }
    assert.notEqual(after.aadharPhotoUrl, after.panPhotoUrl);
    assert.notEqual(after.employeePhotoUrl, after.aadharPhotoUrl, 'a card is not the photo');

    // The phone: asked by name, with who it is for.
    const photo = await call('POST', '/api/photo-requests', { entityType: 'employee', entityId: id });
    assert.equal(photo.status, 201, JSON.stringify(photo.body));
    assert.equal(photo.body.request.details.kind, 'Employee photo');
    assert.equal(photo.body.request.details.title, 'Sunil');
    const card = await call('POST', '/api/photo-requests', { entityType: 'employee', entityId: id, documentTitle: 'Aadhar Card' });
    assert.equal(card.status, 201, JSON.stringify(card.body));
    assert.equal(card.body.request.details.kind, 'Aadhar Card');
    assert.deepEqual(card.body.request.details.lines.map((l) => l.label), ['Role', 'Department']);
  } finally {
    server.closeAllConnections?.();
    await new Promise((resolve) => server.close(() => resolve()));
  }
});
