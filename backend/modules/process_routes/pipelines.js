'use strict';

// ---------------------------------------------------------------------------
// The pipelines an order can go through (owner, 2026-12-14: "add a pipeline
// while entering the order, and there will be a standard or a default pipeline
// that will be used … say, 7 to 8 stages").
//
// Stages are said by NAME. A name the stage master has is that stage; a new
// name is added to it. Whoever is taking an order types "Anodising" and it is
// there, without visiting a master first.
// ---------------------------------------------------------------------------

const { withSavepoint } = require('../../kernel/db-kit');

/// What an order goes through when nobody chose (the stages are the owner's,
/// 2026-12-14). What comes out of the last one is the end product: that is the
/// pipeline finished, not a stage of it. Made the first time a pipeline is
/// asked for, so a workspace that never asks gets no new stages.
const STANDARD = Object.freeze({
  name: 'Standard',
  stages: [
    'Material processing', 'Pre-processing', 'Turning', 'Milling',
    'Drilling', 'Polishing', 'Post-processing',
  ],
});

const MOST_STAGES = 30;

const tidy = (value) => String(value ?? '').trim().replace(/\s+/g, ' ');
const no = (status, code, error) => ({ ok: false, status, code, error });

module.exports = function createPipelines({
  get,
  all,
  run,
  createStage,
  validateRouteSteps,
  now = () => new Date().toISOString(),
}) {
  async function stagesByPipeline(ids) {
    if (!ids.length) return new Map();
    const rows = await all(
      `SELECT s.pipeline_id, s.seq, s.stage_id, g.code, g.name
         FROM stage_pipeline_steps s
         JOIN process_stages g ON g.id = s.stage_id
        WHERE s.pipeline_id IN (${ids.map(() => '?').join(', ')})
        ORDER BY s.pipeline_id, s.seq`,
      ids,
    );
    const out = new Map(ids.map((id) => [id, []]));
    for (const row of rows) {
      out.get(Number(row.pipeline_id)).push({
        seq: Number(row.seq),
        stageId: Number(row.stage_id),
        code: row.code,
        name: row.name,
      });
    }
    return out;
  }

  async function read(where = '', params = []) {
    const rows = await all(
      `SELECT id, name, is_default FROM stage_pipelines
        WHERE active = 1 ${where}
        ORDER BY is_default DESC, name COLLATE NOCASE`,
      params,
    );
    const stages = await stagesByPipeline(rows.map((row) => Number(row.id)));
    return rows.map((row) => ({
      id: Number(row.id),
      name: row.name,
      isDefault: Number(row.is_default) === 1,
      stages: stages.get(Number(row.id)) || [],
    }));
  }

  const one = async (id) => (await read('AND id = ?', [id]))[0] || null;

  // Two orders opened at once both find no pipeline: they wait for the same
  // one to be made.
  let making = null;
  async function ensureDefault() {
    if (await get('SELECT 1 FROM stage_pipelines WHERE active = 1 AND is_default = 1')) return;
    making ??= (async () => {
      const first = await get('SELECT id FROM stage_pipelines WHERE active = 1 ORDER BY id LIMIT 1');
      if (first) {
        await run('UPDATE stage_pipelines SET is_default = 1, updated_at = ? WHERE id = ?', [now(), first.id]);
        return;
      }
      const made = await save(null, { ...STANDARD, isDefault: true });
      if (!made.ok) throw new Error(`The standard pipeline could not be made: ${made.error}`);
    })().finally(() => {
      making = null;
    });
    await making;
  }

  async function list() {
    await ensureDefault();
    return read();
  }

  /// The pipeline an order asked for, or the default when it asked for none.
  /// Null for one that is not there.
  async function forOrder(id) {
    await ensureDefault();
    if (id) return one(id);
    return (await read('AND is_default = 1'))[0] || null;
  }

  /// The stages named, as master rows, checked by the rules a route's steps
  /// are checked by BEFORE any new name is added to the master.
  async function readStages(names) {
    const stages = [];
    const byName = new Map();
    for (const name of names) {
      const key = name.toLowerCase();
      if (!byName.has(key)) {
        const known = await get(
          'SELECT id, name, repeatable FROM process_stages WHERE name = ? COLLATE NOCASE',
          [name],
        );
        const stage = {
          id: known ? Number(known.id) : -(byName.size + 1),
          name: known ? known.name : name,
          repeatable: Number(known?.repeatable || 0),
          active: 1,
        };
        byName.set(key, stage);
        stages.push(stage);
      }
    }
    const check = validateRouteSteps(
      names.map((name) => ({ stageId: byName.get(name.toLowerCase()).id, seq: null })),
      stages,
      { what: 'pipeline' },
    );
    if (!check.ok) return check;
    const ids = new Map();
    for (const [key, stage] of byName) {
      // Answers the stage that has the name, brought back if it was retired.
      const res = await createStage({ name: stage.name });
      if (!res.stage?.id) return { ok: false, code: res.code, error: res.error };
      ids.set(key, Number(res.stage.id));
    }
    return { ok: true, ids: names.map((name) => ids.get(name.toLowerCase())) };
  }

  /// Makes a pipeline, or replaces the name and stages of [id].
  async function save(id, { name, stages, isDefault = false } = {}, { userId = null } = {}) {
    const clean = tidy(name);
    if (!clean) return no(400, 'pipeline_name_required', 'Give the pipeline a name.');
    if (clean.length > 60) return no(400, 'pipeline_name_long', 'Keep the name under 60 characters.');
    const before = id ? await one(id) : null;
    if (id && !before) return no(404, 'pipeline_not_found', 'That pipeline is not there any more.');
    const names = (Array.isArray(stages) ? stages : []).map(tidy).filter(Boolean);
    if (!names.length) return no(400, 'pipeline_empty', 'A pipeline needs at least one stage.');
    if (names.length > MOST_STAGES) {
      return no(400, 'pipeline_long', `A pipeline has at most ${MOST_STAGES} stages.`);
    }
    const long = names.find((one) => one.length > 60);
    if (long) return no(400, 'stage_name_long', 'Keep a stage name under 60 characters.');
    const taken = await get(
      'SELECT id, name FROM stage_pipelines WHERE active = 1 AND name = ? COLLATE NOCASE AND id IS NOT ?',
      [clean, id ?? null],
    );
    if (taken) return no(409, 'pipeline_exists', `There is already a pipeline called ${taken.name}.`);

    const result = await withSavepoint(run, 'pipeline', async () => {
      const read = await readStages(names);
      if (!read.ok) return no(400, read.code, read.error);
      const stamp = now();
      let pipelineId = id;
      if (id) {
        await run('UPDATE stage_pipelines SET name = ?, updated_at = ? WHERE id = ?', [clean, stamp, id]);
        await run('DELETE FROM stage_pipeline_steps WHERE pipeline_id = ?', [id]);
      } else {
        const made = await run(
          'INSERT INTO stage_pipelines (name, created_by, created_at, updated_at) VALUES (?, ?, ?, ?)',
          [clean, userId, stamp, stamp],
        );
        pipelineId = made.lastID;
      }
      for (let i = 0; i < read.ids.length; i += 1) {
        await run('INSERT INTO stage_pipeline_steps (pipeline_id, seq, stage_id) VALUES (?, ?, ?)', [
          pipelineId, i + 1, read.ids[i],
        ]);
      }
      // The default is handed on, never just put down: there is always one.
      if (isDefault) {
        await run('UPDATE stage_pipelines SET is_default = 0 WHERE is_default = 1 AND id <> ?', [pipelineId]);
        await run('UPDATE stage_pipelines SET is_default = 1 WHERE id = ?', [pipelineId]);
      }
      return { ok: true, pipelineId };
    });
    if (!result.ok) return result;
    return { ok: true, created: !id, pipeline: await one(result.pipelineId), before };
  }

  /// Takes a pipeline off the list. Orders that went through it keep their
  /// own copy of its stages.
  async function retire(id) {
    const pipeline = await one(id);
    if (!pipeline) return no(404, 'pipeline_not_found', 'That pipeline is not there any more.');
    if (pipeline.isDefault) {
      return no(
        409,
        'pipeline_is_default',
        `${pipeline.name} is the one new orders use. Make another pipeline the default first.`,
      );
    }
    await run('UPDATE stage_pipelines SET active = 0, updated_at = ? WHERE id = ?', [now(), id]);
    return { ok: true, pipeline };
  }

  /// Makes [id] the one new orders use, and only that: its name and stages
  /// are not touched. The default is handed on, so there is always one.
  async function makeDefault(id) {
    const before = await one(id);
    if (!before) return no(404, 'pipeline_not_found', 'That pipeline is not there any more.');
    if (!before.isDefault) {
      await withSavepoint(run, 'pipeline_default', async () => {
        const stamp = now();
        await run('UPDATE stage_pipelines SET is_default = 0, updated_at = ? WHERE is_default = 1', [stamp]);
        await run('UPDATE stage_pipelines SET is_default = 1, updated_at = ? WHERE id = ?', [stamp, id]);
        return { ok: true };
      });
    }
    return { ok: true, pipeline: await one(id), before };
  }

  return { list, forOrder, save, retire, makeDefault };
};

module.exports.STANDARD = STANDARD;
