'use strict';

// ---------------------------------------------------------------------------
// CNC Work Orders schema (Doc 19 Milestone 3).
//
// Strictly additive: existing Manufacturing databases neither lose data nor
// change their existing schema stamps.
// ---------------------------------------------------------------------------

const { ensureColumnExists } = require('../../kernel/schema-kit');

async function createSchema({ run, all }) {
  await run(`
    CREATE TABLE IF NOT EXISTS work_orders (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      wo_no TEXT UNIQUE NOT NULL,
      order_item_id INTEGER NOT NULL,
      order_no TEXT NOT NULL DEFAULT '',
      quote_id INTEGER,
      quote_line_id INTEGER,
      item_id INTEGER NOT NULL,
      item_name TEXT NOT NULL DEFAULT '',
      cad_file_key TEXT NOT NULL DEFAULT '',
      cad_file_name TEXT NOT NULL DEFAULT '',
      client_id INTEGER,
      client_name TEXT NOT NULL DEFAULT '',
      machine_id INTEGER,
      machine_name TEXT NOT NULL DEFAULT '',
      step_seq INTEGER NOT NULL DEFAULT 1,
      stage_name TEXT NOT NULL DEFAULT 'CNC Machining',
      status TEXT NOT NULL DEFAULT 'queued',
      target_qty INTEGER NOT NULL DEFAULT 1,
      completed_qty INTEGER NOT NULL DEFAULT 0,
      scrap_qty INTEGER NOT NULL DEFAULT 0,
      dispatched_qty INTEGER NOT NULL DEFAULT 0,
      priority INTEGER NOT NULL DEFAULT 0,
      scheduled_start TEXT,
      started_at TEXT,
      completed_at TEXT,
      challan_id INTEGER,
      challan_no TEXT NOT NULL DEFAULT '',
      notes TEXT NOT NULL DEFAULT '',
      program_file_key TEXT NOT NULL DEFAULT '',
      program_file_name TEXT NOT NULL DEFAULT '',
      po_number TEXT NOT NULL DEFAULT '',
      po_date TEXT,
      created_by INTEGER,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
  `);

  // The CNC program the machine runs, and the customer's purchase order: an
  // order taken in straight from a file carries them on its job (2026-12-12).
  // Added in place for a database made before them.
  for (const [column, definition] of [
    ['program_file_key', "TEXT NOT NULL DEFAULT ''"],
    ['program_file_name', "TEXT NOT NULL DEFAULT ''"],
    ['po_number', "TEXT NOT NULL DEFAULT ''"],
    ['po_date', 'TEXT'],
  ]) {
    await ensureColumnExists({ run, all }, 'work_orders', column, definition);
  }

  await run(`CREATE INDEX IF NOT EXISTS idx_work_orders_status ON work_orders (status)`);
  await run(`CREATE INDEX IF NOT EXISTS idx_work_orders_machine ON work_orders (machine_id)`);
  await run(`CREATE INDEX IF NOT EXISTS idx_work_orders_order_item ON work_orders (order_item_id)`);
  await run(`CREATE UNIQUE INDEX IF NOT EXISTS idx_work_orders_order_step ON work_orders (order_item_id, step_seq)`);

  await run(`
    CREATE TABLE IF NOT EXISTS work_order_logs (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      work_order_id INTEGER NOT NULL REFERENCES work_orders(id) ON DELETE CASCADE,
      event_type TEXT NOT NULL,
      delta_completed INTEGER NOT NULL DEFAULT 0,
      delta_scrap INTEGER NOT NULL DEFAULT 0,
      note TEXT NOT NULL DEFAULT '',
      payload_json TEXT NOT NULL DEFAULT '{}',
      actor_user_id INTEGER,
      created_at TEXT NOT NULL
    )
  `);

  await run(`CREATE INDEX IF NOT EXISTS idx_work_order_logs_wo ON work_order_logs (work_order_id)`);
}

module.exports = { createSchema };
