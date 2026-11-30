'use strict';

// Adds the demo data (clients, materials, items, orders, production runs) to
// a database WITHOUT clearing it: every step only adds what is missing, so
// records already there are kept. For looking at the factory map with
// something on it.
//
//   node scripts/seed-demo-additive.js            the default database
//   DB_PATH=/path/to/paper.db node scripts/…      another one
//
// Stop the server first: it and this script would both be writing. A copy of
// the database is made beside it (backups/) before anything is added, and its
// path is printed — putting that file back undoes the seed.

const fs = require('node:fs');
const path = require('node:path');

async function main() {
  const backend = require('../server.js');
  await backend.initDb();
  const dbFile = (await backend.get('PRAGMA database_list')).file;

  const count = async (table) => (await backend.get(`SELECT COUNT(*) AS n FROM ${table}`)).n;
  const tables = ['clients', 'groups', 'items', 'materials', 'order_items', 'pipeline_templates', 'pipeline_runs', 'production_runs'];
  const before = {};
  for (const table of tables) before[table] = await count(table);

  const backupDir = path.join(path.dirname(dbFile), 'backups');
  fs.mkdirSync(backupDir, { recursive: true });
  const stamp = new Date().toISOString().replace(/[:.]/g, '-');
  const backupFile = path.join(backupDir, `before-demo-seed-${stamp}.db`);
  await backend.run(`VACUUM INTO '${backupFile.replace(/'/g, "''")}'`);
  console.log(`[seed] copy of the database before seeding: ${backupFile}`);

  await backend.reseedDemoData('default');

  console.log('[seed] rows, before -> after');
  for (const table of tables) {
    console.log(`  ${table.padEnd(20)} ${String(before[table]).padStart(4)} -> ${await count(table)}`);
  }
}

main().then(
  () => process.exit(0),
  (error) => {
    console.error('[seed] failed:', error);
    process.exit(1);
  },
);
