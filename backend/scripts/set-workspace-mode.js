#!/usr/bin/env node
'use strict';

// Reads or sets the workspace type stored directly inside a client SQLite
// database file (manufacturing | cnc). Operator provisioning tool only — no
// in-app UI can flip a client's database between workspace types.
//
// Usage:
//   node backend/scripts/set-workspace-mode.js --db /path/to/paper.db
//   node backend/scripts/set-workspace-mode.js --db /path/to/paper.db --mode cnc

const path = require('path');
const sqlite3 = require('sqlite3').verbose();
const { ensureWorkspace, readWorkspace, setWorkspaceMode, WORKSPACE_MODES } = require('../modules/settings/workspace');

function argValue(flag) {
  const idx = process.argv.indexOf(flag);
  return idx >= 0 && idx + 1 < process.argv.length ? process.argv[idx + 1] : '';
}

async function main() {
  const dbArg = argValue('--db') || process.env.DB_PATH || path.join(__dirname, '..', 'paper.db');
  const modeArg = argValue('--mode');
  const dbPath = path.resolve(dbArg);

  const db = await new Promise((resolve, reject) => {
    const conn = new sqlite3.Database(dbPath, (err) => (err ? reject(err) : resolve(conn)));
  });

  const run = (sql, params = []) => new Promise((resolve, reject) => {
    db.run(sql, params, function onRun(err) {
      if (err) reject(err);
      else resolve({ lastID: this.lastID, changes: this.changes });
    });
  });
  const get = (sql, params = []) => new Promise((resolve, reject) => {
    db.get(sql, params, (err, row) => (err ? reject(err) : resolve(row)));
  });

  try {
    await run(`
      CREATE TABLE IF NOT EXISTS workspace_settings (
        key TEXT PRIMARY KEY,
        value_json TEXT NOT NULL,
        version INTEGER NOT NULL DEFAULT 1,
        updated_by INTEGER,
        updated_at TEXT NOT NULL
      )
    `);
    await ensureWorkspace({ get, run });
    if (modeArg) {
      if (!WORKSPACE_MODES.includes(modeArg)) {
        throw new Error(`Invalid --mode "${modeArg}". Expected one of: ${WORKSPACE_MODES.join(', ')}.`);
      }
      await setWorkspaceMode({ get, run }, { mode: modeArg });
    }
    const workspace = await readWorkspace({ get });
    console.log(JSON.stringify({ dbPath, workspace }, null, 2));
  } finally {
    await new Promise((resolve) => db.close(resolve));
  }
}

main().catch((err) => {
  console.error(err.message || err);
  process.exit(1);
});
