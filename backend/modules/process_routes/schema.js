'use strict';

// ---------------------------------------------------------------------------
// Pipelines of stages: a named, ordered list an order goes through (doc 19).
//
// A route (migration 052) belongs to one PART and is versioned. A pipeline
// belongs to nobody: it is picked when an order is taken in, and the order's
// jobs copy its stages (work_order_stages), so changing one later never
// changes an order already running. It says nothing about material going in or
// out; `pipeline_templates` is that, for the first client.
// ---------------------------------------------------------------------------

async function createSchema({ run }) {
  await run(`
    CREATE TABLE IF NOT EXISTS stage_pipelines (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL,
      is_default INTEGER NOT NULL DEFAULT 0,
      active INTEGER NOT NULL DEFAULT 1,
      created_by INTEGER,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
  `);
  // One pipeline of a name in use, and one used when none is chosen.
  await run(`
    CREATE UNIQUE INDEX IF NOT EXISTS idx_stage_pipelines_name
      ON stage_pipelines (name COLLATE NOCASE) WHERE active = 1
  `);
  await run(`
    CREATE UNIQUE INDEX IF NOT EXISTS idx_stage_pipelines_default
      ON stage_pipelines (is_default) WHERE is_default = 1
  `);
  await run(`
    CREATE TABLE IF NOT EXISTS stage_pipeline_steps (
      pipeline_id INTEGER NOT NULL REFERENCES stage_pipelines(id) ON DELETE CASCADE,
      seq INTEGER NOT NULL CHECK (seq > 0),
      stage_id INTEGER NOT NULL REFERENCES process_stages(id),
      PRIMARY KEY (pipeline_id, seq)
    )
  `);
  await run('CREATE INDEX IF NOT EXISTS idx_stage_pipeline_steps_stage ON stage_pipeline_steps (stage_id)');
}

module.exports = { createSchema };
