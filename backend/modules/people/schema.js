'use strict';

// ---------------------------------------------------------------------------
// The people module's tables, as initDb in server.js created them until
// 2026-11-19: the same statements, in the same order, moved here whole.
// `ensureColumnExists` adds a column an older file lacks. Tables this module
// owns that a rebuild in server.js still reshapes are not here yet.
//
//   departments
//   employees
// ---------------------------------------------------------------------------

const { ensureColumnExists: ensureColumn } = require('../../kernel/schema-kit');
const { ensureAddressColumns } = require('../../kernel/address-parts');

async function createSchema({ run, all }) {
  const ensureColumnExists = (table, column, definition) => ensureColumn({ run, all }, table, column, definition);
  await run(`
    CREATE TABLE IF NOT EXISTS departments (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL,
      description TEXT DEFAULT '',
      photo_url TEXT DEFAULT '',
      is_archived INTEGER NOT NULL DEFAULT 0,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
  `);

  await run(`
    CREATE TABLE IF NOT EXISTS employees (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      department_id INTEGER,
      name TEXT NOT NULL,
      role TEXT DEFAULT '',
      phone TEXT DEFAULT '',
      aadhar_number TEXT DEFAULT '',
      aadhar_photo_url TEXT DEFAULT '',
      pan_number TEXT DEFAULT '',
      pan_photo_url TEXT DEFAULT '',
      address TEXT DEFAULT '',
      employee_photo_url TEXT DEFAULT '',
      employment_type TEXT DEFAULT 'in-house',
      status TEXT DEFAULT 'active',
      barcode_id TEXT DEFAULT '',
      is_archived INTEGER NOT NULL DEFAULT 0,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      FOREIGN KEY (department_id) REFERENCES departments (id) ON DELETE CASCADE
    )
  `);

  // Existing databases may still have `department_id INTEGER NOT NULL`. Rebuild
  // once so employees can be created regardless of department (owner, 2026-12-04).
  const empCols = await all('PRAGMA table_info(employees)');
  const deptIdCol = empCols.find((c) => c.name === 'department_id');
  if (deptIdCol && deptIdCol.notnull === 1) {
    const colDefs = empCols.map((c) => {
      if (c.name === 'id') return 'id INTEGER PRIMARY KEY AUTOINCREMENT';
      if (c.name === 'department_id') return 'department_id INTEGER';
      const parts = [c.name, c.type || 'TEXT'];
      if (c.notnull === 1) parts.push('NOT NULL');
      if (c.dflt_value !== null && c.dflt_value !== undefined) {
        parts.push(`DEFAULT ${c.dflt_value}`);
      }
      return parts.join(' ');
    });
    const colNames = empCols.map((c) => c.name).join(', ');
    await run('PRAGMA foreign_keys = OFF');
    await run('PRAGMA legacy_alter_table = ON');
    try {
      await run('BEGIN TRANSACTION');
      await run('ALTER TABLE employees RENAME TO employees_old_migration');
      await run(`
        CREATE TABLE employees (
          ${colDefs.join(', ')},
          FOREIGN KEY (department_id) REFERENCES departments (id) ON DELETE CASCADE
        )
      `);
      await run(`INSERT INTO employees (${colNames}) SELECT ${colNames} FROM employees_old_migration`);
      await run('DROP TABLE employees_old_migration');
      await run('COMMIT');
    } catch (err) {
      await run('ROLLBACK').catch(() => {});
      throw err;
    } finally {
      await run('PRAGMA legacy_alter_table = OFF').catch(() => {});
      await run('PRAGMA foreign_keys = ON');
    }
  }

  // Columns an older file may lack (moved from initDb 2026-11-19).
  try {
    await run(`ALTER TABLE employees ADD COLUMN aadhar_number TEXT DEFAULT ''`);
    await run(`ALTER TABLE employees ADD COLUMN aadhar_photo_url TEXT DEFAULT ''`);
    await run(`ALTER TABLE employees ADD COLUMN pan_number TEXT DEFAULT ''`);
    await run(`ALTER TABLE employees ADD COLUMN pan_photo_url TEXT DEFAULT ''`);
    await run(`ALTER TABLE employees ADD COLUMN address TEXT DEFAULT ''`);
    await run(`ALTER TABLE employees ADD COLUMN employee_photo_url TEXT DEFAULT ''`);
  } catch (e) {
    // Columns might already exist
  }

  // The address in the parts a form asks for (owner, 2026-12-01); `address`
  // stays, written from them as one line (kernel/address-parts.js).
  await ensureAddressColumns({ run, all }, 'employees');

  // Owner, 2026-12-02: bank account for transfers, PF (UAN) and ESIC
  // numbers, the joining date, and for a freelancer a temporary address
  // beside the permanent one (`address` is the permanent one).
  // The leaving date sits beside the joining date (owner, 2026-12-07).
  for (const column of [
    'joining_date', 'leaving_date', 'uan_number', 'esic_number',
    'bank_account_holder', 'bank_name', 'bank_account_number', 'bank_ifsc', 'bank_branch',
    'temp_address',
  ]) {
    await ensureColumnExists('employees', column, "TEXT NOT NULL DEFAULT ''");
  }
  await ensureAddressColumns({ run, all }, 'employees', TEMP_ADDRESS);
}

/// Where a freelancer's temporary address keeps its parts.
const TEMP_ADDRESS = { prefix: 'temp_address_', lineColumn: 'temp_address' };

module.exports = { createSchema, TEMP_ADDRESS };
