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
  // What a stage of a pipeline is done with (owner, 2026-12-17: "the user
  // will create it themselves. Under stages, we need a new addition button"):
  // a machine, a bench, or anything else said in words. A machine or a bench is
  // the one in its list (ref_id), called what it was when the pipeline was
  // saved; anything else is only its name. In the order they were added.
  await run(`
    CREATE TABLE IF NOT EXISTS stage_pipeline_uses (
      pipeline_id INTEGER NOT NULL REFERENCES stage_pipelines(id) ON DELETE CASCADE,
      seq INTEGER NOT NULL CHECK (seq > 0),
      position INTEGER NOT NULL CHECK (position > 0),
      kind TEXT NOT NULL CHECK (kind IN ('machine', 'bench', 'other')),
      ref_id INTEGER,
      name TEXT NOT NULL,
      PRIMARY KEY (pipeline_id, seq, position),
      CHECK ((kind = 'other') = (ref_id IS NULL))
    )
  `);
}

module.exports = { createSchema };
