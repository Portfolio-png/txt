'use strict';

const assert = require('node:assert/strict');
const http = require('node:http');
const path = require('node:path');
const test = require('node:test');
const { makeTempDir } = require('./helpers/temp-dir');
const { appcastXml, compareBuilds, objectKeyFor } = require('../kernel/app-releases');
const { API_VERSION } = require('../kernel/api-versions');

// The Mac app updates itself from the server it talks to (Sparkle). What a
// server's Macs run is what was published on THAT server
// (Docs/architecture/15-mac-app-updates.md).

const SIG_A = 'pCQS345zH9AVkzNpCdlU/+0Kb1+m18Df2eqQmGE8nBxlP2whVhhEI5X6eAg36EL9aeNR4fcceSHCCYgUjoEhAA==';

test('builds compare part by part as numbers — and the new scheme is newer than the old one', () => {
  assert.equal(compareBuilds('1.26.12071530', '1.0.12041739'), 1);
  assert.equal(compareBuilds('1.27.01051200', '1.26.12312359'), 1, 'January of the next year is newer');
  assert.equal(compareBuilds('1.0.2', '1.0.10'), -1);
  assert.equal(compareBuilds('1.0', '1.0.0'), 0);
});

test('the feed is Sparkle 2 RSS with the signature, length and a link back to this server', () => {
  const xml = appcastXml(
    [{
      build: '1.26.12071530', version: '1.26.12071530', published_at: '2026-12-07T10:00:00.000Z',
      minimum_system_version: '10.15', critical: 1, notes: 'Fixes <b>raw</b> ]]> material', length: 17658476,
      ed_signature: SIG_A,
    }],
    new Map([['1.26.12071530', [{ from_build: '1.26.12051000', length: 900, ed_signature: SIG_A }]]]),
    'http://16.170.236.173:18080',
  );
  assert.match(xml, /<sparkle:version>1\.26\.12071530<\/sparkle:version>/);
  assert.match(xml, /<sparkle:criticalUpdate><\/sparkle:criticalUpdate>/);
  assert.match(xml, /url="http:\/\/16\.170\.236\.173:18080\/api\/app\/macos\/download\/1\.26\.12071530"/);
  assert.match(xml, /length="17658476"/);
  assert.match(xml, new RegExp(`sparkle:edSignature="${SIG_A.replace(/[+/]/g, '\\$&')}"`));
  assert.match(xml, /sparkle:deltaFrom="1\.26\.12051000"/);
  assert.match(xml, /\/api\/app\/macos\/delta\/1\.26\.12051000\/1\.26\.12071530/);
  assert.ok(xml.includes(']]]]><![CDATA[>'), 'a "]]>" in the notes cannot end the CDATA early');
});

async function boot() {
  const tempDir = makeTempDir('paper-app-releases-');
  process.env.DB_PATH = path.join(tempDir, 'paper.db');
  process.env.PAPER_UPLOAD_DIR = path.join(tempDir, 'uploads');
  delete process.env.PAPER_S3_BUCKET_NAME;
  delete process.env.S3_BUCKET;
  process.env.PAPER_SUPER_ADMIN_EMAIL = 'releases@paper.test';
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
    body: JSON.stringify({ email: 'releases@paper.test', password: 'OwnerPass1234' }),
  }).then((r) => r.json());
  const call = async (method, route, body, token = login.token) => {
    const response = await fetch(`${baseUrl}${route}`, {
      method,
      redirect: 'manual',
      headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: `Bearer ${token}` } : {}) },
      body: body == null ? undefined : JSON.stringify(body),
    });
    const text = await response.text();
    let json = null;
    try { json = JSON.parse(text); } catch (_) { /* XML or empty */ }
    return { status: response.status, json, text, location: response.headers.get('location'), type: response.headers.get('content-type') };
  };
  /// Uploads [bytes] for a build (or a delta) and returns its object key.
  const upload = async (build, bytes, fromBuild) => {
    const ticket = await call('POST', '/api/app/releases/upload-url', { platform: 'macos', build, fromBuild });
    assert.equal(ticket.status, 200, ticket.text);
    const put = await fetch(ticket.json.uploadUrl, {
      method: 'PUT', headers: { 'Content-Type': 'application/octet-stream' }, body: bytes,
    });
    assert.equal(put.status, 200, await put.text());
    return ticket.json.objectKey;
  };
  const publish = async (build, extra = {}) => {
    const bytes = Buffer.from(`zip of ${build}`);
    const objectKey = await upload(build, bytes);
    return call('POST', '/api/app/releases', {
      platform: 'macos', build, version: build, apiVersion: API_VERSION, objectKey,
      length: bytes.length, edSignature: SIG_A, minimumSystemVersion: '10.15', ...extra,
    });
  };
  return { backend, server, baseUrl, call, upload, publish };
}

test('publish a build: the feed offers it, the download link serves the very bytes uploaded', async (t) => {
  const ctx = await boot();
  t.after(() => new Promise((resolve) => ctx.server.close(resolve)));

  const empty = await ctx.call('GET', '/api/app/macos/appcast.xml', null, null);
  assert.equal(empty.status, 200);
  assert.match(empty.type, /rss\+xml/);
  assert.doesNotMatch(empty.text, /<item>/, 'nothing published yet: nothing offered');

  const published = await ctx.publish('1.26.12071530', { notes: 'First self-updating build', critical: true });
  assert.equal(published.status, 201, published.text);

  const feed = await ctx.call('GET', '/api/app/macos/appcast.xml', null, null);
  assert.match(feed.text, /<sparkle:version>1\.26\.12071530<\/sparkle:version>/);
  assert.match(feed.text, /criticalUpdate/);
  assert.ok(feed.text.includes(`${ctx.baseUrl}/api/app/macos/download/1.26.12071530`), 'links point back at this server');

  const download = await ctx.call('GET', '/api/app/macos/download/1.26.12071530', null, null);
  assert.equal(download.status, 302);
  const file = await fetch(download.location);
  assert.equal(file.status, 200);
  assert.equal(Buffer.from(await file.arrayBuffer()).toString(), 'zip of 1.26.12071530');

  assert.equal((await ctx.call('GET', '/api/app/macos/download/9.9.9', null, null)).status, 404);
});

test('a build that speaks a newer API than the server is refused — deploy the server first', async (t) => {
  const ctx = await boot();
  t.after(() => new Promise((resolve) => ctx.server.close(resolve)));
  const answer = await ctx.publish('1.26.12071530', { apiVersion: API_VERSION + 1 });
  assert.equal(answer.status, 409);
  assert.equal(answer.json.code, 'app_newer_than_server');
  assert.doesNotMatch((await ctx.call('GET', '/api/app/macos/appcast.xml', null, null)).text, /<item>/);
});

test('builds only go up; a withdrawn build stops being offered and its number stays used', async (t) => {
  const ctx = await boot();
  t.after(() => new Promise((resolve) => ctx.server.close(resolve)));
  assert.equal((await ctx.publish('1.26.12071530')).status, 201);
  const older = await ctx.publish('1.26.12061000');
  assert.equal(older.status, 409);
  assert.equal(older.json.code, 'build_not_newer');
  assert.equal((await ctx.publish('1.26.12071530')).json.code, 'build_not_newer', 'the same build twice');

  assert.equal((await ctx.publish('1.26.12081200')).status, 201);
  const withdrawn = await ctx.call('POST', '/api/app/releases/macos/1.26.12081200/withdraw', {});
  assert.equal(withdrawn.status, 200, withdrawn.text);
  const feed = await ctx.call('GET', '/api/app/macos/appcast.xml', null, null);
  assert.doesNotMatch(feed.text, /1\.26\.12081200/);
  assert.match(feed.text, /1\.26\.12071530/, 'the one before is offered again');
  assert.equal((await ctx.call('GET', '/api/app/macos/download/1.26.12081200', null, null)).status, 404);
  assert.equal((await ctx.publish('1.26.12081200')).json.code, 'build_not_newer', 'a rollback is a NEWER build');

  const list = await ctx.call('GET', '/api/app/releases?platform=macos');
  assert.deepEqual(list.json.releases.map((r) => [r.build, r.state, r.offered]), [
    ['1.26.12081200', 'withdrawn', false],
    ['1.26.12071530', 'published', true],
  ]);
});

test('a delta is offered inside its build and served from its own link', async (t) => {
  const ctx = await boot();
  t.after(() => new Promise((resolve) => ctx.server.close(resolve)));
  assert.equal((await ctx.publish('1.26.12071530')).status, 201);
  const deltaBytes = Buffer.from('delta bytes');
  const deltaKey = await ctx.upload('1.26.12081200', deltaBytes, '1.26.12071530');
  assert.equal(deltaKey, objectKeyFor('macos', '1.26.12081200', '1.26.12071530'));
  const answer = await ctx.publish('1.26.12081200', {
    deltas: [{ fromBuild: '1.26.12071530', objectKey: deltaKey, length: deltaBytes.length, edSignature: SIG_A }],
  });
  assert.equal(answer.status, 201, answer.text);
  const feed = await ctx.call('GET', '/api/app/macos/appcast.xml', null, null);
  assert.match(feed.text, /sparkle:deltaFrom="1\.26\.12071530"/);
  const link = await ctx.call('GET', '/api/app/macos/delta/1.26.12071530/1.26.12081200', null, null);
  assert.equal(link.status, 302);
  assert.equal(Buffer.from(await (await fetch(link.location)).arrayBuffer()).toString(), 'delta bytes');
});

test('publishing needs an admin and a file that really arrived; the feed needs no login', async (t) => {
  const ctx = await boot();
  t.after(() => new Promise((resolve) => ctx.server.close(resolve)));
  assert.equal((await ctx.call('POST', '/api/app/releases/upload-url', { build: '1.26.1' }, null)).status, 401);
  assert.equal((await ctx.call('GET', '/api/app/releases', null, null)).status, 401);
  const missing = await ctx.call('POST', '/api/app/releases', {
    platform: 'macos', build: '1.26.1', apiVersion: API_VERSION, objectKey: objectKeyFor('macos', '1.26.1'),
    length: 10, edSignature: SIG_A,
  });
  assert.equal(missing.status, 400, 'nothing was uploaded there');
  const wrongKey = await ctx.call('POST', '/api/app/releases', {
    platform: 'macos', build: '1.26.1', apiVersion: API_VERSION, objectKey: 'item-photos/x.png',
    length: 10, edSignature: SIG_A,
  });
  assert.equal(wrongKey.json.code, 'object_key_invalid');
  assert.equal((await ctx.call('POST', '/api/app/releases/upload-url', { build: 'latest' })).json.code, 'build_invalid');
  assert.equal((await ctx.call('GET', '/api/app/windows/appcast.xml', null, null)).status, 400);
});
