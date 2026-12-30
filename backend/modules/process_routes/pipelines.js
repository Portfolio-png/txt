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
const graphs = require('./graphs');
const { readWorkspace } = require('../settings/workspace');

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

/// What a stage of a pipeline can be done with (owner, 2026-12-17: "the thing
/// itself with Machine, Bench, Other").
const USE_KINDS = new Set(['machine', 'bench', 'other']);
const MOST_USES = 12;

/// The nodes a main node can hold under it (owner, 2026-12-18: "attach 2 to
/// 3 more nodes below it"), with room to spare.
const MOST_OPTIONS = 6;

const tidy = (value) => String(value ?? '').trim().replace(/\s+/g, ' ');
const no = (status, code, error, extra = {}) => ({ ok: false, status, code, error, ...extra });

module.exports = function createPipelines({
  get,
  all,
  run,
  createStage,
  validateRouteSteps,
  // The machines and the benches there are, as their modules list them.
  machines = async () => [],
  benches = async () => [],
  now = () => new Date().toISOString(),
}) {
  /// The machines and benches by id, asked for only when there is a use to
  /// name: a workspace that never says one never asks.
  async function lists() {
    const [machineRows, benchRows] = await Promise.all([machines(), benches()]);
    return {
      machine: new Map(machineRows.map((one) => [Number(one.id), one])),
      bench: new Map(benchRows.map((one) => [Number(one.id), one])),
    };
  }

  /// What each node of [versionIds] is done with, by "version:key". A machine
  /// or bench is called what it is called now; one no longer in its list is
  /// said to be gone, never quietly left out.
  async function usesOf(versionIds) {
    if (!versionIds.length) return new Map();
    const marks = versionIds.map(() => '?').join(', ');
    const rows = await all(
      `SELECT version_id, node_key, kind, ref_id, name FROM stage_pipeline_node_uses
        WHERE version_id IN (${marks})
        ORDER BY version_id, node_key, position`,
      versionIds,
    );
    const known = rows.some((row) => row.kind !== 'other') ? await lists() : null;
    const uses = new Map();
    for (const row of rows) {
      const at = `${row.version_id}:${row.node_key}`;
      if (!uses.has(at)) uses.set(at, []);
      if (row.kind === 'other') {
        uses.get(at).push({ kind: 'other', id: null, name: row.name, gone: false });
        continue;
      }
      const current = known[row.kind].get(Number(row.ref_id));
      const gone = !current || (row.kind === 'machine' && current.status === 'decommissioned');
      uses.get(at).push({ kind: row.kind, id: Number(row.ref_id), name: current?.name || row.name, gone });
    }
    return uses;
  }

  /// The graphs of [versionIds], by version id: nodes in the order drawn
  /// (a stage node named by its stage), lines in the order they leave a node.
  async function graphsOf(versionIds) {
    const out = new Map(versionIds.map((id) => [id, { nodes: [], lines: [] }]));
    if (!versionIds.length) return out;
    const marks = versionIds.map(() => '?').join(', ');
    const [nodeRows, lineRows, uses] = await Promise.all([
      all(
        `SELECT n.version_id, n.node_key, n.kind, n.stage_id, n.label, n.decided_when,
                n.icon, n.note, n.notify_after_s,
                g.code, g.name AS stage_name, g.repeatable
           FROM stage_pipeline_nodes n
           LEFT JOIN process_stages g ON g.id = n.stage_id
          WHERE n.version_id IN (${marks})
          ORDER BY n.version_id, n.position`,
        versionIds,
      ),
      all(
        `SELECT l.version_id, l.from_key, l.to_key, l.label, l.back, l.most_times
           FROM stage_pipeline_lines l
           JOIN stage_pipeline_nodes n ON n.version_id = l.version_id AND n.node_key = l.from_key
          WHERE l.version_id IN (${marks})
          ORDER BY l.version_id, n.position, l.position`,
        versionIds,
      ),
      usesOf(versionIds),
    ]);
    for (const row of nodeRows) {
      const stageId = row.stage_id == null ? null : Number(row.stage_id);
      out.get(Number(row.version_id)).nodes.push({
        key: row.node_key,
        kind: row.kind,
        stageId,
        code: row.code || '',
        name: stageId ? row.stage_name : row.label,
        decidedWhen: row.decided_when || null,
        icon: row.icon || '',
        note: row.note || '',
        notifyAfterS: row.notify_after_s == null ? null : Number(row.notify_after_s),
        repeatable: Number(row.repeatable || 0) === 1,
        uses: uses.get(`${row.version_id}:${row.node_key}`) || [],
      });
    }
    for (const row of lineRows) {
      const back = Number(row.back || 0) === 1;
      out.get(Number(row.version_id)).lines.push({
        from: row.from_key,
        to: row.to_key,
        label: row.label || '',
        back,
        mostTimes: back ? Number(row.most_times) : null,
      });
    }
    return out;
  }

  /// A version's rows of [pipelineId]: its draft, its published one, or the
  /// one numbered [which]. Null when there is none.
  async function versionRow(pipelineId, which) {
    if (which === 'draft' || which === 'published') {
      return get(
        'SELECT * FROM stage_pipeline_versions WHERE pipeline_id = ? AND status = ?',
        [pipelineId, which],
      );
    }
    return get('SELECT * FROM stage_pipeline_versions WHERE pipeline_id = ? AND version = ?', [
      pipelineId,
      Number(which),
    ]);
  }

  const nextVersion = async (pipelineId) =>
    Number(
      (await get('SELECT MAX(version) AS most FROM stage_pipeline_versions WHERE pipeline_id = ?', [pipelineId]))
        ?.most || 0,
    ) + 1;

  /// [stages] as the app sends them: a name, or { name, uses }. Each use is
  /// checked against its list here, so no screen has to.
  async function readUses(stages) {
    const said = stages.map((stage) => (stage && typeof stage === 'object' ? stage : { name: stage }));
    const names = said.map((stage) => tidy(stage.name));
    const raw = said.map((stage) => (Array.isArray(stage.uses) ? stage.uses : []));
    if (!raw.some((uses) => uses.length)) return { ok: true, names, uses: raw };
    const known = await lists();
    const uses = [];
    for (let i = 0; i < raw.length; i += 1) {
      const stage = names[i];
      if (raw[i].length > MOST_USES) {
        return no(400, 'stage_uses_many', `${stage} can have at most ${MOST_USES} things under it.`);
      }
      const kept = [];
      const seen = new Set();
      for (const use of raw[i]) {
        const kind = String(use?.kind || '');
        if (!USE_KINDS.has(kind)) {
          return no(400, 'stage_use_kind', 'Say whether it is a machine, a bench or something else.');
        }
        let one;
        if (kind === 'other') {
          const name = tidy(use.name);
          if (!name) return no(400, 'stage_use_name', `Name what ${stage} is done with.`);
          if (name.length > 60) return no(400, 'stage_use_long', 'Keep it under 60 characters.');
          one = { kind, id: null, name, key: `other:${name.toLowerCase()}` };
        } else {
          const id = Number(use.id);
          const row = Number.isInteger(id) && id > 0 ? known[kind].get(id) : null;
          if (!row) {
            return no(
              404,
              `${kind}_not_found`,
              kind === 'machine' ? 'That machine is not there any more.' : 'That bench is not there any more.',
            );
          }
          if (kind === 'machine' && row.status === 'decommissioned') {
            return no(409, 'machine_decommissioned', `${row.name} is decommissioned.`);
          }
          one = { kind, id, name: row.name, key: `${kind}:${id}` };
        }
        if (seen.has(one.key)) {
          return no(409, 'stage_use_twice', `${one.name} is already under ${stage}.`);
        }
        seen.add(one.key);
        kept.push(one);
      }
      uses.push(kept);
    }
    return { ok: true, names, uses };
  }

  /// The pipelines, each as the list of stages New Order takes, read from its
  /// published version. `shape` says what that version is: 'list' (New Order
  /// can take it), 'graph' (it splits or decides on the floor: orders go
  /// through it once the floor keeps pieces at each node, doc 21 P4), or
  /// 'none' (nothing published yet).
  /// On a CNC workspace every order's pieces are kept step by step (owner,
  /// 2026-12-28), unless PAPER_STAGE_AT_A_TIME=1 keeps a straight pipeline
  /// one stage at a time. A database with no workspace settings is not CNC.
  async function piecesGoOnInLots() {
    if (process.env.PAPER_STAGE_AT_A_TIME === '1') return false;
    try {
      return (await readWorkspace({ get })).mode === 'cnc';
    } catch (_) {
      return false;
    }
  }

  async function read(where = '', params = []) {
    const piecesFlow = await piecesGoOnInLots();
    const rows = await all(
      `SELECT p.id, p.name, p.is_default,
              (SELECT v.id FROM stage_pipeline_versions v
                WHERE v.pipeline_id = p.id AND v.status = 'published') AS published_id,
              (SELECT v.version FROM stage_pipeline_versions v
                WHERE v.pipeline_id = p.id AND v.status = 'published') AS published_version,
              EXISTS (SELECT 1 FROM stage_pipeline_versions v
                       WHERE v.pipeline_id = p.id AND v.status = 'draft') AS has_draft
         FROM stage_pipelines p
        WHERE p.active = 1 ${where}
        ORDER BY p.is_default DESC, p.name COLLATE NOCASE`,
      params,
    );
    const versionIds = rows.filter((row) => row.published_id != null).map((row) => Number(row.published_id));
    const drawn = await graphsOf(versionIds);
    return rows.map((row) => {
      const graph = row.published_id == null ? null : drawn.get(Number(row.published_id));
      const stages = graph ? graphs.graphToList(graph) : null;
      const shape = !graph ? 'none' : stages ? 'list' : 'graph';
      return {
        id: Number(row.id),
        name: row.name,
        isDefault: Number(row.is_default) === 1,
        stages: stages || [],
        version: row.published_version == null ? null : Number(row.published_version),
        versionId: row.published_id == null ? null : Number(row.published_id),
        hasDraft: Number(row.has_draft) === 1,
        shape,
        // Whether New Order can take it (doc 21 P3): a list, or a graph whose
        // only branches are decided when the order is taken. One drawn so
        // carries its nodes and lines, as its stages cannot say it.
        forOrders: graph ? graphs.takesOrders(graph) : false,
        // Whether an order's pieces are divided on the floor (doc 21 P4). On a
        // CNC workspace always (owner, 2026-12-28): 20 of 120 done at Turning
        // go on to Milling while the rest are still turned.
        lots: graph ? graphs.hasLots(graph) || piecesFlow : false,
        ...(shape === 'graph' ? { nodes: graph.nodes.map(({ repeatable: _, ...node }) => node), lines: graph.lines } : {}),
      };
    });
  }

  const one = async (id) => (await read('AND id = ?', [id]))[0] || null;

  // Two orders opened at once both find no pipeline: they wait for the same
  // one to be made.
  let making = null;
  async function ensureDefault() {
    if (await get('SELECT 1 FROM stage_pipelines WHERE active = 1 AND is_default = 1')) return;
    making ??= (async () => {
      // The oldest one New Order can take; a drawn one that splits cannot be.
      const first = (await read()).filter((one) => one.forOrders).sort((a, b) => a.id - b.id)[0];
      if (first) {
        await run('UPDATE stage_pipelines SET is_default = 1, updated_at = ? WHERE id = ?', [now(), first.id]);
        return;
      }
      // "Standard" may already name a drawn one: the next free name.
      let made;
      for (let n = 1; n <= 9; n += 1) {
        made = await save(null, { ...STANDARD, name: n === 1 ? STANDARD.name : `${STANDARD.name} ${n}`, isDefault: true });
        if (made.ok || made.code !== 'pipeline_exists') break;
      }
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

  /// The pipeline an order asked for, or the default when it asked for none,
  /// with the stages the order goes through on its published version: at each
  /// decision made when the order is taken, the way [choices]
  /// ([{ groupStageId, stageId }]) names, the first when none does (doc 21
  /// P3). Null for one that is not there. `refused` says why an order cannot
  /// go through it: 'none' (nothing published), 'floor' (it splits or decides
  /// on the floor), 'choice' (a choice names no way of that decision).
  async function forOrder(id, choices = []) {
    await ensureDefault();
    const pipeline = id ? await one(id) : (await read('AND is_default = 1'))[0] || null;
    if (!pipeline) return null;
    const { nodes: _n, lines: _l, ...kept } = pipeline;
    if (pipeline.versionId == null) return { ...kept, stages: [], refused: 'none' };
    const graph = (await graphsOf([pipeline.versionId])).get(pipeline.versionId);
    const chosen = new Map((choices || []).map((one) => [Number(one.groupStageId), Number(one.stageId)]));
    // One that splits or decides on the floor gives the order every stage its
    // pieces may go to; they are kept as lots at each node (doc 21 P4).
    const walked = graphs.hasLots(graph) ? graphs.lotPath(graph, chosen) : graphs.orderPath(graph, chosen);
    if (walked.refused) return { ...kept, stages: [], refused: walked.refused };
    return { ...kept, stages: walked.stages.map((stage) => ({ ...stage, options: [] })), refused: null };
  }

  /// The nodes and lines of the published version [versionId] (or one that
  /// was published and retired since): what an order taken on it moves its
  /// pieces through. Null for a version that is not there or never was
  /// published.
  async function versionGraph(versionId) {
    const row = await get(
      "SELECT id FROM stage_pipeline_versions WHERE id = ? AND status IN ('published', 'retired')",
      [versionId],
    );
    if (!row) return null;
    const graph = (await graphsOf([Number(row.id)])).get(Number(row.id));
    return {
      nodes: graph.nodes.map(({ repeatable: _, uses: __, ...node }) => node),
      lines: graph.lines,
    };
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

  /// [given] stages, each followed by the nodes under it, as one list: what
  /// each is (the name, or { name, uses }) and the place of the main node it is
  /// under (null for a stage of its own).
  function flatten(given) {
    const flat = [];
    for (const stage of given) {
      const main = flat.length;
      const said = stage && typeof stage === 'object' ? stage : { name: stage };
      flat.push({ said: { name: said.name, uses: said.uses }, under: null });
      const options = (Array.isArray(said.options) ? said.options : []).filter((option) =>
        tidy(option && typeof option === 'object' ? option.name : option),
      );
      if (!options.length) continue;
      const mainName = tidy(said.name);
      if (options.length > MOST_OPTIONS) {
        return no(400, 'stage_options_many', `${mainName} can hold at most ${MOST_OPTIONS} nodes under it.`);
      }
      if (Array.isArray(said.uses) && said.uses.length) {
        return no(
          400,
          'stage_group_uses',
          `${mainName} holds nodes under it: put the machines, benches and the rest on those.`,
        );
      }
      for (const option of options) {
        const one = option && typeof option === 'object' ? option : { name: option };
        if (Array.isArray(one.options) && one.options.length) {
          return no(400, 'stage_options_deep', `A node under ${mainName} cannot hold nodes of its own.`);
        }
        flat.push({ said: { name: one.name, uses: one.uses }, under: main });
      }
    }
    return { ok: true, flat };
  }

  /// Makes a pipeline, or replaces the name, stages and what each stage is
  /// done with of [id]. A stage is a name, or { name, uses: [{ kind, id, name }],
  /// options: [the same, for the nodes under it] }; a stage with options is a
  /// main node, and carries no uses itself.
  async function save(id, { name, stages, isDefault = false } = {}, { userId = null } = {}) {
    const clean = tidy(name);
    if (!clean) return no(400, 'pipeline_name_required', 'Give the pipeline a name.');
    if (clean.length > 60) return no(400, 'pipeline_name_long', 'Keep the name under 60 characters.');
    const before = id ? await one(id) : null;
    if (id && !before) return no(404, 'pipeline_not_found', 'That pipeline is not there any more.');
    if (before?.hasDraft) {
      return no(
        409,
        'pipeline_has_draft',
        `${before.name} has a draft being drawn. Publish it or throw it away first.`,
      );
    }
    const given = (Array.isArray(stages) ? stages : []).filter((stage) =>
      tidy(stage && typeof stage === 'object' ? stage.name : stage),
    );
    if (!given.length) return no(400, 'pipeline_empty', 'A pipeline needs at least one stage.');
    const flattened = flatten(given);
    if (!flattened.ok) return flattened;
    const { flat } = flattened;
    if (flat.length > MOST_STAGES) {
      return no(400, 'pipeline_long', `A pipeline has at most ${MOST_STAGES} stages.`);
    }
    const read = await readUses(flat.map((one) => one.said));
    if (!read.ok) return read;
    const { names } = read;
    const long = names.find((one) => one.length > 60);
    if (long) return no(400, 'stage_name_long', 'Keep a stage name under 60 characters.');
    const taken = await get(
      'SELECT id, name FROM stage_pipelines WHERE active = 1 AND name = ? COLLATE NOCASE AND id IS NOT ?',
      [clean, id ?? null],
    );
    if (taken) return no(409, 'pipeline_exists', `There is already a pipeline called ${taken.name}.`);

    const result = await withSavepoint(run, 'pipeline', async () => {
      const master = await readStages(names);
      if (!master.ok) return no(400, master.code, master.error);
      const stamp = now();
      let pipelineId = id;
      // The list as a graph, its stages as the master has them.
      const graph = graphs.listToGraph(
        flat.map((step, i) => ({
          stageId: master.ids[i],
          name: names[i],
          under: step.under,
          uses: read.uses[i] || [],
        })),
      );
      if (id) {
        await run('UPDATE stage_pipelines SET name = ?, updated_at = ? WHERE id = ?', [clean, stamp, id]);
      } else {
        const made = await run(
          'INSERT INTO stage_pipelines (name, created_by, created_at, updated_at) VALUES (?, ?, ?, ?)',
          [clean, userId, stamp, stamp],
        );
        pipelineId = made.lastID;
      }
      // Kept at once, as this screen always has: the next version, published.
      // A save that changes nothing but the name makes none.
      const published = await versionRow(pipelineId, 'published');
      const same =
        published &&
        graphs.signature((await graphsOf([Number(published.id)])).get(Number(published.id))) ===
          graphs.signature(graph);
      if (!same) {
        if (published) {
          await run("UPDATE stage_pipeline_versions SET status = 'retired' WHERE id = ?", [published.id]);
        }
        const made = await run(
          `INSERT INTO stage_pipeline_versions
             (pipeline_id, version, status, created_by, created_at, published_by, published_at)
           VALUES (?, ?, 'published', ?, ?, ?, ?)`,
          [pipelineId, await nextVersion(pipelineId), userId, stamp, userId, stamp],
        );
        await graphs.writeGraph(run, made.lastID, graph);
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
    if (!before.forOrders) {
      return no(
        409,
        'pipeline_not_for_orders',
        before.shape === 'none'
          ? `${before.name} has nothing published yet.`
          : `New orders cannot go through ${before.name} yet: it splits pieces or decides on the floor.`,
      );
    }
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

  // -- graphs (doc 21) --------------------------------------------------------

  /// What a pipeline nobody has drawn yet starts as: Start, then End.
  const BLANK = Object.freeze({
    nodes: [
      { key: 'start', kind: 'start', name: 'Start', decidedWhen: null, uses: [] },
      { key: 'end', kind: 'end', name: 'End product', decidedWhen: null, uses: [] },
    ],
    lines: [{ from: 'start', to: 'end', label: '' }],
  });

  /// Why [name] cannot be a pipeline's name, or null when it can.
  async function nameRefusal(clean, id = null) {
    if (!clean) return no(400, 'pipeline_name_required', 'Give the pipeline a name.');
    if (clean.length > 60) return no(400, 'pipeline_name_long', 'Keep the name under 60 characters.');
    const taken = await get(
      'SELECT id, name FROM stage_pipelines WHERE active = 1 AND name = ? COLLATE NOCASE AND id IS NOT ?',
      [clean, id ?? null],
    );
    return taken ? no(409, 'pipeline_exists', `There is already a pipeline called ${taken.name}.`) : null;
  }

  /// A version of [pipelineId] as it is sent: its graph, and every rule it
  /// breaks (none, for one that was published).
  async function graphResult(pipeline, row) {
    const drawn = (await graphsOf([Number(row.id)])).get(Number(row.id));
    return {
      pipelineId: pipeline.id,
      name: pipeline.name,
      isDefault: pipeline.isDefault,
      versionId: Number(row.id),
      version: Number(row.version),
      status: row.status,
      revision: Number(row.revision),
      publishedAt: row.published_at || null,
      nodes: drawn.nodes.map(({ repeatable, ...node }) => node),
      lines: drawn.lines,
      problems: graphs.check(drawn),
    };
  }

  /// [parsed] nodes with their stages found in the master (a new name is
  /// added to it) and what each stage node is done with checked against its
  /// list. Called inside the savepoint that writes them.
  async function readNodes(parsed) {
    const operations = parsed.nodes.filter((node) => node.kind === 'operation');
    const used = await readUses(operations.map((node) => ({ name: node.name, uses: node.uses })));
    if (!used.ok) return used;
    const ids = new Map();
    for (const node of parsed.nodes) {
      if (!graphs.namesStage(node)) continue;
      const key = node.name.toLowerCase();
      if (!ids.has(key)) {
        const res = await createStage({ name: node.name });
        if (!res.stage?.id) return no(400, res.code || 'stage_invalid', res.error || 'That stage cannot be used.');
        ids.set(key, Number(res.stage.id));
      }
    }
    const nodes = parsed.nodes.map((node) => ({
      ...node,
      stageId: graphs.namesStage(node) ? ids.get(node.name.toLowerCase()) : null,
      uses: node.kind === 'operation' ? used.uses[operations.indexOf(node)] || [] : [],
    }));
    return { ok: true, graph: { nodes, lines: parsed.lines } };
  }

  /// Writes [parsed] as [pipelineId]'s draft: made as the next version if
  /// there is none, its revision counted up if there is.
  async function writeDraft(pipelineId, parsed, draft, userId) {
    const read = await readNodes(parsed);
    if (!read.ok) return read;
    let draftId = draft?.id;
    if (draft) {
      await run('UPDATE stage_pipeline_versions SET revision = revision + 1 WHERE id = ?', [draft.id]);
    } else {
      const made = await run(
        `INSERT INTO stage_pipeline_versions (pipeline_id, version, status, created_by, created_at)
         VALUES (?, ?, 'draft', ?, ?)`,
        [pipelineId, await nextVersion(pipelineId), userId, now()],
      );
      draftId = made.lastID;
    }
    await graphs.writeGraph(run, draftId, read.graph);
    await run('UPDATE stage_pipelines SET updated_at = ? WHERE id = ?', [now(), pipelineId]);
    return { ok: true };
  }

  const staleDraft = (draft, expected) =>
    expected !== undefined && expected !== null && (!draft || Number(expected) !== Number(draft.revision));

  const STALE = (name) =>
    no(409, 'draft_changed', `Someone else changed the draft of ${name}. It has been read again.`);
  const GONE = no(404, 'pipeline_not_found', 'That pipeline is not there any more.');

  /// The version [which] of [id]: 'draft', 'published' or a number; the draft
  /// when there is one and nothing is said, else the published one.
  async function graph(id, which) {
    const pipeline = await one(id);
    if (!pipeline) return GONE;
    const row = which ? await versionRow(id, which) : (await versionRow(id, 'draft')) || (await versionRow(id, 'published'));
    if (!row) return no(404, 'version_not_found', `${pipeline.name} has no such version.`);
    return { ok: true, graph: await graphResult(pipeline, row) };
  }

  /// Every version of [id], the newest first.
  async function versions(id) {
    const pipeline = await one(id);
    if (!pipeline) return GONE;
    const rows = await all(
      `SELECT id, version, status, revision, created_at, published_at FROM stage_pipeline_versions
        WHERE pipeline_id = ? ORDER BY version DESC`,
      [id],
    );
    return {
      ok: true,
      versions: rows.map((row) => ({
        versionId: Number(row.id),
        version: Number(row.version),
        status: row.status,
        revision: Number(row.revision),
        createdAt: row.created_at,
        publishedAt: row.published_at || null,
      })),
    };
  }

  /// The draft of [id] to change: the one there is, or the next version made
  /// as a copy of the published one (Start then End when there is none). A
  /// published version itself is never changed.
  async function startDraft(id, { userId = null } = {}) {
    const pipeline = await one(id);
    if (!pipeline) return GONE;
    const there = await versionRow(id, 'draft');
    if (there) return { ok: true, created: false, graph: await graphResult(pipeline, there) };
    const made = await withSavepoint(run, 'pipeline_draft', async () => {
      const published = await versionRow(id, 'published');
      const added = await run(
        `INSERT INTO stage_pipeline_versions (pipeline_id, version, status, created_by, created_at)
         VALUES (?, ?, 'draft', ?, ?)`,
        [id, await nextVersion(id), userId, now()],
      );
      const draftId = added.lastID;
      if (!published) {
        await graphs.writeGraph(run, draftId, BLANK);
        return { ok: true };
      }
      for (const [table, columns] of [
        ['stage_pipeline_nodes', 'node_key, position, kind, stage_id, label, decided_when, icon, note, notify_after_s'],
        ['stage_pipeline_lines', 'from_key, to_key, position, label, back, most_times'],
        ['stage_pipeline_node_uses', 'node_key, position, kind, ref_id, name'],
      ]) {
        await run(
          `INSERT INTO ${table} (version_id, ${columns}) SELECT ?, ${columns} FROM ${table} WHERE version_id = ?`,
          [draftId, published.id],
        );
      }
      return { ok: true };
    });
    if (!made.ok) return made;
    return { ok: true, created: true, graph: await graphResult(pipeline, await versionRow(id, 'draft')) };
  }

  /// Replaces the draft of [id] with [body]'s nodes and lines, making the
  /// draft if there is none. Kept even when it breaks rules: every one it
  /// breaks is answered, for the builder to mark.
  async function saveDraft(id, body = {}, { userId = null } = {}) {
    const pipeline = await one(id);
    if (!pipeline) return GONE;
    const parsed = graphs.parse(body);
    if (!parsed.ok) return parsed;
    const draft = await versionRow(id, 'draft');
    if (staleDraft(draft, body.expectedRevision)) return STALE(pipeline.name);
    const wrote = await withSavepoint(run, 'pipeline_draft', () => writeDraft(id, parsed, draft, userId));
    if (!wrote.ok) return wrote;
    return { ok: true, graph: await graphResult(pipeline, await versionRow(id, 'draft')) };
  }

  /// Throws the draft of [id] away. The published version stays as it is.
  async function discardDraft(id) {
    const pipeline = await one(id);
    if (!pipeline) return GONE;
    const draft = await versionRow(id, 'draft');
    if (!draft) return no(404, 'draft_not_found', `${pipeline.name} has no draft.`);
    await withSavepoint(run, 'pipeline_discard', async () => {
      for (const table of ['stage_pipeline_node_uses', 'stage_pipeline_lines', 'stage_pipeline_nodes']) {
        await run(`DELETE FROM ${table} WHERE version_id = ?`, [draft.id]);
      }
      await run('DELETE FROM stage_pipeline_versions WHERE id = ?', [draft.id]);
      return { ok: true };
    });
    return { ok: true, pipeline: await one(id) };
  }

  /// Publishes the draft of [id]: every rule checked, each one broken named.
  /// The version published before it is retired, never deleted. The one new
  /// orders use must stay one they can go through (doc 21 P4 lifts this).
  async function publish(id, { expectedRevision } = {}, { userId = null } = {}) {
    const before = await one(id);
    if (!before) return GONE;
    const draft = await versionRow(id, 'draft');
    if (!draft) return no(404, 'draft_not_found', `${before.name} has no draft to publish.`);
    if (staleDraft(draft, expectedRevision)) return STALE(before.name);
    const drawn = (await graphsOf([Number(draft.id)])).get(Number(draft.id));
    const problems = graphs.check(drawn);
    if (problems.length) {
      return no(
        422,
        'pipeline_invalid',
        `${before.name} cannot be published yet: ${problems.length === 1 ? problems[0].message : `${problems.length} things need fixing.`}`,
        { problems },
      );
    }
    if (before.isDefault && !graphs.takesOrders(drawn)) {
      return no(
        409,
        'pipeline_default_for_orders',
        `${before.name} is the one new orders use, and an order cannot go through this drawing from its Start to its End past a stage. Make another pipeline the default first.`,
      );
    }
    await withSavepoint(run, 'pipeline_publish', async () => {
      const stamp = now();
      await run(
        "UPDATE stage_pipeline_versions SET status = 'retired' WHERE pipeline_id = ? AND status = 'published'",
        [id],
      );
      await run(
        "UPDATE stage_pipeline_versions SET status = 'published', published_at = ?, published_by = ? WHERE id = ?",
        [stamp, userId, draft.id],
      );
      await run('UPDATE stage_pipelines SET updated_at = ? WHERE id = ?', [stamp, id]);
      return { ok: true };
    });
    const pipeline = await one(id);
    return { ok: true, pipeline, before, graph: await graphResult(pipeline, await versionRow(id, 'published')) };
  }

  /// Makes a pipeline as a draft to be drawn: [nodes] and [lines] when given,
  /// else Start then End. Nothing is published until it is.
  async function createGraph({ name, nodes, lines } = {}, { userId = null } = {}) {
    const clean = tidy(name);
    const refused = await nameRefusal(clean);
    if (refused) return refused;
    const parsed = nodes === undefined && lines === undefined ? { ok: true, ...BLANK } : graphs.parse({ nodes, lines });
    if (!parsed.ok) return parsed;
    const made = await withSavepoint(run, 'pipeline_graph', async () => {
      const stamp = now();
      const added = await run(
        'INSERT INTO stage_pipelines (name, created_by, created_at, updated_at) VALUES (?, ?, ?, ?)',
        [clean, userId, stamp, stamp],
      );
      const wrote = await writeDraft(added.lastID, parsed, null, userId);
      return wrote.ok ? { ok: true, pipelineId: added.lastID } : wrote;
    });
    if (!made.ok) return made;
    const pipeline = await one(made.pipelineId);
    return {
      ok: true,
      created: true,
      pipeline,
      graph: await graphResult(pipeline, await versionRow(made.pipelineId, 'draft')),
    };
  }

  /// Renames [id], and only that: no version is made.
  async function rename(id, { name } = {}) {
    const before = await one(id);
    if (!before) return GONE;
    const clean = tidy(name);
    const refused = await nameRefusal(clean, id);
    if (refused) return refused;
    await run('UPDATE stage_pipelines SET name = ?, updated_at = ? WHERE id = ?', [clean, now(), id]);
    return { ok: true, pipeline: await one(id), before };
  }

  return {
    list,
    forOrder,
    versionGraph,
    piecesGoOnInLots,
    save,
    retire,
    makeDefault,
    graph,
    versions,
    startDraft,
    saveDraft,
    discardDraft,
    publish,
    createGraph,
    rename,
  };
};

module.exports.STANDARD = STANDARD;
module.exports.MOST_OPTIONS = MOST_OPTIONS;
