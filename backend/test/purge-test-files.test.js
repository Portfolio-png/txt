const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { makeTempDir } = require('./helpers/temp-dir');
const { purge } = require('../scripts/purge-test-files');

// The go-live purge (owner, 2026-12-02): after Clear Data, every stored file
// and every backup of the test workspace goes. It must refuse while the
// database still names a file, delete nothing without --yes, and empty a
// bucket of every version.

async function workspace() {
  const dir = makeTempDir('paper-purge-');
  process.env.DB_PATH = path.join(dir, 'paper.db');
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'purge@example.test';
  process.env.PAPER_SUPER_ADMIN_PASSWORD = 'OwnerPass1234';
  delete require.cache[require.resolve('../server.js')];
  const backend = require('../server.js');
  await backend.resetAndSeedDemoData();
  const uploadDir = path.join(dir, 'uploads');
  const backupDir = path.join(dir, 'backups');
  fs.mkdirSync(path.join(uploadDir, 'employee', '3'), { recursive: true });
  fs.mkdirSync(backupDir, { recursive: true });
  fs.writeFileSync(path.join(uploadDir, 'employee', '3', 'aadhar.jpg'), 'scan');
  fs.writeFileSync(path.join(backupDir, 'paper-2026-11-30.db'), 'old');
  return {
    backend,
    settings: { dbPath: process.env.DB_PATH, bucket: '', uploadDir, backupDir },
  };
}

test('refuses while the database still names a stored file', async () => {
  const { backend, settings } = await workspace();
  await backend.run(
    `INSERT INTO uploaded_assets (entity_type, entity_id, file_name, content_type, sha256, object_key, created_at)
     VALUES ('employee', 3, 'aadhar.jpg', 'image/jpeg', 'x', 'employee/3/aadhar.jpg', datetime('now'))`,
  );
  const lines = [];
  const report = await purge({ settings, yes: true, force: false, log: (l) => lines.push(l) });
  assert.equal(report.refused, true);
  assert.match(lines[0], /run Clear Data first/);
  assert.ok(fs.existsSync(path.join(settings.uploadDir, 'employee', '3', 'aadhar.jpg')), 'nothing deleted');
});

test('without --yes it reports and deletes nothing; with --yes the files and backups go', async () => {
  const { settings } = await workspace();
  const lines = [];
  await purge({ settings, yes: false, force: false, log: (l) => lines.push(l) });
  assert.ok(lines.some((l) => /1 files/.test(l)), lines.join('\n'));
  assert.ok(fs.existsSync(path.join(settings.backupDir, 'paper-2026-11-30.db')));

  const report = await purge({ settings, yes: true, force: false, log: () => {} });
  assert.equal(report.localFiles, 1);
  assert.equal(report.backups, 1);
  assert.equal(fs.existsSync(path.join(settings.uploadDir, 'employee', '3', 'aadhar.jpg')), false);
  assert.equal(fs.existsSync(path.join(settings.backupDir, 'paper-2026-11-30.db')), false);
});

test('a bucket is emptied of every version, a thousand at a time', async () => {
  const { settings } = await workspace();
  // A stand-in for the S3 client: 2,500 versions over two listing pages.
  const versions = Array.from({ length: 2500 }, (_, i) => ({ Key: `k/${i}`, VersionId: `v${i}`, Size: 10 }));
  const deletedBatches = [];
  class Command { constructor(input) { this.input = input; this.kind = this.constructor.name; } }
  const sdk = {
    ListObjectVersionsCommand: class ListObjectVersionsCommand extends Command {},
    ListObjectsV2Command: class ListObjectsV2Command extends Command {},
    DeleteObjectsCommand: class DeleteObjectsCommand extends Command {},
  };
  const s3 = {
    async send(command) {
      if (command.kind === 'ListObjectVersionsCommand') {
        const start = command.input.KeyMarker ? 1500 : 0;
        const page = versions.slice(start, start + 1500);
        const more = start + 1500 < versions.length;
        return { Versions: page, IsTruncated: more, NextKeyMarker: more ? 'k' : undefined, NextVersionIdMarker: more ? 'v' : undefined };
      }
      if (command.kind === 'DeleteObjectsCommand') {
        deletedBatches.push(command.input.Delete.Objects);
        return { Errors: [] };
      }
      throw new Error(`unexpected ${command.kind}`);
    },
  };
  // Not without the bucket's name typed out.
  const unconfirmed = await purge({
    settings: { ...settings, bucket: 'paper-test-bucket' },
    yes: true,
    force: false,
    s3,
    sdk,
    log: () => {},
  });
  assert.equal(unconfirmed.refused, true);
  assert.deepEqual(deletedBatches, []);

  const report = await purge({
    settings: { ...settings, bucket: 'paper-test-bucket' },
    yes: true,
    force: false,
    confirmBucket: 'paper-test-bucket',
    s3,
    sdk,
    log: () => {},
  });
  assert.equal(report.objects, 2500);
  assert.deepEqual(deletedBatches.map((b) => b.length), [1000, 1000, 500]);
  assert.deepEqual(deletedBatches[0][0], { Key: 'k/0', VersionId: 'v0' });
  // The local folder is not touched when a bucket is the store.
  assert.ok(fs.existsSync(path.join(settings.uploadDir, 'employee', '3', 'aadhar.jpg')));
});
