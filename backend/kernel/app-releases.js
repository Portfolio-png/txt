'use strict';

// New builds of the Mac app, offered by the server its Macs talk to
// (Docs/architecture/15-mac-app-updates.md).
//
// The app embeds Sparkle. Every few hours it reads this server's feed, and when
// a newer build is published it downloads it, checks the build was signed with
// Paper's update key (EdDSA; the public half is in the app's Info.plist), and
// asks to Install and Relaunch. The server is where the decision lives: which
// build its Macs run is what was published HERE, so staging and production
// move separately, as the backend does.
//
//   GET  /api/app/macos/appcast.xml          public — Sparkle sends no login;
//                                           only versions and links are in it
//   GET  /api/app/macos/download/:build      public — 302 to a 15-minute link
//   GET  /api/app/macos/delta/:from/:build   public — same, for a delta
//   POST /api/app/releases/upload-url        admin — where to PUT a build
//   POST /api/app/releases                   admin — publish a build
//   GET  /api/app/releases                   admin — what was published
//   POST /api/app/releases/:platform/:build/withdraw   admin — stop offering it
//
// Rules:
//   - A build is offered only to an app this server can serve: its API
//     version is at most this server's (kernel/api-versions.js). Publishing a
//     newer one is refused (409 app_newer_than_server) — deploy the server
//     first.
//   - Builds only go up (409 build_not_newer): Sparkle never installs an older
//     build, so a rollback is a NEWER build of the old code.
//   - Files live under app-updates/ in the bucket, outside uploaded_assets, so
//     the asset sweep never deletes them.

const PLATFORMS = new Set(['macos']);
const BUILD_PATTERN = /^\d{1,10}(\.\d{1,10}){0,3}$/;
const SIGNATURE_PATTERN = /^[A-Za-z0-9+/]{40,200}={0,2}$/;
const FEED_ITEMS = 5;
const LINK_SECONDS = 15 * 60;

const SCHEMA = [
  `CREATE TABLE IF NOT EXISTS app_releases (
    platform TEXT NOT NULL,
    build TEXT NOT NULL,
    version TEXT NOT NULL,
    api_version INTEGER NOT NULL,
    object_key TEXT NOT NULL,
    length INTEGER NOT NULL,
    ed_signature TEXT NOT NULL,
    minimum_system_version TEXT,
    notes TEXT,
    critical INTEGER NOT NULL DEFAULT 0,
    state TEXT NOT NULL CHECK (state IN ('published', 'withdrawn')),
    published_at TEXT NOT NULL,
    published_by INTEGER,
    withdrawn_at TEXT,
    PRIMARY KEY (platform, build)
  )`,
  `CREATE TABLE IF NOT EXISTS app_release_deltas (
    platform TEXT NOT NULL,
    build TEXT NOT NULL,
    from_build TEXT NOT NULL,
    object_key TEXT NOT NULL,
    length INTEGER NOT NULL,
    ed_signature TEXT NOT NULL,
    PRIMARY KEY (platform, build, from_build)
  )`,
];

/// "1.26.12071530" against "1.0.12041739": part by part, as numbers, a
/// missing part counting as 0 — the order Sparkle uses for these.
function compareBuilds(a, b) {
  const pa = String(a).split('.').map(Number);
  const pb = String(b).split('.').map(Number);
  for (let i = 0; i < Math.max(pa.length, pb.length); i += 1) {
    const d = (pa[i] || 0) - (pb[i] || 0);
    if (d !== 0) return d < 0 ? -1 : 1;
  }
  return 0;
}

function xml(text) {
  return String(text ?? '')
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&apos;');
}

function cdata(text) {
  return `<![CDATA[${String(text ?? '').split(']]>').join(']]]]><![CDATA[>')}]]>`;
}

function objectKeyFor(platform, build, fromBuild = null) {
  return fromBuild
    ? `app-updates/${platform}/${build}/paper-${fromBuild}-to-${build}.delta`
    : `app-updates/${platform}/${build}/paper-${build}.zip`;
}

/// The Sparkle feed of [releases] (newest first), links under [origin].
function appcastXml(releases, deltasByBuild, origin, platform = 'macos') {
  const items = releases.map((r) => {
    const deltas = deltasByBuild.get(r.build) || [];
    return [
      '    <item>',
      `      <title>${xml(`Paper ${r.version}`)}</title>`,
      `      <pubDate>${new Date(r.published_at).toUTCString()}</pubDate>`,
      `      <sparkle:version>${xml(r.build)}</sparkle:version>`,
      `      <sparkle:shortVersionString>${xml(r.version)}</sparkle:shortVersionString>`,
      r.minimum_system_version
        ? `      <sparkle:minimumSystemVersion>${xml(r.minimum_system_version)}</sparkle:minimumSystemVersion>`
        : null,
      r.critical ? '      <sparkle:criticalUpdate></sparkle:criticalUpdate>' : null,
      r.notes ? `      <description>${cdata(r.notes)}</description>` : null,
      `      <enclosure url="${xml(`${origin}/api/app/${platform}/download/${encodeURIComponent(r.build)}`)}"`
        + ` length="${Number(r.length)}" type="application/octet-stream"`
        + ` sparkle:edSignature="${xml(r.ed_signature)}" />`,
      deltas.length ? '      <sparkle:deltas>' : null,
      ...deltas.map((d) => `        <enclosure url="${xml(
        `${origin}/api/app/${platform}/delta/${encodeURIComponent(d.from_build)}/${encodeURIComponent(r.build)}`,
      )}" sparkle:version="${xml(r.build)}" sparkle:shortVersionString="${xml(r.version)}"`
        + ` sparkle:deltaFrom="${xml(d.from_build)}" length="${Number(d.length)}"`
        + ` type="application/octet-stream" sparkle:edSignature="${xml(d.ed_signature)}" />`),
      deltas.length ? '      </sparkle:deltas>' : null,
      '    </item>',
    ].filter((line) => line != null).join('\n');
  });
  return [
    '<?xml version="1.0" encoding="utf-8"?>',
    '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"'
      + ' xmlns:dc="http://purl.org/dc/elements/1.1/">',
    '  <channel>',
    '    <title>Paper</title>',
    ...items,
    '  </channel>',
    '</rss>',
    '',
  ].join('\n');
}

function createAppReleases({
  run,
  get,
  all,
  requireAuth,
  presignS3Url,
  assertS3ObjectExists,
  apiVersion,
  clock = () => new Date(),
}) {
  async function ensureSchema() {
    for (const statement of SCHEMA) await run(statement);
  }

  function refuse(res, status, code, error) {
    res.status(status).json({ success: false, code, error });
  }

  const adminOnly = (req, res, next) => requireAuth(req, res, (error) => {
    if (error) return next(error);
    if (req.user?.role !== 'admin' && req.user?.role !== 'super_admin') {
      return res.status(403).json({ success: false, error: 'Only an admin can publish app updates.' });
    }
    return next();
  });

  /// What this server offers: published, readable by it, newest first.
  async function offered(platform) {
    const rows = await all(
      `SELECT * FROM app_releases WHERE platform = ? AND state = 'published' AND api_version <= ?`,
      [platform, apiVersion],
    );
    return rows.sort((a, b) => compareBuilds(b.build, a.build));
  }

  function origin(req) {
    return `${req.protocol}://${req.get('host')}`;
  }

  function platformOf(req, res) {
    const platform = String(req.params.platform || req.body?.platform || 'macos');
    if (!PLATFORMS.has(platform)) {
      refuse(res, 400, 'platform_unknown', 'Only macos is published this way.');
      return null;
    }
    return platform;
  }

  function register(app) {
    app.get('/api/app/:platform/appcast.xml', async (req, res) => {
      const platform = platformOf(req, res);
      if (!platform) return;
      try {
        const releases = (await offered(platform)).slice(0, FEED_ITEMS);
        const deltasByBuild = new Map();
        if (releases.length) {
          const deltas = await all(
            `SELECT * FROM app_release_deltas WHERE platform = ? AND build IN (${releases.map(() => '?').join(',')})`,
            [platform, ...releases.map((r) => r.build)],
          );
          for (const d of deltas) {
            if (!deltasByBuild.has(d.build)) deltasByBuild.set(d.build, []);
            deltasByBuild.get(d.build).push(d);
          }
        }
        res.setHeader('Cache-Control', 'no-store');
        res.type('application/rss+xml; charset=utf-8').send(appcastXml(releases, deltasByBuild, origin(req), platform));
      } catch (error) {
        res.status(500).type('text/plain').send(`Feed unavailable: ${error.message}`);
      }
    });

    const redirectTo = async (res, objectKey) => {
      res.setHeader('Cache-Control', 'no-store');
      res.redirect(302, await presignS3Url({ method: 'GET', objectKey, expiresSeconds: LINK_SECONDS }));
    };

    app.get('/api/app/:platform/download/:build', async (req, res) => {
      const platform = platformOf(req, res);
      if (!platform) return;
      try {
        const row = await get(
          `SELECT object_key FROM app_releases WHERE platform = ? AND build = ? AND state = 'published'`,
          [platform, String(req.params.build)],
        );
        if (!row) return refuse(res, 404, 'release_not_found', 'No such build is published here.');
        return await redirectTo(res, row.object_key);
      } catch (error) {
        return refuse(res, 500, 'download_failed', error.message);
      }
    });

    app.get('/api/app/:platform/delta/:from/:build', async (req, res) => {
      const platform = platformOf(req, res);
      if (!platform) return;
      try {
        const row = await get(
          `SELECT d.object_key FROM app_release_deltas d
             JOIN app_releases r ON r.platform = d.platform AND r.build = d.build
            WHERE d.platform = ? AND d.build = ? AND d.from_build = ? AND r.state = 'published'`,
          [platform, String(req.params.build), String(req.params.from)],
        );
        if (!row) return refuse(res, 404, 'delta_not_found', 'No such update is published here.');
        return await redirectTo(res, row.object_key);
      } catch (error) {
        return refuse(res, 500, 'download_failed', error.message);
      }
    });

    app.post('/api/app/releases/upload-url', adminOnly, async (req, res) => {
      const platform = platformOf(req, res);
      if (!platform) return;
      const build = String(req.body?.build || '');
      const fromBuild = req.body?.fromBuild == null ? null : String(req.body.fromBuild);
      if (!BUILD_PATTERN.test(build) || (fromBuild != null && !BUILD_PATTERN.test(fromBuild))) {
        return refuse(res, 400, 'build_invalid', 'A build is numbers and dots, like 1.26.12071530.');
      }
      try {
        const objectKey = objectKeyFor(platform, build, fromBuild);
        const uploadUrl = await presignS3Url({
          method: 'PUT', objectKey, contentType: 'application/octet-stream', expiresSeconds: 60 * 60,
        });
        return res.json({ success: true, objectKey, uploadUrl, contentType: 'application/octet-stream' });
      } catch (error) {
        return refuse(res, error.statusCode || 500, 'upload_url_failed', error.message);
      }
    });

    app.get('/api/app/releases', adminOnly, async (req, res) => {
      const platform = platformOf(req, res);
      if (!platform) return;
      const rows = await all('SELECT * FROM app_releases WHERE platform = ?', [platform]);
      rows.sort((a, b) => compareBuilds(b.build, a.build));
      res.json({
        success: true,
        serverApiVersion: apiVersion,
        releases: rows.map((r) => ({
          platform: r.platform, build: r.build, version: r.version, apiVersion: r.api_version,
          length: r.length, critical: Boolean(r.critical), notes: r.notes, state: r.state,
          offered: r.state === 'published' && r.api_version <= apiVersion,
          publishedAt: r.published_at, withdrawnAt: r.withdrawn_at,
        })),
      });
    });

    app.post('/api/app/releases', adminOnly, async (req, res) => {
      const platform = platformOf(req, res);
      if (!platform) return;
      const b = req.body || {};
      const build = String(b.build || '');
      const version = String(b.version || build);
      const releaseApi = Number(b.apiVersion);
      const length = Number(b.length);
      const deltas = Array.isArray(b.deltas) ? b.deltas : [];
      if (!BUILD_PATTERN.test(build)) return refuse(res, 400, 'build_invalid', 'A build is numbers and dots, like 1.26.12071530.');
      if (!Number.isInteger(releaseApi) || releaseApi < 1) return refuse(res, 400, 'api_version_invalid', 'apiVersion is the API version the build was made for.');
      if (!Number.isInteger(length) || length <= 0) return refuse(res, 400, 'length_invalid', 'length is the file size in bytes.');
      if (!SIGNATURE_PATTERN.test(String(b.edSignature || ''))) return refuse(res, 400, 'signature_invalid', 'edSignature is the EdDSA signature from sign_update.');
      if (b.objectKey !== objectKeyFor(platform, build)) return refuse(res, 400, 'object_key_invalid', 'Upload the build to the address upload-url gave.');
      for (const d of deltas) {
        if (!BUILD_PATTERN.test(String(d?.fromBuild || '')) || d.objectKey !== objectKeyFor(platform, build, String(d.fromBuild))
          || !SIGNATURE_PATTERN.test(String(d.edSignature || '')) || !(Number(d.length) > 0)) {
          return refuse(res, 400, 'delta_invalid', 'Each delta needs fromBuild, its upload address, length and edSignature.');
        }
      }
      if (releaseApi > apiVersion) {
        return refuse(res, 409, 'app_newer_than_server',
          `This build speaks API ${releaseApi}; this server speaks API ${apiVersion}. Deploy the server first.`);
      }
      try {
        const newest = (await all('SELECT build FROM app_releases WHERE platform = ?', [platform]))
          .map((r) => r.build).sort((x, y) => compareBuilds(y, x))[0];
        if (newest && compareBuilds(build, newest) <= 0) {
          return refuse(res, 409, 'build_not_newer',
            `Build ${build} is not newer than ${newest}, already published here. Macs never go back a build: publish a newer one.`);
        }
        await assertS3ObjectExists(b.objectKey);
        for (const d of deltas) await assertS3ObjectExists(d.objectKey);
        const now = clock().toISOString();
        await run(
          `INSERT INTO app_releases (platform, build, version, api_version, object_key, length, ed_signature,
             minimum_system_version, notes, critical, state, published_at, published_by)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'published', ?, ?)`,
          [platform, build, version, releaseApi, b.objectKey, length, String(b.edSignature),
            b.minimumSystemVersion ? String(b.minimumSystemVersion) : null,
            b.notes ? String(b.notes) : null, b.critical ? 1 : 0, now, req.user?.id ?? null],
        );
        for (const d of deltas) {
          await run(
            `INSERT INTO app_release_deltas (platform, build, from_build, object_key, length, ed_signature)
             VALUES (?, ?, ?, ?, ?, ?)`,
            [platform, build, String(d.fromBuild), d.objectKey, Number(d.length), String(d.edSignature)],
          );
        }
        return res.status(201).json({ success: true, release: { platform, build, version, apiVersion: releaseApi, publishedAt: now } });
      } catch (error) {
        return refuse(res, error.statusCode || 500, 'publish_failed', error.message);
      }
    });

    app.post('/api/app/releases/:platform/:build/withdraw', adminOnly, async (req, res) => {
      const platform = platformOf(req, res);
      if (!platform) return;
      const result = await run(
        `UPDATE app_releases SET state = 'withdrawn', withdrawn_at = ? WHERE platform = ? AND build = ? AND state = 'published'`,
        [clock().toISOString(), platform, String(req.params.build)],
      );
      if (!result || result.changes !== 1) return refuse(res, 404, 'release_not_found', 'No such published build.');
      return res.json({ success: true });
    });
  }

  return { ensureSchema, register, offered };
}

module.exports = { createAppReleases, appcastXml, compareBuilds, objectKeyFor, SCHEMA };
