'use strict';

const crypto = require('crypto');

// ---------------------------------------------------------------------------
// The workspace type: what kind of factory a database serves (doc 19).
//
// Each client database carries its own workspace type and its own `dbId`. It
// is decided when that database is provisioned — via `WORKSPACE_MODE` in the
// process environment or `scripts/set-workspace-mode.js` against that .db file
// — never by a signed-in user clicking a switch inside the app.
//
// What a type means on screen (which screens, which one opens first) is the
// app's business: packages/core_erp/lib/core/workspace/workspace_profile.dart.
// This module only reads/stores which type and database identity a .db holds.
// ---------------------------------------------------------------------------

// A type added here needs its profile in the app too; an app that does not
// know a type draws the first one.
const WORKSPACE_MODES = Object.freeze(['manufacturing', 'cnc']);
const DEFAULT_WORKSPACE_MODE = 'manufacturing';
const WORKSPACE_KEY = 'workspace';
const DB_IDENTITY_KEY = 'db_identity';

function refusal(statusCode, code, message) {
  const error = new Error(message);
  error.statusCode = statusCode;
  error.code = code;
  return error;
}

function parseJson(raw) {
  try {
    return raw ? JSON.parse(raw) : {};
  } catch (_) {
    return {};
  }
}

function toDto(workspaceRow, identityRow) {
  const stored = parseJson(workspaceRow?.value_json);
  const identity = parseJson(identityRow?.value_json);
  const mode = WORKSPACE_MODES.includes(stored.mode) ? stored.mode : DEFAULT_WORKSPACE_MODE;
  const dbId = typeof identity.id === 'string' && identity.id.trim() ? identity.id.trim() : null;
  return {
    mode,
    dbId,
    // Switches a workspace sets over its type's own defaults. None can be set
    // independently yet; the field is kept so callers stay compatible.
    flags: {},
    // 0: never set explicitly, so this database is on the default type.
    version: workspaceRow ? Number(workspaceRow.version || 0) : 0,
    updatedAt: workspaceRow ? workspaceRow.updated_at : null,
  };
}

/// Ensures every database has a stable per-DB identity stored inside its own
/// SQLite file, so client caches never mix two databases hosted behind the same
/// server host or switched under one URL.
async function ensureDbIdentity({ run }, { now = () => new Date().toISOString() } = {}) {
  const generated = `db_${crypto.randomBytes(8).toString('hex')}`;
  await run(
    `INSERT OR IGNORE INTO workspace_settings (key, value_json, version, updated_by, updated_at)
     VALUES (?, ?, 1, NULL, ?)`,
    [DB_IDENTITY_KEY, JSON.stringify({ id: generated }), now()],
  );
}

/// Reads the workspace mode and database identity stored in this database.
/// A database created before this table existed answers the default type.
async function readWorkspace({ get }) {
  const [workspaceRow, identityRow] = await Promise.all([
    get('SELECT value_json, version, updated_at FROM workspace_settings WHERE key = ?', [WORKSPACE_KEY]),
    get('SELECT value_json FROM workspace_settings WHERE key = ?', [DB_IDENTITY_KEY]),
  ]);
  return toDto(workspaceRow, identityRow);
}

/// Sets the workspace type directly in the database (used by DB provisioning,
/// `WORKSPACE_MODE` on boot, and tests — not exposed as a client-editable HTTP
/// toggle).
async function setWorkspaceMode({ get, run }, input = {}, { userId = null, now = () => new Date().toISOString() } = {}) {
  const mode = String(input.mode ?? '').trim();
  if (!WORKSPACE_MODES.includes(mode)) {
    throw refusal(400, 'unknown_workspace_mode', `Workspace type must be one of: ${WORKSPACE_MODES.join(', ')}.`);
  }
  await ensureDbIdentity({ run }, { now });
  const before = await readWorkspace({ get });
  if (before.version > 0 && before.mode === mode) return { before, after: before, changed: false };
  await run(
    `INSERT INTO workspace_settings (key, value_json, version, updated_by, updated_at)
     VALUES (?, ?, 1, ?, ?)
     ON CONFLICT(key) DO UPDATE SET
       value_json = excluded.value_json,
       version = workspace_settings.version + 1,
       updated_by = excluded.updated_by,
       updated_at = excluded.updated_at`,
    [WORKSPACE_KEY, JSON.stringify({ mode }), userId, now()],
  );
  return { before, after: await readWorkspace({ get }), changed: true };
}

/// Called during DB initialization (`initDb`): ensures a per-database `dbId`
/// exists, and if `envMode` (`process.env.WORKSPACE_MODE`) is configured for
/// this process, pins that mode in the database. When `envMode` is unset, any
/// pre-existing mode (or the default for existing Manufacturing DBs) is left
/// untouched.
async function ensureWorkspace({ get, run }, { envMode = '', now = () => new Date().toISOString() } = {}) {
  await ensureDbIdentity({ run }, { now });
  const normalized = String(envMode || '').trim();
  if (!normalized) return readWorkspace({ get });
  if (!WORKSPACE_MODES.includes(normalized)) {
    throw new Error(`Invalid WORKSPACE_MODE="${normalized}". Expected one of: ${WORKSPACE_MODES.join(', ')}.`);
  }
  await setWorkspaceMode({ get, run }, { mode: normalized }, { now });
  return readWorkspace({ get });
}

module.exports = {
  DB_IDENTITY_KEY,
  DEFAULT_WORKSPACE_MODE,
  WORKSPACE_MODES,
  ensureWorkspace,
  readWorkspace,
  setWorkspaceMode,
};
