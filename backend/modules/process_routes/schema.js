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

const { ensureColumnExists } = require('../../kernel/schema-kit');
const { withSavepoint } = require('../../kernel/db-kit');
const { listToGraph, writeGraph } = require('./graphs');

async function createSchema({ run, all }) {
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
      parent_seq INTEGER,
      PRIMARY KEY (pipeline_id, seq)
    )
  `);
  // A main node and the nodes under it (owner, 2026-12-18: "the main node can
  // act as a placeholder, and we can attach 2 to 3 more nodes below it"): a
  // step under another names it by its seq. The nodes under a main node are
  // its options — an order goes through ONE of them; the main node itself is
  // never a stage an order is at. One level only.
  await ensureColumnExists({ run, all }, 'stage_pipeline_steps', 'parent_seq', 'INTEGER');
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

  // A pipeline drawn as a graph (doc 21; owner, 2026-12-19: "make for
  // themselves"). Versions: one draft being drawn and one published at a
  // time; a published one is never changed, and the one before it is retired,
  // never deleted, as an order may have been taken on it. `revision` counts a
  // draft's saves, so two people drawing at once do not lose each other's.
  await run(`
    CREATE TABLE IF NOT EXISTS stage_pipeline_versions (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      pipeline_id INTEGER NOT NULL REFERENCES stage_pipelines(id) ON DELETE CASCADE,
      version INTEGER NOT NULL CHECK (version > 0),
      status TEXT NOT NULL CHECK (status IN ('draft', 'published', 'retired')),
      revision INTEGER NOT NULL DEFAULT 1,
      created_by INTEGER,
      created_at TEXT NOT NULL,
      published_by INTEGER,
      published_at TEXT,
      UNIQUE (pipeline_id, version),
      CHECK ((status = 'draft') = (published_at IS NULL))
    )
  `);
  await run(`
    CREATE UNIQUE INDEX IF NOT EXISTS idx_stage_pipeline_versions_draft
      ON stage_pipeline_versions (pipeline_id) WHERE status = 'draft'
  `);
  await run(`
    CREATE UNIQUE INDEX IF NOT EXISTS idx_stage_pipeline_versions_published
      ON stage_pipeline_versions (pipeline_id) WHERE status = 'published'
  `);
  // A node is a stage (operation, or a decision made when the order is taken:
  // a stage done one of several ways), or only a label (start, split, a
  // decision made on the floor, merge, end). Its key is the version's own.
  await run(`
    CREATE TABLE IF NOT EXISTS stage_pipeline_nodes (
      version_id INTEGER NOT NULL REFERENCES stage_pipeline_versions(id) ON DELETE CASCADE,
      node_key TEXT NOT NULL,
      position INTEGER NOT NULL CHECK (position > 0),
      kind TEXT NOT NULL CHECK (kind IN ('start', 'operation', 'split', 'decision', 'merge', 'end')),
      stage_id INTEGER REFERENCES process_stages(id),
      label TEXT NOT NULL DEFAULT '',
      decided_when TEXT CHECK (decided_when IN ('order', 'floor')),
      icon TEXT NOT NULL DEFAULT '',
      note TEXT NOT NULL DEFAULT '',
      notify_after_s INTEGER CHECK (notify_after_s IS NULL OR notify_after_s > 0),
      PRIMARY KEY (version_id, node_key),
      CHECK ((kind = 'decision') = (decided_when IS NOT NULL)),
      CHECK ((stage_id IS NOT NULL) = (kind = 'operation' OR decided_when = 'order'))
    )
  `);
  // As a step of the list builder (doc 22 S1; owner, 2026-12-22, from his
  // Figma): the picture on its card, the line under its title, and how long
  // pieces may wait at it before the owner is told.
  for (const [column, definition] of [
    ['icon', "TEXT NOT NULL DEFAULT ''"],
    ['note', "TEXT NOT NULL DEFAULT ''"],
    ['notify_after_s', 'INTEGER CHECK (notify_after_s IS NULL OR notify_after_s > 0)'],
  ]) {
    await ensureColumnExists({ run, all }, 'stage_pipeline_nodes', column, definition);
  }
  await run('CREATE INDEX IF NOT EXISTS idx_stage_pipeline_nodes_stage ON stage_pipeline_nodes (stage_id)');
  // A line from one node to the next; the ways out of a split or a decision
  // are named, in the order they are drawn.
  await run(`
    CREATE TABLE IF NOT EXISTS stage_pipeline_lines (
      version_id INTEGER NOT NULL REFERENCES stage_pipeline_versions(id) ON DELETE CASCADE,
      from_key TEXT NOT NULL,
      to_key TEXT NOT NULL,
      position INTEGER NOT NULL CHECK (position > 0),
      label TEXT NOT NULL DEFAULT '',
      back INTEGER NOT NULL DEFAULT 0 CHECK (back IN (0, 1)),
      most_times INTEGER CHECK (most_times IS NULL OR most_times BETWEEN 1 AND 9),
      PRIMARY KEY (version_id, from_key, to_key),
      CHECK (from_key <> to_key)
    )
  `);
  // A way back to an earlier stage (doc 22 S2; owner, 2026-12-22: "if it
  // fails, rework and inspect again, up to 2 times"), and how many times the
  // same pieces may take it.
  for (const [column, definition] of [
    ['back', 'INTEGER NOT NULL DEFAULT 0 CHECK (back IN (0, 1))'],
    ['most_times', 'INTEGER CHECK (most_times IS NULL OR most_times BETWEEN 1 AND 9)'],
  ]) {
    await ensureColumnExists({ run, all }, 'stage_pipeline_lines', column, definition);
  }
  // What a stage node is done with, as stage_pipeline_uses says it for a step.
  await run(`
    CREATE TABLE IF NOT EXISTS stage_pipeline_node_uses (
      version_id INTEGER NOT NULL REFERENCES stage_pipeline_versions(id) ON DELETE CASCADE,
      node_key TEXT NOT NULL,
      position INTEGER NOT NULL CHECK (position > 0),
      kind TEXT NOT NULL CHECK (kind IN ('machine', 'bench', 'other')),
      ref_id INTEGER,
      name TEXT NOT NULL,
      PRIMARY KEY (version_id, node_key, position),
      CHECK ((kind = 'other') = (ref_id IS NULL))
    )
  `);

  await graphsFromLists({ run, all });
}

/// Each pipeline kept as a list before graphs (stage_pipeline_steps and
/// stage_pipeline_uses) becomes its version 1, published, drawn the same: the
/// nodes under a main node a decision made when the order is taken. Once only:
/// a pipeline that has any version is left alone, and the lists are not
/// written any more.
async function graphsFromLists({ run, all }) {
  const pending = await all(
    `SELECT p.id, p.created_by, p.created_at FROM stage_pipelines p
      WHERE NOT EXISTS (SELECT 1 FROM stage_pipeline_versions v WHERE v.pipeline_id = p.id)
        AND EXISTS (SELECT 1 FROM stage_pipeline_steps s WHERE s.pipeline_id = p.id)`,
  );
  for (const pipeline of pending) {
    const steps = await all(
      `SELECT s.seq, s.stage_id, s.parent_seq, g.name FROM stage_pipeline_steps s
         JOIN process_stages g ON g.id = s.stage_id
        WHERE s.pipeline_id = ? ORDER BY s.seq`,
      [pipeline.id],
    );
    const uses = await all(
      'SELECT seq, kind, ref_id, name FROM stage_pipeline_uses WHERE pipeline_id = ? ORDER BY seq, position',
      [pipeline.id],
    );
    const placeOf = new Map(steps.map((step, i) => [Number(step.seq), i]));
    const flat = steps.map((step) => ({
      stageId: Number(step.stage_id),
      name: step.name,
      under: step.parent_seq == null ? null : placeOf.get(Number(step.parent_seq)) ?? null,
      uses: uses
        .filter((use) => Number(use.seq) === Number(step.seq))
        .map((use) => ({ kind: use.kind, id: use.ref_id == null ? null : Number(use.ref_id), name: use.name })),
    }));
    const stamp = pipeline.created_at || new Date().toISOString();
    // All of a pipeline's version, or none of it.
    await withSavepoint(run, 'pipeline_graph', async () => {
      const made = await run(
        `INSERT INTO stage_pipeline_versions
           (pipeline_id, version, status, created_by, created_at, published_by, published_at)
         VALUES (?, 1, 'published', ?, ?, ?, ?)`,
        [pipeline.id, pipeline.created_by ?? null, stamp, pipeline.created_by ?? null, stamp],
      );
      await writeGraph(run, made.lastID, listToGraph(flat));
      return { ok: true };
    });
  }
}

module.exports = { createSchema };
