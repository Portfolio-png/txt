#!/usr/bin/env node
'use strict';

// Deletes every stored file and every backup a workspace has, for the day test
// data ends and real data begins (owner, 2026-12-02: "today officially we're
// deploying for our first client … till date everything was just testing").
//
// Clear Data empties the database but leaves the files: uploaded photos,
// Aadhaar / PAN scans, company documents, PO files, challan templates, CAD
// files — in S3, or in the local uploads folder when there is no bucket — and
// the backups, which still hold the whole test workspace. This removes them.
//
// Run it AFTER Clear Data, on the server, with the server's own settings:
//
//   DB_PATH=<the server's database> node scripts/purge-test-files.js --env .env
//   DB_PATH=<the server's database> node scripts/purge-test-files.js --env .env --yes --confirm-bucket <bucket>
//
// Values already in the environment win over the file, as in the server.
//
// Without --yes it only reports what it would delete. It refuses while the
// database still names a stored file (Clear Data has not run), unless --force.
//
// The S3 bucket is emptied WHOLE, every version included: everything in it so
// far is test data. Staging uses the same bucket, so its files go too — and,
// once a client's files are in it, so would theirs: the database check cannot
// see another environment's files. So deleting from a bucket also needs
// --confirm-bucket with its name typed out, and this is a go-live tool, not a
// routine one.

const fs = require('node:fs');
const path = require('node:path');

const KEY_COLUMNS = [
  ['uploaded_assets', 'object_key'],
  ['asset_upload_sessions', 'object_key'],
  ['po_documents', 'object_key'],
  ['po_upload_sessions', 'object_key'],
  ['item_attachments', 'object_key'],
  ['challan_templates', 'background_object_key'],
  ['challan_template_mappings', 'asset_object_key'],
  ['challan_template_upload_sessions', 'object_key'],
  ['delivery_challan_report_groups', 'asset_object_key'],
  ['unit_conversion_points', 'object_key'],
  ['items', 'cad_file_key'],
  ['item_unit_conversions', 'cad_file_key'],
];

function parseArgs(argv) {
  const args = { yes: false, force: false, env: null, confirmBucket: '' };
  for (let i = 0; i < argv.length; i += 1) {
    if (argv[i] === '--yes') args.yes = true;
    else if (argv[i] === '--force') args.force = true;
    else if (argv[i] === '--env') args.env = argv[++i];
    else if (argv[i] === '--confirm-bucket') args.confirmBucket = String(argv[++i] || '');
  }
  return args;
}

/// KEY=VALUE lines, as the deploy writes them. No quoting rules beyond
/// stripping one pair of surrounding quotes.
function readEnvFile(file) {
  const env = {};
  for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
    const match = line.match(/^\s*([A-Za-z_][A-Za-z0-9_]*)=(.*)$/);
    if (!match) continue;
    env[match[1]] = match[2].trim().replace(/^(['"])(.*)\1$/, '$2');
  }
  return env;
}

function settingsFrom(env, backendDir) {
  const dbPath = env.DB_PATH || path.join(backendDir, 'paper.db');
  const endpoint = String(env.S3_ENDPOINT || '').trim().replace(/\/+$/, '');
  return {
    dbPath,
    bucket: String(env.PAPER_S3_BUCKET_NAME || env.S3_BUCKET || '').trim(),
    region: String(env.PAPER_S3_REGION || env.S3_REGION || 'us-east-1').trim() || 'us-east-1',
    endpoint,
    forcePathStyle: /^(1|true|yes)$/i.test(String(env.S3_FORCE_PATH_STYLE ?? (endpoint ? 'true' : ''))),
    credentials: env.AWS_ACCESS_KEY_ID && env.AWS_SECRET_ACCESS_KEY
      ? { accessKeyId: env.AWS_ACCESS_KEY_ID, secretAccessKey: env.AWS_SECRET_ACCESS_KEY }
      : undefined,
    uploadDir: path.resolve(env.PAPER_UPLOAD_DIR || path.join(backendDir, 'uploads')),
    backupDir: path.resolve(env.PAPER_BACKUP_DIR || path.join(path.dirname(dbPath), 'backups')),
  };
}

/// How many stored files the database still names. Anything above zero means
/// Clear Data has not run, and emptying the store would break live records.
async function filesStillNamed(dbPath) {
  const sqlite3 = require('sqlite3');
  const db = await new Promise((resolve, reject) => {
    const handle = new sqlite3.Database(dbPath, sqlite3.OPEN_READONLY, (error) =>
      (error ? reject(error) : resolve(handle)));
  });
  const get = (sql) => new Promise((resolve) => db.get(sql, (error, row) => resolve(error ? null : row)));
  const named = {};
  try {
    for (const [table, column] of KEY_COLUMNS) {
      const row = await get(
        `SELECT COUNT(*) AS n FROM ${table} WHERE COALESCE(${column}, '') <> ''` +
          (table === 'uploaded_assets' ? " AND status <> 'purged'" : ''),
      );
      if (row && row.n > 0) named[table] = row.n;
    }
  } finally {
    await new Promise((resolve) => db.close(() => resolve()));
  }
  return named;
}

/// Every object and every version in [bucket]. Falls back to plain listing
/// when versions may not be listed.
async function listBucket(s3, bucket, sdk) {
  const entries = [];
  try {
    let KeyMarker;
    let VersionIdMarker;
    do {
      const page = await s3.send(new sdk.ListObjectVersionsCommand({ Bucket: bucket, KeyMarker, VersionIdMarker }));
      for (const v of [...(page.Versions || []), ...(page.DeleteMarkers || [])]) {
        entries.push({ Key: v.Key, VersionId: v.VersionId, Size: v.Size || 0 });
      }
      KeyMarker = page.IsTruncated ? page.NextKeyMarker : undefined;
      VersionIdMarker = page.IsTruncated ? page.NextVersionIdMarker : undefined;
    } while (KeyMarker);
    return { entries, versioned: true };
  } catch (error) {
    if (!/AccessDenied|NotImplemented/i.test(String(error.name || error.Code || error.message))) throw error;
  }
  let ContinuationToken;
  do {
    const page = await s3.send(new sdk.ListObjectsV2Command({ Bucket: bucket, ContinuationToken }));
    for (const o of page.Contents || []) entries.push({ Key: o.Key, Size: o.Size || 0 });
    ContinuationToken = page.IsTruncated ? page.NextContinuationToken : undefined;
  } while (ContinuationToken);
  return { entries, versioned: false };
}

async function emptyBucket(s3, bucket, entries, sdk) {
  let deleted = 0;
  const failed = [];
  for (let i = 0; i < entries.length; i += 1000) {
    const batch = entries.slice(i, i + 1000).map(({ Key, VersionId }) => (VersionId ? { Key, VersionId } : { Key }));
    const result = await s3.send(new sdk.DeleteObjectsCommand({ Bucket: bucket, Delete: { Objects: batch, Quiet: true } }));
    failed.push(...(result.Errors || []));
    deleted += batch.length - (result.Errors || []).length;
  }
  return { deleted, failed };
}

function filesUnder(dir) {
  if (!fs.existsSync(dir)) return [];
  const out = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) out.push(...filesUnder(full));
    else out.push(full);
  }
  return out;
}

const mb = (bytes) => `${(bytes / 1024 / 1024).toFixed(1)} MB`;

async function purge({ settings, yes, force, confirmBucket = '', s3 = null, sdk = null, log = console.log }) {
  const named = await filesStillNamed(settings.dbPath);
  if (Object.keys(named).length && !force) {
    log(`Refusing: ${settings.dbPath} still names stored files — run Clear Data first.`);
    log(JSON.stringify(named));
    return { refused: true };
  }

  if (yes && settings.bucket && confirmBucket !== settings.bucket) {
    log(`Refusing: emptying S3 bucket "${settings.bucket}" needs --confirm-bucket ${settings.bucket}`);
    return { refused: true };
  }

  const report = { refused: false, objects: 0, localFiles: 0, backups: 0 };

  // The store: the bucket, or the local uploads folder without one.
  if (settings.bucket) {
    sdk = sdk || require('@aws-sdk/client-s3');
    s3 = s3 || new sdk.S3Client({
      region: settings.region,
      endpoint: settings.endpoint || undefined,
      forcePathStyle: settings.forcePathStyle,
      credentials: settings.credentials,
    });
    const { entries, versioned } = await listBucket(s3, settings.bucket, sdk);
    const bytes = entries.reduce((sum, e) => sum + e.Size, 0);
    log(`S3 bucket ${settings.bucket}: ${entries.length} object${versioned ? ' versions' : 's'} (${mb(bytes)})${versioned ? '' : ' — versions not listable, current objects only'}`);
    if (yes && entries.length) {
      const { deleted, failed } = await emptyBucket(s3, settings.bucket, entries, sdk);
      log(`  deleted ${deleted}${failed.length ? `, FAILED ${failed.length}: ${JSON.stringify(failed.slice(0, 5))}` : ''}`);
      report.objects = deleted;
      report.failed = failed.length;
    }
  } else {
    const files = filesUnder(settings.uploadDir);
    log(`Local uploads ${settings.uploadDir}: ${files.length} files`);
    if (yes) {
      for (const file of files) fs.unlinkSync(file);
      report.localFiles = files.length;
    }
  }

  // The backups: every one so far holds test data.
  const backups = filesUnder(settings.backupDir);
  log(`Backups ${settings.backupDir}: ${backups.length} files`);
  if (yes) {
    for (const file of backups) fs.unlinkSync(file);
    report.backups = backups.length;
  }

  if (!yes) log('Nothing deleted. Run again with --yes to delete the above.');
  return report;
}

module.exports = { purge, settingsFrom, KEY_COLUMNS };

if (require.main === module) {
  const args = parseArgs(process.argv.slice(2));
  const backendDir = path.resolve(__dirname, '..');
  // As dotenv loads it in the server: a value already in the environment wins
  // over the file (pm2 sets DB_PATH; .env supplies the bucket).
  const env = { ...(args.env ? readEnvFile(args.env) : {}), ...process.env };
  purge({
    settings: settingsFrom(env, backendDir),
    yes: args.yes,
    force: args.force,
    confirmBucket: args.confirmBucket,
  })
    .then((report) => process.exit(report.refused || report.failed ? 1 : 0))
    .catch((error) => {
      console.error(error);
      process.exit(1);
    });
}
