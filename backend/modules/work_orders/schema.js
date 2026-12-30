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
      pipeline_version_id INTEGER,
      pipeline_version INTEGER,
      pipeline_lots INTEGER NOT NULL DEFAULT 0,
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
    // The published version of it the order was taken on (doc 21 P3): a
    // version published later does not change what the job goes through.
    ['pipeline_version_id', 'INTEGER'],
    ['pipeline_version', 'INTEGER'],
    // 1 when that version splits or decides on the floor: the job's pieces
    // are kept as lots at each node (work_order_moves), not one stage at a
    // time (doc 21 P4).
    ['pipeline_lots', 'INTEGER NOT NULL DEFAULT 0'],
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
      node_key TEXT NOT NULL DEFAULT '',
      pass INTEGER NOT NULL DEFAULT 0 CHECK (pass >= 0),
      UNIQUE (work_order_id, machine_id, node_key, pass)
    )
  `);
  // The node of the job's pipeline the pieces were handed out at (doc 21 P4:
  // "hand out per stage"); '' for a job whose pieces go one stage at a time.
  // A table made on this branch before the column keyed a machine once per
  // job: it is made again with the wider key, rows kept. It never left a
  // developer's machine (the module is not on main), so nothing else has one.
  await ensureColumnExists({ run, all }, 'work_order_machines', 'node_key', "TEXT NOT NULL DEFAULT ''");
  const keyed = await all(`SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'work_order_machines'`);
  // The rework pass the pieces are on (doc 22 S2): a machine can hold pieces
  // of the same stage on their first go and on a rework at once.
  if (!/UNIQUE\s*\(\s*work_order_id\s*,\s*machine_id\s*,\s*node_key\s*,\s*pass\s*\)/i.test(keyed[0]?.sql || '')) {
    await run('ALTER TABLE work_order_machines RENAME TO work_order_machines_narrow');
    await run(`
      CREATE TABLE work_order_machines (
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
        node_key TEXT NOT NULL DEFAULT '',
        pass INTEGER NOT NULL DEFAULT 0 CHECK (pass >= 0),
        UNIQUE (work_order_id, machine_id, node_key, pass)
      )
    `);
    await run(`
      INSERT INTO work_order_machines
        (id, work_order_id, machine_id, machine_name, quantity_pcs, completed_qty, scrap_qty, status,
         started_at, completed_at, created_by, created_at, updated_at, node_key)
      SELECT id, work_order_id, machine_id, machine_name, quantity_pcs, completed_qty, scrap_qty, status,
             started_at, completed_at, created_by, created_at, updated_at, node_key
        FROM work_order_machines_narrow
    `);
    await run('DROP TABLE work_order_machines_narrow');
  }
  await run(`CREATE INDEX IF NOT EXISTS idx_work_order_machines_machine ON work_order_machines (machine_id)`);

  // Where a job's pieces are on a pipeline that splits or decides on the
  // floor (doc 21 P4), as moves that are only ever added: pieces at a node
  // are what came in less what went out. from_key NULL = came in at the
  // Start; to_key NULL = scrapped. A move is taken back by one the other way
  // round that names it (cancels_id), never edited or deleted (§4 E1). Every
  // move of one action (the ways of one split) shares action_id, the id of
  // its first move. occurred_at is floor time, recorded_at when the server
  // heard of it (§4 E2).
  await run(`
    CREATE TABLE IF NOT EXISTS work_order_moves (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      work_order_id INTEGER NOT NULL REFERENCES work_orders(id) ON DELETE CASCADE,
      version_id INTEGER,
      from_key TEXT,
      to_key TEXT,
      quantity_pcs INTEGER NOT NULL CHECK (quantity_pcs > 0),
      kind TEXT NOT NULL CHECK (kind IN ('entered', 'finished', 'split', 'decided', 'scrapped')),
      machine_id INTEGER,
      action_id INTEGER,
      cancels_id INTEGER REFERENCES work_order_moves(id),
      actor_id INTEGER,
      occurred_at TEXT NOT NULL,
      recorded_at TEXT NOT NULL,
      way_key TEXT,
      from_pass INTEGER NOT NULL DEFAULT 0 CHECK (from_pass >= 0),
      to_pass INTEGER NOT NULL DEFAULT 0 CHECK (to_pass >= 0),
      CHECK (from_key IS NOT NULL OR to_key IS NOT NULL)
    )
  `);
  // The way a split or a floor decision sent the pieces: the node its line
  // goes to (doc 21 P5). Two ways can bring pieces to rest at the same next
  // stage, so where they came to rest does not say which way they went.
  await ensureColumnExists({ run, all }, 'work_order_moves', 'way_key', 'TEXT');
  // How many times the pieces had been sent back when they left, and when
  // they arrived (doc 22 S2): a move down a way back arrives one more. The
  // same stage's pieces on their first go and on a rework are kept apart.
  for (const column of ['from_pass', 'to_pass']) {
    await ensureColumnExists({ run, all }, 'work_order_moves', column, `INTEGER NOT NULL DEFAULT 0 CHECK (${column} >= 0)`);
  }
  await run(`CREATE INDEX IF NOT EXISTS idx_work_order_moves_wo ON work_order_moves (work_order_id, id)`);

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
      group_name TEXT NOT NULL DEFAULT '',
      node_key TEXT NOT NULL DEFAULT '',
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
    // The main node this stage is the option of, by its name; '' for a stage
    // of its own (owner, 2026-12-18: the nodes under a main node, one of
    // which an order goes through).
    ['group_name', "TEXT NOT NULL DEFAULT ''"],
    // The node of the pipeline's version this stage is (doc 21 P3), so the
    // order can be drawn on that version; '' for a job taken before.
    ['node_key', "TEXT NOT NULL DEFAULT ''"],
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

  // Reports on a stage (owner, 2026-12-23; reports.js): still working or
  // done, pieces and weight side by side, a note and a photo, from the
  // manager's phone or the owner's desktop. Rows are only added.
  await run(`
    CREATE TABLE IF NOT EXISTS work_order_node_reports (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      work_order_id INTEGER NOT NULL REFERENCES work_orders(id) ON DELETE CASCADE,
      node_key TEXT NOT NULL,
      pass INTEGER NOT NULL DEFAULT 0,
      state TEXT NOT NULL CHECK (state IN ('working', 'done')),
      pieces INTEGER NOT NULL CHECK (pieces >= 0),
      weight_mg INTEGER CHECK (weight_mg IS NULL OR weight_mg >= 0),
      note TEXT NOT NULL DEFAULT '',
      photo_key TEXT NOT NULL DEFAULT '',
      source TEXT NOT NULL CHECK (source IN ('desktop', 'phone')),
      request_key TEXT UNIQUE,
      created_by INTEGER,
      occurred_at TEXT NOT NULL,
      recorded_at TEXT NOT NULL
    )
  `);
  await run(`CREATE INDEX IF NOT EXISTS idx_work_order_node_reports_wo ON work_order_node_reports (work_order_id, node_key)`);

  // A report's photos, in the order they were taken (owner, 2026-12-28:
  // camera first, as many as the report needs). photo_key on the report is
  // the first of them. Rows are only added.
  await run(`
    CREATE TABLE IF NOT EXISTS work_order_node_report_photos (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      report_id INTEGER NOT NULL REFERENCES work_order_node_reports(id) ON DELETE CASCADE,
      seq INTEGER NOT NULL,
      photo_key TEXT NOT NULL,
      UNIQUE (report_id, seq)
    )
  `);

  // The owner's notes on a stage (owner, 2026-12-26; notes.js): text only,
  // never pieces or weight. Rows are only added.
  await run(`
    CREATE TABLE IF NOT EXISTS work_order_node_notes (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      work_order_id INTEGER NOT NULL REFERENCES work_orders(id) ON DELETE CASCADE,
      node_key TEXT NOT NULL,
      pass INTEGER NOT NULL DEFAULT 0,
      text TEXT NOT NULL,
      request_key TEXT UNIQUE,
      created_by INTEGER,
      occurred_at TEXT NOT NULL,
      recorded_at TEXT NOT NULL
    )
  `);
  await run(`CREATE INDEX IF NOT EXISTS idx_work_order_node_notes_wo ON work_order_node_notes (work_order_id, node_key)`);

  // Pieces the manager took at a stage of a job kept as lots (owner,
  // 2026-12-28): pieces done at the stage before wait before it until taken;
  // what is not taken keeps waiting. Done there takes what it needs. Rows
  // are only added.
  await run(`
    CREATE TABLE IF NOT EXISTS work_order_takes (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      work_order_id INTEGER NOT NULL REFERENCES work_orders(id) ON DELETE CASCADE,
      node_key TEXT NOT NULL,
      pass INTEGER NOT NULL DEFAULT 0 CHECK (pass >= 0),
      pieces INTEGER NOT NULL CHECK (pieces > 0),
      request_key TEXT UNIQUE,
      created_by INTEGER,
      occurred_at TEXT NOT NULL,
      recorded_at TEXT NOT NULL
    )
  `);
  await run(`CREATE INDEX IF NOT EXISTS idx_work_order_takes_wo ON work_order_takes (work_order_id, node_key)`);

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

  // The owner told that pieces have waited too long at a step (doc 22 S3):
  // 'soon' when a quarter of the step's notify time is left, 'late' when it
  // is over. One of each for every time pieces arrive at the step (a rework
  // pass arrives again), kept once raised: cleared when the pieces leave,
  // dismissed when a super admin has seen it. What it said is kept as it was
  // said.
  await run(`
    CREATE TABLE IF NOT EXISTS pipeline_alerts (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      work_order_id INTEGER NOT NULL REFERENCES work_orders(id) ON DELETE CASCADE,
      node_key TEXT NOT NULL,
      pass INTEGER NOT NULL DEFAULT 0 CHECK (pass >= 0),
      kind TEXT NOT NULL CHECK (kind IN ('soon', 'late', 'done')),
      waiting_since TEXT NOT NULL,
      due_at TEXT NOT NULL,
      raised_at TEXT NOT NULL,
      pieces INTEGER NOT NULL DEFAULT 0 CHECK (pieces >= 0),
      step_name TEXT NOT NULL DEFAULT '',
      machine_names TEXT NOT NULL DEFAULT '',
      next_steps TEXT NOT NULL DEFAULT '',
      message TEXT NOT NULL,
      cleared_at TEXT,
      dismissed_at TEXT,
      dismissed_by INTEGER,
      UNIQUE (work_order_id, node_key, pass, kind, waiting_since)
    )
  `);
  // 'done' (doc 22, "Version 1": the owner is told when a node is done)
  // came after the table: one made before is made again, rows kept. Like
  // work_order_machines above, it never left a developer's machine.
  const alertsSql = await all(`SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'pipeline_alerts'`);
  if (!/'done'/.test(alertsSql[0]?.sql || '')) {
    await run('DROP INDEX IF EXISTS idx_pipeline_alerts_open');
    await run('ALTER TABLE pipeline_alerts RENAME TO pipeline_alerts_before_done');
    await run(`
      CREATE TABLE pipeline_alerts (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        work_order_id INTEGER NOT NULL REFERENCES work_orders(id) ON DELETE CASCADE,
        node_key TEXT NOT NULL,
        pass INTEGER NOT NULL DEFAULT 0 CHECK (pass >= 0),
        kind TEXT NOT NULL CHECK (kind IN ('soon', 'late', 'done')),
        waiting_since TEXT NOT NULL,
        due_at TEXT NOT NULL,
        raised_at TEXT NOT NULL,
        pieces INTEGER NOT NULL DEFAULT 0 CHECK (pieces >= 0),
        step_name TEXT NOT NULL DEFAULT '',
        machine_names TEXT NOT NULL DEFAULT '',
        next_steps TEXT NOT NULL DEFAULT '',
        message TEXT NOT NULL,
        cleared_at TEXT,
        dismissed_at TEXT,
        dismissed_by INTEGER,
        UNIQUE (work_order_id, node_key, pass, kind, waiting_since)
      )
    `);
    await run('INSERT INTO pipeline_alerts SELECT * FROM pipeline_alerts_before_done');
    await run('DROP TABLE pipeline_alerts_before_done');
  }
  await run(`CREATE INDEX IF NOT EXISTS idx_pipeline_alerts_open ON pipeline_alerts (cleared_at, dismissed_at)`);

  // A phone that reads the alerts in the background (doc 22 S4). A sign-in
  // lasts 12 hours and a new phone sign-in ends the last, so the phone keeps
  // its own key instead: it can read the open alerts and nothing else. Only
  // its hash is kept. A new key for the same person ends the old one.
  await run(`
    CREATE TABLE IF NOT EXISTS pipeline_alert_devices (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      user_id INTEGER NOT NULL,
      key_hash TEXT NOT NULL UNIQUE,
      label TEXT NOT NULL DEFAULT '',
      created_at TEXT NOT NULL,
      last_used_at TEXT,
      revoked_at TEXT
    )
  `);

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
