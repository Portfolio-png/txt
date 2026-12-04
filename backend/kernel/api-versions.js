'use strict';

// Which shape of request a client speaks, and turning an old shape into the
// current one before a handler sees it.
//
// WHY. A write made offline waits in the app's outbox (core_erp
// lib/core/sync/outbox.dart) — for minutes, or for weeks on a phone left in a
// drawer. Meanwhile the server is updated, and a field a request carries may
// have been renamed. The queued write is the only copy of that work, so it can
// be neither thrown away nor sent as it is to a server that reads it wrongly.
// Each request says which API version it was written for
// (`X-Paper-Api-Version`; an outbox entry keeps the version it was recorded
// at), and the server converts it here.
//
//   header absent        version 1 — every build before the header existed
//                        spoke version 1. A script or test sending a NEWER
//                        shape must say so in the header.
//   version > current    409 api_version_ahead — this server is older than
//                        the app (a release not deployed yet, or rolled
//                        back). The outbox keeps the write and tries again
//                        later; nothing is applied in a shape not understood.
//   version < oldest     409 api_version_too_old — the conversion from that
//                        version was removed. The outbox shows it to a person
//                        to check and save again; never guessed at.
//   otherwise            the body is converted step by step (v→v+1→…→current)
//                        by the UPCASTERS that match its method and path.
//
// THE ORDER IN THE MIDDLEWARE CHAIN (server.js) matters, both ways:
//   gate    BEFORE idempotency: idempotency keeps every 4xx answer for the
//           key, so a "server too old" refusal kept there would be replayed
//           to the same write after the server WAS updated.
//   upcast  AFTER idempotency: the key's fingerprint is taken of the body as
//           sent. Converted first, the same queued write sent once before and
//           once after an update would differ, and be refused as a reused key.
//
// CHANGING A REQUEST'S SHAPE (the rule; Docs/architecture/14-offline-data-and-versions.md):
//   1. Prefer adding: a new optional field needs no version and no upcaster.
//   2. A rename or a changed meaning bumps API_VERSION and adds an upcaster
//      { from: old, method, path, up(body) } in kernel/api-upcasters.js.
//   3. Deploy the server BEFORE the app that sends the new version.
//   4. An upcaster is removed only when `GET /api/system/api-versions` shows
//      no one has sent its version for long enough; then OLDEST_CONVERTIBLE
//      moves up past it.

const HEADER = 'x-paper-api-version';

/// The API contract's version. Bumped when a request or answer changes shape
/// in a way a client built before it would get wrong.
const API_VERSION = 1;

/// The oldest version whose requests are still converted.
const OLDEST_CONVERTIBLE = 1;

/// A request with no header was written by a build before the header.
const ABSENT_VERSION = 1;

const MUTATIONS = new Set(['POST', 'PUT', 'PATCH', 'DELETE']);

const SEEN_SCHEMA = `
  CREATE TABLE IF NOT EXISTS api_versions_seen (
    version INTEGER NOT NULL,
    user_id INTEGER NOT NULL,
    last_seen_at TEXT NOT NULL,
    PRIMARY KEY (version, user_id)
  )
`;

/// One "seen" write per user and version per this long — the table answers
/// "is anyone still on version N", not "how often".
const SEEN_EVERY_MS = 10 * 60 * 1000;

/// `/api/challans/:id/issue` → a matcher for the request's path.
function compilePath(pattern) {
  const parts = String(pattern).replace(/\/+$/, '').split('/').map((segment) => {
    if (segment.startsWith(':')) return '[^/]+';
    if (segment === '*') return '.*';
    return segment.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  });
  return new RegExp(`^${parts.join('/')}/?$`);
}

/// A converter list checked once, so a mistake fails the boot, not a request.
function checkUpcasters(upcasters, { currentVersion, oldestConvertible }) {
  return upcasters.map((u, i) => {
    const where = `api upcaster #${i} (${u?.method} ${u?.path})`;
    if (!u || typeof u.up !== 'function') throw new Error(`${where}: needs an up(body) function`);
    if (!Number.isInteger(u.from)) throw new Error(`${where}: needs an integer from`);
    if (u.from < oldestConvertible || u.from >= currentVersion) {
      throw new Error(`${where}: from ${u.from} is outside ${oldestConvertible}..${currentVersion - 1}`);
    }
    const method = String(u.method || '').toUpperCase();
    if (!MUTATIONS.has(method)) throw new Error(`${where}: method must be POST, PUT, PATCH or DELETE`);
    if (!String(u.path || '').startsWith('/api/')) throw new Error(`${where}: path must start with /api/`);
    return { ...u, method, match: compilePath(u.path) };
  });
}

function parseVersion(raw) {
  if (raw == null || String(raw).trim() === '') return ABSENT_VERSION;
  const text = String(raw).trim();
  if (!/^\d{1,6}$/.test(text)) return null;
  return Number(text);
}

function createApiVersions({
  run,
  all,
  currentVersion = API_VERSION,
  oldestConvertible = OLDEST_CONVERTIBLE,
  upcasters = require('./api-upcasters'),
  clock = () => Date.now(),
} = {}) {
  const converters = checkUpcasters(upcasters, { currentVersion, oldestConvertible });
  const lastSeen = new Map();

  async function ensureSchema() {
    if (run) await run(SEEN_SCHEMA);
  }

  /// Remembered so an upcaster is removed only once no one still sends its
  /// version. Never in a request's way: a failure is logged and forgotten.
  function noteSeen(version, userId) {
    if (!run || !userId) return;
    const key = `${version}:${userId}`;
    const now = clock();
    const before = lastSeen.get(key);
    if (before != null && now - before < SEEN_EVERY_MS) return;
    lastSeen.set(key, now);
    const at = new Date(now).toISOString();
    const upsert = () => run(
      `INSERT INTO api_versions_seen (version, user_id, last_seen_at) VALUES (?, ?, ?)
       ON CONFLICT(version, user_id) DO UPDATE SET last_seen_at = excluded.last_seen_at`,
      [version, userId, at],
    );
    upsert()
      // A factory reset drops every table; make it again and try once more.
      .catch((error) => (/no such table/i.test(error.message) ? ensureSchema().then(upsert) : Promise.reject(error)))
      .catch((error) => console.error('[ApiVersions] could not note a version:', error.message));
  }

  function refuse(res, status, code, error, extra = {}) {
    res.status(status).json({ success: false, code, error, ...extra });
  }

  /// Reads the version; refuses a write this server cannot read. Before
  /// idempotency — see the header.
  function gate(req, res, next) {
    res.setHeader('X-Paper-Api-Version', String(currentVersion));
    const version = parseVersion(req.get(HEADER));
    if (version == null) {
      return refuse(res, 400, 'api_version_invalid', 'X-Paper-Api-Version must be a whole number.');
    }
    req.clientApiVersion = version;
    noteSeen(version, req.user?.id);
    if (!MUTATIONS.has(req.method)) return next();
    if (version > currentVersion) {
      return refuse(res, 409, 'api_version_ahead',
        `This app is newer than the server (app API ${version}, server API ${currentVersion}). ` +
        'The change is kept and sent once the server is updated.',
        { clientApiVersion: version, serverApiVersion: currentVersion });
    }
    if (version < oldestConvertible) {
      return refuse(res, 409, 'api_version_too_old',
        `This was saved by an older app (API ${version}); the server reads API ${oldestConvertible} and newer. ` +
        'Open it, check it and save it again.',
        { clientApiVersion: version, oldestConvertible });
    }
    return next();
  }

  /// The body in the current shape, one version step at a time.
  function convert(method, path, body, fromVersion) {
    let out = body;
    const applied = [];
    for (let step = fromVersion; step < currentVersion; step += 1) {
      for (const u of converters) {
        if (u.from !== step || u.method !== method || !u.match.test(path)) continue;
        out = u.up(out);
        applied.push(`${u.from}->${u.from + 1} ${u.method} ${u.path}`);
      }
    }
    return { body: out, applied };
  }

  /// Converts an old shape. After idempotency — see the header.
  function upcast(req, res, next) {
    const version = req.clientApiVersion ?? parseVersion(req.get(HEADER));
    if (!MUTATIONS.has(req.method) || version == null || version >= currentVersion) return next();
    const path = String(req.originalUrl || req.url).split('?')[0];
    try {
      const { body, applied } = convert(req.method, path, req.body, version);
      req.body = body;
      if (applied.length) res.setHeader('X-Paper-Api-Converted', applied.join('; '));
      return next();
    } catch (error) {
      return refuse(res, 400, 'api_version_conversion_failed',
        `This was saved by an older app (API ${version}) and could not be read in the current shape: ${error.message}`);
    }
  }

  /// For `GET /api/system/api-versions`: who still sends which version.
  async function seen() {
    if (!all) return [];
    try {
      const rows = await all(
        `SELECT version, COUNT(*) AS users, MAX(last_seen_at) AS last_seen_at
           FROM api_versions_seen GROUP BY version ORDER BY version`,
      );
      return rows.map((r) => ({ version: Number(r.version), users: Number(r.users), lastSeenAt: r.last_seen_at }));
    } catch (_) {
      return [];
    }
  }

  function describe() {
    return {
      apiVersion: currentVersion,
      oldestConvertible,
      absentHeaderMeans: ABSENT_VERSION,
      upcasters: converters.map((u) => ({
        from: u.from, to: u.from + 1, method: u.method, path: u.path, note: u.note || null,
      })),
    };
  }

  return { ensureSchema, gate, upcast, convert, seen, describe, currentVersion, oldestConvertible };
}

module.exports = {
  createApiVersions,
  checkUpcasters,
  compilePath,
  parseVersion,
  API_VERSION,
  OLDEST_CONVERTIBLE,
  ABSENT_VERSION,
  HEADER,
  SEEN_SCHEMA,
};
