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
      pipeline_id INTEGER,
      pipeline_name TEXT NOT NULL DEFAULT '',
      pipeline_started_at TEXT,
      pipeline_completed_at TEXT,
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
    // The pipeline the job goes through: which, and when it began and ended.
    // They follow work_order_stages (below) and are what the order book reads.
    ['pipeline_id', 'INTEGER'],
    ['pipeline_name', "TEXT NOT NULL DEFAULT ''"],
    ['pipeline_started_at', 'TEXT'],
    ['pipeline_completed_at', 'TEXT'],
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

  // The pieces of a job each machine holds (owner, 2026-12-13: "assign order
  // with custom pcs to machines in shop floor"). One row per job and machine.
  // work_orders.machine_id / machine_name follow these rows (the one machine,
  // or every name when there are several) and are never set on their own.
  await run(`
    CREATE TABLE IF NOT EXISTS work_order_machines (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      work_order_id INTEGER NOT NULL REFERENCES work_orders(id) ON DELETE CASCADE,
      machine_id INTEGER NOT NULL,
      machine_name TEXT NOT NULL DEFAULT '',
      quantity_pcs INTEGER NOT NULL CHECK (quantity_pcs >= 0),
      completed_qty INTEGER NOT NULL DEFAULT 0,
      scrap_qty INTEGER NOT NULL DEFAULT 0,
      status TEXT NOT NULL DEFAULT 'queued',
      started_at TEXT,
      completed_at TEXT,
      created_by INTEGER,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      UNIQUE (work_order_id, machine_id)
    )
  `);
  await run(`CREATE INDEX IF NOT EXISTS idx_work_order_machines_machine ON work_order_machines (machine_id)`);

  // The job's own copy of its pipeline's stages (see pipeline.js), named as
  // they were when the order was taken. One this order does not need stays in
  // its place as `skipped`, so it can be put back and is known to be left out.
  await run(`
    CREATE TABLE IF NOT EXISTS work_order_stages (
      work_order_id INTEGER NOT NULL REFERENCES work_orders(id) ON DELETE CASCADE,
      seq INTEGER NOT NULL CHECK (seq > 0),
      stage_id INTEGER NOT NULL,
      stage_code TEXT NOT NULL DEFAULT '',
      stage_name TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'waiting' CHECK (status IN ('waiting', 'in_progress', 'done', 'skipped')),
      started_at TEXT,
      completed_at TEXT,
      machine_id INTEGER,
      machine_name TEXT NOT NULL DEFAULT '',
      bench_id INTEGER,
      bench_name TEXT NOT NULL DEFAULT '',
      material_from TEXT NOT NULL DEFAULT '' CHECK (material_from IN ('', 'self', 'client')),
      PRIMARY KEY (work_order_id, seq)
    )
  `);
  // Where a stage is done, said as the order is taken (owner, 2026-12-15:
  // "first … assign a machine … second is assigning a bench"). Which machine
  // holds which pieces is work_order_machines' alone. The stage the material
  // comes in at says instead who brings it: the shop, or the client.
  for (const [column, definition] of [
    ['machine_id', 'INTEGER'],
    ['machine_name', "TEXT NOT NULL DEFAULT ''"],
    ['bench_id', 'INTEGER'],
    ['bench_name', "TEXT NOT NULL DEFAULT ''"],
    ['material_from', "TEXT NOT NULL DEFAULT '' CHECK (material_from IN ('', 'self', 'client'))"],
  ]) {
    await ensureColumnExists({ run, all }, 'work_order_stages', column, definition);
  }
  await run(`
    CREATE TABLE IF NOT EXISTS work_benches (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL COLLATE NOCASE UNIQUE,
      retired_at TEXT,
      created_at TEXT NOT NULL
    )
  `);

  // The metal a job left behind, by weight: chips and offcuts, sold on (owner,
  // 2026-12-14: "every machine will have their scrap and every order will have
  // their scrap … the nodes will make their scrap"). Not scrap_qty, which
  // counts pieces that came out bad. Rows are only added: one entered wrongly
  // is taken back by a row of the opposite weight that names it, so a plain
  // sum is always what is really there. occurred_at is when it was weighed,
  // recorded_at when the server heard of it.
  await run(`
    CREATE TABLE IF NOT EXISTS work_order_scrap (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      work_order_id INTEGER NOT NULL REFERENCES work_orders(id) ON DELETE CASCADE,
      stage_id INTEGER,
      stage_name TEXT NOT NULL DEFAULT '',
      machine_id INTEGER,
      machine_name TEXT NOT NULL DEFAULT '',
      weight_mg INTEGER NOT NULL,
      cancels_id INTEGER UNIQUE REFERENCES work_order_scrap(id),
      created_by INTEGER,
      occurred_at TEXT NOT NULL,
      recorded_at TEXT NOT NULL,
      CHECK ((cancels_id IS NULL AND weight_mg > 0) OR (cancels_id IS NOT NULL AND weight_mg < 0))
    )
  `);
  await run(`CREATE INDEX IF NOT EXISTS idx_work_order_scrap_wo ON work_order_scrap (work_order_id)`);

  // The customer's files on an order, and the sections they are kept in (see
  // files.js). A section is only ever retired, so a file always has its name.
  await run(`
    CREATE TABLE IF NOT EXISTS order_file_sections (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL COLLATE NOCASE UNIQUE,
      position INTEGER NOT NULL DEFAULT 0,
      retired_at TEXT,
      created_at TEXT NOT NULL
    )
  `);
  await run(`
    CREATE TABLE IF NOT EXISTS order_files (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      order_no TEXT NOT NULL,
      section_id INTEGER NOT NULL REFERENCES order_file_sections(id),
      file_key TEXT NOT NULL,
      file_name TEXT NOT NULL,
      size_bytes INTEGER NOT NULL DEFAULT 0 CHECK (size_bytes >= 0),
      created_by INTEGER,
      created_at TEXT NOT NULL
    )
  `);
  await run(`CREATE INDEX IF NOT EXISTS idx_order_files_order ON order_files (order_no)`);

  // A job placed on a machine before its table existed holds all its pieces
  // there. A job that has any row is left alone.
  await run(`
    INSERT INTO work_order_machines (
      work_order_id, machine_id, machine_name, quantity_pcs, completed_qty, scrap_qty,
      status, started_at, completed_at, created_by, created_at, updated_at
    )
    SELECT w.id, w.machine_id, w.machine_name, MAX(w.target_qty, w.completed_qty), w.completed_qty, w.scrap_qty,
           CASE WHEN w.status IN ('in_progress', 'paused', 'done') THEN w.status
                WHEN w.status = 'dispatched' THEN 'done'
                ELSE 'queued' END,
           w.started_at, w.completed_at, w.created_by, w.created_at, w.updated_at
      FROM work_orders w
     WHERE w.machine_id IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM work_order_machines m WHERE m.work_order_id = w.id)
  `);
}

module.exports = { createSchema };
