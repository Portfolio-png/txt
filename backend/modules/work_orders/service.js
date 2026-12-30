'use strict';

// ---------------------------------------------------------------------------
// CNC Work Orders domain logic (Doc 19 Milestone 3).
//
// Injected `{ get, all, run, desk, now }` so all database and cross-module
// interactions stay strictly inside module boundaries.
// ---------------------------------------------------------------------------

const { withSavepoint } = require('../../kernel/db-kit');
const {
  MATERIAL, MATERIAL_FROM, changedBy, createJobPipeline, landingAt, machineOfPlaces, rowToStageDto, stageAt,
} = require('./pipeline');
const { createJobScrap, rowToScrapDto, standing } = require('./scrap');
const { createNodeReports } = require('./reports');
const { createNodeNotes } = require('./notes');
const { createWeek } = require('./week');
const { createOrderFiles, isStored } = require('./files');
const { createBenches } = require('./benches');
const { createLots, lotsDto } = require('./lots');
const { createTracking } = require('./tracking');
const { createAlerts } = require('./alerts');

const WORK_ORDER_STATUSES = Object.freeze([
  'queued',
  'in_progress',
  'paused',
  'done',
  'dispatched',
  'cancelled',
]);

function refusal(statusCode, code, message, extra = {}) {
  const err = new Error(message);
  err.statusCode = statusCode;
  err.code = code;
  Object.assign(err, extra);
  return err;
}

function parseIntSafe(value, fallback = null) {
  if (value === null || value === undefined || value === '') return fallback;
  const n = Number.parseInt(String(value), 10);
  return Number.isFinite(n) ? n : fallback;
}

/// What one machine holds of a job.
function rowToMachineDto(row) {
  return {
    machineId: Number(row.machine_id),
    machineName: row.machine_name || '',
    quantity: Number(row.quantity_pcs || 0),
    completedQty: Number(row.completed_qty || 0),
    scrapQty: Number(row.scrap_qty || 0),
    status: row.status || 'queued',
    startedAt: row.started_at || null,
    completedAt: row.completed_at || null,
    // The stage of its pipeline the pieces were handed out at, on a job kept
    // as lots (doc 21 P4); '' otherwise.
    nodeKey: row.node_key || '',
    // The rework pass of the pieces it holds there (doc 22 S2): 0 the first time.
    pass: Number(row.pass || 0),
  };
}

const sum = (rows, column) => rows.reduce((total, row) => total + Number(row[column] || 0), 0);

/// Pieces of a job no machine holds and nobody has made. Pieces recorded with
/// no machine named are made, so they are not left to hand out either.
function leftToHandOut(row, held) {
  const madeOffMachine = Math.max(0, Number(row.completed_qty || 0) - sum(held, 'completed_qty'));
  return Math.max(0, Number(row.target_qty || 0) - sum(held, 'quantity_pcs') - madeOffMachine);
}

function rowToWorkOrderDto(row, held = [], stages = [], scrap = [], moves = [], takes = [], names = new Map()) {
  const lots = Number(row.pipeline_lots || 0) === 1;
  return {
    id: Number(row.id),
    woNo: row.wo_no,
    orderItemId: Number(row.order_item_id),
    orderNo: row.order_no || '',
    quoteId: row.quote_id != null ? Number(row.quote_id) : null,
    quoteLineId: row.quote_line_id != null ? Number(row.quote_line_id) : null,
    itemId: Number(row.item_id),
    itemName: row.item_name || '',
    cadFileKey: row.cad_file_key || '',
    cadFileName: row.cad_file_name || '',
    clientId: row.client_id != null ? Number(row.client_id) : null,
    clientName: row.client_name || '',
    machineId: row.machine_id != null ? Number(row.machine_id) : null,
    machineName: row.machine_name || '',
    machines: held.map(rowToMachineDto),
    pipelineId: row.pipeline_id != null ? Number(row.pipeline_id) : null,
    pipelineVersionId: row.pipeline_version_id != null ? Number(row.pipeline_version_id) : null,
    pipelineVersion: row.pipeline_version != null ? Number(row.pipeline_version) : null,
    pipelineName: row.pipeline_name || '',
    // Where the pieces are, for a job whose pipeline splits or decides on
    // the floor (doc 21 P4); null for one that goes one stage at a time.
    lots: lots ? lotsDto(moves, held, takes, names) : null,
    stages: stages.map(rowToStageDto),
    scrap: standing(scrap).map(rowToScrapDto),
    stepSeq: Number(row.step_seq || 1),
    stageName: row.stage_name || 'CNC Machining',
    status: row.status || 'queued',
    targetQty: Number(row.target_qty || 1),
    completedQty: Number(row.completed_qty || 0),
    scrapQty: Number(row.scrap_qty || 0),
    dispatchedQty: Number(row.dispatched_qty || 0),
    priority: Number(row.priority || 0),
    scheduledStart: row.scheduled_start || null,
    startedAt: row.started_at || null,
    completedAt: row.completed_at || null,
    challanId: row.challan_id != null ? Number(row.challan_id) : null,
    challanNo: row.challan_no || '',
    notes: row.notes || '',
    programFileKey: row.program_file_key || '',
    programFileName: row.program_file_name || '',
    poNumber: row.po_number || '',
    poDate: row.po_date || null,
    createdBy: row.created_by != null ? Number(row.created_by) : null,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

/// A calendar date as the customer's PO carries it: YYYY-MM-DD, a real day.
/// Null for none; a refusal for anything else, so a typo is not stored.
function normalizePoDate(value) {
  if (value === null || value === undefined || String(value).trim() === '') return null;
  const text = String(value).trim().slice(0, 10);
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(text);
  const day = m ? new Date(Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]))) : null;
  if (!day || day.toISOString().slice(0, 10) !== text) {
    throw refusal(400, 'po_date_invalid', 'The PO date is not a date: give it as year-month-day.');
  }
  return text;
}

function rowToLogDto(row) {
  let payload = {};
  try {
    payload = row.payload_json ? JSON.parse(row.payload_json) : {};
  } catch (_) {}
  return {
    id: Number(row.id),
    workOrderId: Number(row.work_order_id),
    eventType: row.event_type,
    deltaCompleted: Number(row.delta_completed || 0),
    deltaScrap: Number(row.delta_scrap || 0),
    note: row.note || '',
    payload,
    actorUserId: row.actor_user_id != null ? Number(row.actor_user_id) : null,
    createdAt: row.created_at,
  };
}

function createWorkOrdersService({ get, all, run, desk, now = () => new Date().toISOString() }) {
  async function nextWoNo() {
    const year = now().slice(0, 4);
    const prefix = `WO-${year}-`;
    const row = await get(
      `SELECT wo_no FROM work_orders WHERE wo_no LIKE ? ORDER BY id DESC LIMIT 1`,
      [`${prefix}%`],
    );
    const tail = row?.wo_no ? parseInt(String(row.wo_no).slice(prefix.length), 10) : 0;
    const next = (Number.isFinite(tail) ? tail : 0) + 1;
    return `${prefix}${String(next).padStart(4, '0')}`;
  }

  async function appendLog(workOrderId, {
    eventType,
    deltaCompleted = 0,
    deltaScrap = 0,
    note = '',
    payload = {},
    actorUserId = null,
    stamp = now(),
  }) {
    await run(
      `INSERT INTO work_order_logs
       (work_order_id, event_type, delta_completed, delta_scrap, note, payload_json, actor_user_id, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
      [
        workOrderId,
        eventType,
        deltaCompleted,
        deltaScrap,
        String(note || ''),
        JSON.stringify(payload || {}),
        actorUserId ?? null,
        stamp,
      ],
    );
  }

  const pipelines = createJobPipeline({ all, run, appendLog });
  const scraps = createJobScrap({ get, all, run, appendLog, refusal });
  const reports = createNodeReports({ get, all, run, refusal });
  const notes = createNodeNotes({ get, all, run, refusal });
  const orderFiles = createOrderFiles({ get, all, run, refusal, now });
  const benches = createBenches({ get, all, run, refusal, now });
  const lots = createLots({ get, all, run, desk, appendLog, refusal, now, followMachines });
  const tracking = createTracking({ all, desk, refusal, now });
  const week = createWeek({ all, get, desk, now });
  const alerts = createAlerts({ get, all, run, desk, refusal, now });
  const movesOf = (woId) => all('SELECT * FROM work_order_moves WHERE work_order_id = ? ORDER BY id', [woId]);
  const isLots = (row) => Number(row?.pipeline_lots || 0) === 1;
  const refuseLots = (row, doing) => {
    if (isLots(row)) {
      throw refusal(409, 'job_moves_by_pieces',
        `${row.item_name || 'This part'} is divided on the floor: ${doing} at each stage on the order's drawing or the Shop Floor.`);
    }
  };

  /// Orders taken one stage at a time before every CNC order kept its pieces
  /// step by step (2026-12-28) go on in parts too, from the first time they
  /// are read (owner, 2026-12-29): [lots.convert] puts their pieces where they
  /// stand. Only open ones, on a pipeline drawn, on a server whose orders keep
  /// pieces step by step. [woId] limits it to one order.
  async function piecesGoOnForOld(woId = null) {
    const old = await all(
      `SELECT * FROM work_orders
        WHERE COALESCE(pipeline_lots, 0) = 0 AND pipeline_version_id IS NOT NULL
          AND status NOT IN ('done', 'dispatched', 'cancelled') ${woId != null ? 'AND id = ?' : ''}`,
      woId != null ? [woId] : [],
    );
    if (!old.length) return;
    const res = await desk.ask('process_routes.pipelines.piecesGoOn', {}).catch(() => null);
    if (!res?.lots) return;
    for (const row of old) await lots.convert(row).catch(() => false);
  }

  /// Starts a job's pipeline: one kept as lots has its pieces come in at the
  /// Start; any other is put at its first stage.
  async function startJob(woId, { by = 'order_saved', actorUserId = null, stamp }) {
    const row = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
    if (isLots(row)) return lots.enter(row, { actorUserId, stamp });
    return pipelines.moveTo(woId, 1, { by, actorUserId, stamp });
  }

  /// A job as it is sent: with who holds its pieces, where its pipeline is and
  /// what scrap it made.
  const dtoOf = async (row) => {
    const woId = Number(row.id);
    const lotsToo = isLots(row);
    const moves = lotsToo ? await movesOf(woId) : [];
    return rowToWorkOrderDto(
      row, await heldOf(woId), await pipelines.stagesOf(woId), await scraps.scrapOf(woId),
      moves,
      lotsToo ? await all('SELECT * FROM work_order_takes WHERE work_order_id = ? ORDER BY id', [woId]) : [],
      await userNames(moves),
    );
  };

  async function listWorkOrders({ status, machineId, orderNo, search } = {}) {
    const where = [];
    const params = [];
    if (status && WORK_ORDER_STATUSES.includes(String(status))) {
      where.push('status = ?');
      params.push(String(status));
    }
    if (machineId !== undefined && machineId !== null && machineId !== '') {
      const mId = parseIntSafe(machineId);
      if (mId != null) {
        where.push(
          'EXISTS (SELECT 1 FROM work_order_machines m WHERE m.work_order_id = work_orders.id AND m.machine_id = ?)',
        );
        params.push(mId);
      }
    }
    if (orderNo && String(orderNo).trim()) {
      where.push('order_no = ?');
      params.push(String(orderNo).trim());
    }
    if (search && String(search).trim()) {
      const q = `%${String(search).trim().toLowerCase()}%`;
      where.push(
        '(LOWER(wo_no) LIKE ? OR LOWER(order_no) LIKE ? OR LOWER(item_name) LIKE ? OR LOWER(client_name) LIKE ? OR LOWER(machine_name) LIKE ?)',
      );
      params.push(q, q, q, q, q);
    }
    const sqlWhere = where.length ? `WHERE ${where.join(' AND ')}` : '';
    await piecesGoOnForOld();
    const rows = await all(
      `SELECT * FROM work_orders ${sqlWhere}
       ORDER BY priority DESC, datetime(updated_at) DESC, id DESC`,
      params,
    );
    const perJob = async (table, orderBy) => {
      const byJob = new Map();
      for (const one of await all(
        `SELECT * FROM ${table}
          WHERE work_order_id IN (SELECT id FROM work_orders ${sqlWhere})
          ORDER BY ${orderBy}`,
        params,
      )) {
        const key = Number(one.work_order_id);
        if (!byJob.has(key)) byJob.set(key, []);
        byJob.get(key).push(one);
      }
      return byJob;
    };
    const held = await perJob('work_order_machines', 'id ASC');
    const stages = await perJob('work_order_stages', 'seq ASC');
    const scrap = await perJob('work_order_scrap', 'id ASC');
    const anyLots = rows.some(isLots);
    const moves = anyLots ? await perJob('work_order_moves', 'id ASC') : new Map();
    const takes = anyLots ? await perJob('work_order_takes', 'id ASC') : new Map();
    const names = await userNames(...moves.values());
    return rows.map((row) => {
      const key = Number(row.id);
      return rowToWorkOrderDto(
        row, held.get(key) || [], stages.get(key) || [], scrap.get(key) || [], moves.get(key) || [],
        takes.get(key) || [], names,
      );
    });
  }

  /// Who did what on the floor, by user id: the days of a stage say it.
  /// Asked of accounts at the kernel desk, for the people on [moveSets].
  const userNames = async (...moveSets) => {
    const ids = [...new Set(moveSets.flat().map((move) => move.actor_id).filter((one) => one != null).map(Number))];
    if (!ids.length) return new Map();
    const res = await desk.ask('accounts.users.byIds', { ids }).catch(() => null);
    return new Map((res?.rows || []).map((user) => [Number(user.id), user.name || '']));
  };

  const heldOf = (woId) =>
    all('SELECT * FROM work_order_machines WHERE work_order_id = ? ORDER BY id ASC', [woId]);

  async function getWorkOrder(id) {
    const woId = parseIntSafe(id);
    if (!woId || woId <= 0) return null;
    await piecesGoOnForOld(woId);
    const row = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
    if (!row) return null;
    const logs = await all(
      'SELECT * FROM work_order_logs WHERE work_order_id = ? ORDER BY id DESC LIMIT 100',
      [woId],
    );
    // Who did each thing, by name: what happened to an order reads as a
    // journal (doc 22, "Version 1": "Done by Ramesh").
    const ids = [...new Set(logs.map((log) => log.actor_user_id).filter((id) => id != null).map(Number))];
    const names = ids.length
      ? new Map((await desk.ask('accounts.users.byIds', { ids })).rows.map((user) => [Number(user.id), user.name]))
      : new Map();
    return {
      ...(await dtoOf(row)),
      logs: logs.map((log) => ({ ...rowToLogDto(log), actorName: names.get(Number(log.actor_user_id)) || '' })),
    };
  }

  async function openWorkOrder(id, doing) {
    const woId = parseIntSafe(id);
    if (woId) await piecesGoOnForOld(woId);
    const row = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
    if (!row) throw refusal(404, 'work_order_not_found', 'Work order not found.');
    if (row.status === 'dispatched' || row.status === 'cancelled') {
      throw refusal(409, 'work_order_locked', `Cannot ${doing} a ${row.status} work order.`);
    }
    return row;
  }

  /// The job's own machine columns, read off the rows that say which machine
  /// holds what: the one machine, or every name when there are several.
  async function followMachines(woId, stamp) {
    // A machine holding pieces at two stages of a job is named once.
    const held = [...new Map((await heldOf(woId)).map((one) => [Number(one.machine_id), one])).values()];
    await run('UPDATE work_orders SET machine_id = ?, machine_name = ?, updated_at = ? WHERE id = ?', [
      held.length === 1 ? Number(held[0].machine_id) : null,
      held.map((one) => one.machine_name).filter(Boolean).join(', '),
      stamp,
      woId,
    ]);
  }

  /// Writes how many pieces of a job one machine holds. The caller has checked
  /// the rest; that no piece is held twice is checked again in the statement
  /// itself, so two people handing out the last pieces cannot both succeed.
  async function writeHeld(row, machine, quantity, { actorUserId, stamp }) {
    const woId = Number(row.id);
    const before = await get(
      "SELECT * FROM work_order_machines WHERE work_order_id = ? AND machine_id = ? AND node_key = ''",
      [woId, machine.id],
    );
    const from = Number(before?.quantity_pcs || 0);
    const made = Number(before?.completed_qty || 0);
    if (before && quantity === from) return;
    if (quantity === 0 && made === 0) {
      await run("DELETE FROM work_order_machines WHERE work_order_id = ? AND machine_id = ? AND node_key = ''", [woId, machine.id]);
    } else {
      const status =
        made >= quantity ? 'done' : before && before.status !== 'done' ? before.status : made > 0 ? 'in_progress' : 'queued';
      const written = await run(
        `INSERT INTO work_order_machines
           (work_order_id, machine_id, machine_name, quantity_pcs, status, created_by, created_at, updated_at)
         SELECT w.id, ?, ?, ?, ?, ?, ?, ?
           FROM work_orders w
          WHERE w.id = ?
            AND (? <= ? OR ? + (
              SELECT COALESCE(SUM(m.quantity_pcs), 0) - COALESCE(SUM(m.completed_qty), 0)
                FROM work_order_machines m WHERE m.work_order_id = w.id AND m.machine_id <> ?
            ) + w.completed_qty - ? <= w.target_qty)
         ON CONFLICT (work_order_id, machine_id, node_key, pass) DO UPDATE SET
           machine_name = excluded.machine_name,
           quantity_pcs = excluded.quantity_pcs,
           status = excluded.status,
           completed_at = CASE WHEN excluded.status = 'done'
             THEN COALESCE(work_order_machines.completed_at, excluded.updated_at) ELSE NULL END,
           updated_at = excluded.updated_at`,
        [machine.id, machine.name, quantity, status, actorUserId ?? null, stamp, stamp, woId,
          quantity, from, quantity, machine.id, made],
      );
      if (!written.changes) {
        throw refusal(409, 'not_enough_left', 'Those pieces were just handed to another machine.');
      }
    }
    await appendLog(woId, {
      eventType: quantity > from ? 'machine_assigned' : 'machine_released',
      note:
        quantity > from
          ? `${quantity - from} pcs to ${machine.name}`
          : `${from - quantity} pcs taken back from ${machine.name}`,
      payload: { machineId: machine.id, machineName: machine.name, fromQty: from, toQty: quantity },
      actorUserId,
      stamp,
    });
  }

  /// How many pieces of a job a machine is to hold. Said as the number it
  /// holds afterwards, not as a change, so the same request twice is once.
  /// 0 takes back what it has not made.
  async function setMachinePieces(id, { machineId, quantity, nodeKey, pass = 0 }, { actorUserId = null } = {}) {
    const row = await openWorkOrder(id, 'hand out');
    const woId = Number(row.id);
    const wanted = parseIntSafe(quantity);
    if (wanted === null || wanted < 0 || String(quantity).trim() !== String(wanted)) {
      throw refusal(400, 'quantity_invalid', 'The number of pieces is a whole number.');
    }
    const mId = parseIntSafe(machineId);
    // A job kept as lots hands out each stage's pieces on their own (owner,
    // 2026-12-19: "hand out per stage").
    if (isLots(row)) {
      if (!nodeKey) throw refusal(400, 'node_required', 'Say which stage\'s pieces the machine takes.');
      const mine = (await heldOf(woId)).find(
        (one) => Number(one.machine_id) === mId && one.node_key === String(nodeKey) && Number(one.pass || 0) === Number(pass || 0),
      );
      let name = mine?.machine_name || '';
      if (wanted > Number(mine?.quantity_pcs || 0)) {
        const mRes = await desk.ask('machines.get', { id: mId }).catch(() => null);
        if (!mRes?.ok || !mRes.machine) throw refusal(400, 'machine_invalid', 'That machine is not available.');
        name = String(mRes.machine.name || name);
        refuseMachineDown(mRes.machine, name);
      } else if (!mine) {
        return getWorkOrder(woId);
      }
      await lots.handOut(row, { machine: { id: mId, name }, quantity: wanted, nodeKey: String(nodeKey), pass }, { actorUserId });
      return getWorkOrder(woId);
    }
    const held = await heldOf(woId);
    const mine = held.find((one) => Number(one.machine_id) === mId);
    const holds = Number(mine?.quantity_pcs || 0);
    let name = mine?.machine_name || '';
    if (wanted > holds) {
      const mRes = await desk.ask('machines.get', { id: mId }).catch(() => null);
      if (!mRes?.ok || !mRes.machine) {
        throw refusal(400, 'machine_invalid', 'That machine is not available.');
      }
      name = String(mRes.machine.name || name);
      refuseMachineDown(mRes.machine, name);
      const most = holds + leftToHandOut(row, held);
      if (wanted > most) {
        throw refusal(
          409,
          'not_enough_left',
          most === holds
            ? `Every piece of ${row.item_name || 'this part'} is already handed out.`
            : `Only ${most - holds} more pieces of ${row.item_name || 'this part'} are left to hand out.`,
        );
      }
    } else if (!mine) {
      return getWorkOrder(woId);
    }
    const made = Number(mine?.completed_qty || 0);
    if (wanted < made) {
      throw refusal(
        409,
        'already_made',
        `${name} has already made ${made} pieces of ${row.item_name || 'this part'}, so it cannot hold fewer than ${made}.`,
      );
    }
    const stamp = now();
    await withSavepoint(run, 'hand_out', async () => {
      await writeHeld(row, { id: mId, name }, wanted, { actorUserId, stamp });
      await followMachines(woId, stamp);
    });
    return getWorkOrder(woId);
  }

  /// The pipeline an order asked for, or the one orders use when it asked for
  /// none, as the stages a job goes through: each main node is the node under
  /// it [choices] names, the first when none is.
  /// [pipelineVersionId] is the published version the order was written
  /// on, when it says one: a version published since may have other ways, so
  /// the order is refused rather than taken on what nobody looked at.
  async function pipelineFor(pipelineId, choices, pipelineVersionId = null) {
    if (choices !== undefined && choices !== null && !Array.isArray(choices)) {
      throw refusal(400, 'stage_choices_invalid', 'Which way each main stage goes is a list.');
    }
    const said = (choices || []).map((one) => ({
      groupStageId: parseIntSafe(one?.groupStageId) ?? 0,
      stageId: parseIntSafe(one?.stageId) ?? 0,
    }));
    // The stages it goes through on the published version: at each decision
    // made when the order is taken, the way chosen (doc 21 P3).
    const { pipeline } = await desk.ask('process_routes.pipelines.forOrder', {
      pipelineId: parseIntSafe(pipelineId),
      choices: said,
    });
    if (!pipeline) {
      throw refusal(400, 'pipeline_invalid', 'That pipeline is not there any more. Choose another.');
    }
    const wanted = parseIntSafe(pipelineVersionId);
    if (wanted && pipeline.versionId && wanted !== Number(pipeline.versionId)) {
      throw refusal(
        409,
        'pipeline_changed',
        `${pipeline.name} was published again (v${pipeline.version}) while this order was written. Look at its stages again.`,
      );
    }
    // One with nothing published has no stages to give. One drawn with a
    // split or a decision on the floor is taken: its pieces are kept as lots
    // at each node (doc 21 P4).
    if (pipeline.refused === 'choice') {
      throw refusal(400, 'stage_choice_invalid', 'That way is not under a main stage of this pipeline.');
    }
    if (pipeline.refused || !pipeline.stages.length) {
      throw refusal(
        409,
        'pipeline_not_for_orders',
        pipeline.refused === 'none' || !pipeline.stages.length
          ? `${pipeline.name} has nothing published yet. Choose another.`
          : `Orders cannot go through ${pipeline.name}: it does not lead to its End. Choose another.`,
      );
    }
    return { ...pipeline, stages: pipeline.stages.map(({ options: _, ...stage }) => stage) };
  }

  /// The pipeline an earlier job was given, as it has it now, and the stages it
  /// leaves out (owner, 2026-12-14: an order's pipeline is kept "according to
  /// the order ID", to be chosen again "rather than manually unchecking every
  /// node"). The job's own copy is read: the pipeline it came from may have
  /// been changed or deleted since.
  async function pipelineOfJob(workOrderId) {
    const id = parseIntSafe(workOrderId);
    const row = await get(
      'SELECT pipeline_id, pipeline_name, pipeline_version_id, pipeline_version, pipeline_lots FROM work_orders WHERE id = ?',
      [id],
    );
    const stages = row ? (await pipelines.stagesOf(id)).map(rowToStageDto) : [];
    if (!stages.length) {
      throw refusal(400, 'pipeline_invalid', 'That order has no pipeline any more. Choose another.');
    }
    return {
      id: row.pipeline_id,
      name: row.pipeline_name,
      versionId: row.pipeline_version_id ?? null,
      version: row.pipeline_version ?? null,
      lots: Number(row.pipeline_lots || 0) === 1,
      stages,
      skipped: stages.filter((stage) => stage.status === 'skipped').map((stage) => stage.stageId),
    };
  }

  /// Whether [raw] says a way of its own: a pipeline, an earlier order's, the
  /// stages it leaves out, or where they are done.
  function namesOwnWay(raw) {
    return ['pipelineId', 'pipelineFromWorkOrderId', 'skipStageIds', 'stagePlaces', 'stageChoices', 'pipelineVersionId'].some(
      (key) => raw[key] !== undefined && raw[key] !== null,
    );
  }

  /// The way [raw] goes: the same as an earlier order's, with its stages left
  /// out unless others are named, or one of the pipelines (the default when
  /// none is named); what it leaves out; where each stage is done; and the
  /// machine its cutting stage has. A refusal starts with [where].
  async function readWay(raw, where = '') {
    try {
      // An earlier order's stages are the way it already chose.
      const pipeline = raw.pipelineFromWorkOrderId
        ? await pipelineOfJob(raw.pipelineFromWorkOrderId)
        : await pipelineFor(raw.pipelineId, raw.stageChoices, raw.pipelineVersionId);
      const skip = readSkipped(raw.skipStageIds ?? pipeline.skipped, pipeline.stages);
      const places = await readPlaces(raw.stagePlaces, pipeline.stages, skip);
      return { pipeline, skip, places, cutOn: machineOfPlaces(pipeline.stages, places) };
    } catch (error) {
      if (where && error?.statusCode && typeof error.message === 'string') {
        error.message = `${where}${error.message}`;
      }
      throw error;
    }
  }

  /// The stages to leave out, as ids. An order goes through one at least.
  function readSkipped(stageIds, stages) {
    const skip = new Set((Array.isArray(stageIds) ? stageIds : []).map((id) => parseIntSafe(id)));
    if (stages.every((stage) => skip.has(Number(stage.stageId ?? stage.stage_id)))) {
      throw refusal(400, 'stages_none_left', 'Keep at least one stage.');
    }
    return skip;
  }

  /// Where the stages of an order are done, by stage id: each a machine, a
  /// bench, both or neither; the one the material comes in at, who brings it.
  /// A stage left out is done nowhere.
  async function readPlaces(raw, stages, skip) {
    const places = new Map();
    if (raw === undefined || raw === null) return places;
    if (!Array.isArray(raw)) throw refusal(400, 'stage_places_invalid', 'Where the stages are done is a list.');
    for (const one of raw) {
      const stageId = parseIntSafe(one?.stageId);
      const stage = stages.find((s) => Number(s.stageId) === stageId);
      if (!stage) throw refusal(400, 'stage_invalid', 'That stage is not in this order\'s pipeline.');
      if (skip.has(stageId)) continue;
      const materialFrom = String(one.materialFrom || '');
      if (materialFrom && !Object.hasOwn(MATERIAL_FROM, materialFrom)) {
        throw refusal(400, 'material_from_invalid', `${stage.name}: the material is the shop's own or the client's.`);
      }
      if (MATERIAL.has(stage.code)) {
        if (one.machineId || one.benchId) {
          throw refusal(400, 'stage_takes_material', `${stage.name} says who brings the material, not a machine or a bench.`);
        }
        if (materialFrom) places.set(stageId, { materialFrom });
        continue;
      }
      if (materialFrom) {
        throw refusal(400, 'stage_takes_no_material', `${stage.name} is not where the material comes in.`);
      }
      const place = {};
      const machineId = parseIntSafe(one.machineId);
      if (machineId) {
        const res = await desk.ask('machines.get', { id: machineId }).catch(() => null);
        if (!res?.ok || !res.machine) {
          throw refusal(400, 'machine_invalid', `${stage.name}: that machine is not available.`);
        }
        const name = String(res.machine.name || '');
        refuseMachineDown(res.machine, name);
        Object.assign(place, { machineId, machineName: name });
      }
      const benchId = parseIntSafe(one.benchId);
      if (benchId) {
        const bench = await benches.there(benchId);
        if (!bench) throw refusal(400, 'bench_not_found', `${stage.name}: that bench is not there any more.`);
        Object.assign(place, { benchId, benchName: bench.name });
      }
      if (machineId || benchId) places.set(stageId, place);
    }
    return places;
  }

  function refuseMachineDown(machine, name) {
    if (!machine.status || machine.status === 'active') return;
    throw refusal(
      409,
      'machine_not_available',
      `${name} is ${machine.status === 'maintenance' ? 'under maintenance' : 'decommissioned'}, so it cannot be given work.`,
    );
  }

  /// `pipeline` is the stages the job goes through, without the ones in
  /// `skip`, each done where `places` says; with `start` it is at the first of
  /// them from the moment it is made.
  async function createWorkOrder(body, { actorUserId = null, pipeline = null, skip, places, start = false } = {}) {
    const orderItemId = parseIntSafe(body.orderItemId);
    if (!orderItemId || orderItemId <= 0) {
      throw refusal(400, 'order_item_required', 'orderItemId is required.');
    }
    const itemId = parseIntSafe(body.itemId);
    if (!itemId || itemId <= 0) {
      throw refusal(400, 'item_required', 'itemId is required.');
    }
    const stepSeq = Math.max(1, parseIntSafe(body.stepSeq, 1));
    const existing = await get(
      'SELECT * FROM work_orders WHERE order_item_id = ? AND step_seq = ?',
      [orderItemId, stepSeq],
    );
    if (existing) return dtoOf(existing);

    const machineId = parseIntSafe(body.machineId);
    let machineName = String(body.machineName || '').trim();
    if (machineId && !machineName) {
      const mRes = await desk.ask('machines.get', { id: machineId });
      if (mRes?.ok && mRes.machine) machineName = String(mRes.machine.name || '');
    }

    const stamp = now();
    const woNo = await nextWoNo();
    const targetQty = Math.max(1, parseIntSafe(body.targetQty, 1));
    const insert = await run(
      `INSERT INTO work_orders (
        wo_no, order_item_id, order_no, quote_id, quote_line_id,
        item_id, item_name, cad_file_key, cad_file_name,
        client_id, client_name, machine_id, machine_name,
        step_seq, stage_name, status, target_qty, completed_qty, scrap_qty, dispatched_qty,
        priority, scheduled_start, notes,
        program_file_key, program_file_name, po_number, po_date,
        created_by, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'queued', ?, 0, 0, 0, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [
        woNo,
        orderItemId,
        String(body.orderNo || ''),
        parseIntSafe(body.quoteId),
        parseIntSafe(body.quoteLineId),
        itemId,
        String(body.itemName || ''),
        String(body.cadFileKey || ''),
        String(body.cadFileName || ''),
        parseIntSafe(body.clientId),
        String(body.clientName || ''),
        machineId,
        machineName,
        stepSeq,
        String(body.stageName || 'CNC Machining').trim() || 'CNC Machining',
        targetQty,
        parseIntSafe(body.priority, 0),
        body.scheduledStart || null,
        String(body.notes || ''),
        String(body.programFileKey || ''),
        String(body.programFileName || ''),
        String(body.poNumber || '').trim(),
        normalizePoDate(body.poDate),
        actorUserId ?? null,
        stamp,
        stamp,
      ],
    );
    const createdId = insert.lastID;
    // A job kept as lots hands out each stage's pieces when they get there.
    if (machineId && !pipeline?.lots) {
      // Made with a machine already chosen: it holds every piece.
      await run(
        `INSERT INTO work_order_machines
           (work_order_id, machine_id, machine_name, quantity_pcs, created_by, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?)`,
        [createdId, machineId, machineName, targetQty, actorUserId ?? null, stamp, stamp],
      );
    }
    await appendLog(createdId, {
      eventType: 'created',
      note: `Queued ${targetQty} pcs`,
      payload: { machineId, machineName, stageName: body.stageName || 'CNC Machining' },
      actorUserId,
      stamp,
    });
    if (pipeline) {
      await withSavepoint(run, 'give_pipeline', async () => {
        await pipelines.give(createdId, pipeline, { skip, places, actorUserId, stamp });
        if (start) await startJob(createdId, { actorUserId, stamp });
      });
    }
    return getWorkOrder(createdId);
  }

  /// An order taken in straight from a customer's file (owner, 2026-12-12:
  /// "for our orders we don't need an item ... we'll collect them as unique").
  ///
  /// Nobody makes a part first. The part record, the order line and the job
  /// are made here in one go, each order's part its own record — so the
  /// challan, the order book and every report read the same shapes they read
  /// for any other order, and the screen never shows an item master.
  /// One part of an order taken in from files, read and checked: its 3D
  /// file, its program, its name, its pieces and its machine.
  async function readIntakePart(raw, index, many) {
    const where = many ? `Part ${index + 1}: ` : '';
    const quantity = parseIntSafe(raw.quantity);
    if (!quantity || quantity < 1 || String(raw.quantity).trim() !== String(quantity)) {
      throw refusal(400, 'quantity_invalid', `${where}the number of pieces is a whole number, 1 or more.`);
    }
    const cadFileKey = String(raw.cadFileKey || '').trim();
    const cadFileName = String(raw.cadFileName || '').trim();
    const programFileKey = String(raw.programFileKey || '').trim();
    const programFileName = String(raw.programFileName || '').trim();
    if (!isStored(cadFileKey) || !isStored(programFileKey)) {
      throw refusal(409, 'file_not_stored', `${where}its file has not reached the server yet. Save again in a moment.`);
    }
    const partName =
      String(raw.partName || '').trim() ||
      cadFileName.replace(/\.[^.]+$/, '').trim() ||
      programFileName.replace(/\.[^.]+$/, '').trim() ||
      'CNC part';
    const machineId = parseIntSafe(raw.machineId);
    let machineName = '';
    if (machineId) {
      // The desk throws for a machine that is not there; said as this
      // order's refusal, not as another module's 404.
      const mRes = await desk.ask('machines.get', { id: machineId }).catch(() => null);
      if (!mRes?.ok || !mRes.machine) {
        throw refusal(400, 'machine_invalid', `${where}that machine is not available.`);
      }
      machineName = String(mRes.machine.name || '');
    }
    return {
      quantity, cadFileKey, cadFileName, programFileKey, programFileName,
      partName, machineId, machineName,
    };
  }

  /// An order taken in straight from a customer's files (owner, 2026-12-12):
  /// one order, and for each part — each 3D file is its own part, with its
  /// own program, pieces and machine — its own part record, order line and
  /// job. Every part is checked before anything is made. A body with no
  /// `parts` is one part, from its top-level fields.
  async function intakeOrder(body, { actorUserId = null } = {}) {
    const clientId = parseIntSafe(body.clientId);
    if (!clientId || clientId <= 0) {
      throw refusal(400, 'client_required', 'Choose the client this order is for.');
    }
    const clientRes = await desk.ask('clients.rows.get', { id: clientId });
    const client = clientRes?.row;
    if (!client || client.is_archived) {
      throw refusal(400, 'client_invalid', 'That client is not available.');
    }
    const rawParts = Array.isArray(body.parts) && body.parts.length > 0 ? body.parts : [body];
    if (rawParts.length > 50) {
      throw refusal(400, 'too_many_parts', 'An order holds at most 50 parts.');
    }
    // The order's own way, for every part that does not name its own (owner,
    // 2026-12-16: each part "can have its own pipeline attached").
    const orderWay = await readWay(body);
    const parts = [];
    for (let i = 0; i < rawParts.length; i += 1) {
      const raw = rawParts[i] || {};
      const part = await readIntakePart(raw, i, rawParts.length > 1);
      part.way = namesOwnWay(raw)
        ? await readWay(raw, rawParts.length > 1 ? `Part ${i + 1}: ` : '')
        : orderWay;
      parts.push(part);
    }
    const files = await orderFiles.read(body.files);
    const poDate = normalizePoDate(body.poDate);
    const poNumber = String(body.poNumber || '').trim();
    const typedOrderNo = String(body.orderNo || '').trim();
    const status = body.status === 'draft' ? 'draft' : 'notStarted';
    const poDocumentIds = Array.isArray(body.poDocumentIds)
      ? body.poDocumentIds.map((id) => parseIntSafe(id)).filter((id) => id && id > 0)
      : [];

    const groupRes = await desk.ask('items.groups.ensureReconcilePrimary', {});
    const group = groupRes.value || groupRes.group;
    if (!group?.id || !group?.unit_id) {
      throw refusal(500, 'primary_group_missing', 'Could not find where to file the order\'s parts.');
    }

    let orderNo = typedOrderNo;
    const made = [];
    for (let i = 0; i < parts.length; i += 1) {
      const part = parts[i];
      if (!orderNo) orderNo = `ORD-${(await nextWoNo()).slice(3)}`;
      const recordName = `${part.partName} (${orderNo})`;
      const itemRes = await desk.ask('items.create', {
        query: {},
        data: {
          name: recordName,
          displayName: recordName,
          quantity: 0,
          groupId: group.id,
          unitId: group.unit_id,
          cadFileKey: part.cadFileKey,
          cadFileName: part.cadFileName,
          // Kept for its order only, out of the Items master, until someone
          // saves it as an item.
          orderOnly: true,
        },
      });
      if (!itemRes.ok || !itemRes.item?.id) {
        throw refusal(itemRes.status || 400, 'order_part_failed', itemRes.error || 'Could not record the order\'s part.');
      }
      const orderRes = await desk.ask('orders.save', {
        orderNo,
        clientId,
        poNumber: poNumber || orderNo,
        itemId: itemRes.item.id,
        itemName: part.partName,
        quantity: part.quantity,
        unitId: group.unit_id,
        unitPrice: 0,
        status,
        startDate: body.startDate || null,
        endDate: body.endDate || null,
        // The PO documents belong to the order: linked once, with its first line.
        poDocumentIds: i === 0 ? poDocumentIds : [],
      });
      if (!orderRes.ok || !orderRes.order?.id) {
        throw refusal(orderRes.status || 400, 'order_create_failed', orderRes.error || 'Could not create the order.');
      }
      made.push(
        await createWorkOrder(
          {
            orderItemId: orderRes.order.id,
            orderNo,
            itemId: itemRes.item.id,
            itemName: part.partName,
            cadFileKey: part.cadFileKey,
            cadFileName: part.cadFileName,
            clientId,
            clientName: String(client.name || ''),
            // A part with no machine of its own goes to the one its stage has.
            machineId: part.machineId ?? part.way.cutOn?.machineId ?? null,
            machineName: part.machineId ? part.machineName : part.way.cutOn?.machineName ?? '',
            targetQty: part.quantity,
            notes: body.notes,
            programFileKey: part.programFileKey,
            programFileName: part.programFileName,
            poNumber,
            poDate,
          },
          // Saving the order starts it; a draft is not taken on yet, and
          // starts when it is (startPipelines).
          {
            actorUserId,
            pipeline: part.way.pipeline,
            skip: part.way.skip,
            places: part.way.places,
            start: status !== 'draft',
          },
        ),
      );
    }
    await orderFiles.attach(orderNo, files, { actorUserId });
    return made;
  }

  /// The CNC program, the part's 3D file or the PO, added or put right after
  /// the order was taken in: the program is often written once the job is
  /// accepted, and the 3D file may come later too (owner, 2026-12-15: "if the
  /// 3D files come after or another way, another time").
  async function updateDetails(id, body, { actorUserId = null } = {}) {
    const woId = parseIntSafe(id);
    const row = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
    if (!row) throw refusal(404, 'work_order_not_found', 'Work order not found.');
    if (row.status === 'dispatched' || row.status === 'cancelled') {
      throw refusal(409, 'work_order_locked', `A ${row.status} work order cannot be changed.`);
    }
    const has = (key) => Object.prototype.hasOwnProperty.call(body || {}, key) && body[key] !== undefined;
    const next = {
      program_file_key: has('programFileKey') ? String(body.programFileKey || '').trim() : row.program_file_key,
      program_file_name: has('programFileName') ? String(body.programFileName || '').trim() : row.program_file_name,
      cad_file_key: has('cadFileKey') ? String(body.cadFileKey || '').trim() : row.cad_file_key,
      cad_file_name: has('cadFileName') ? String(body.cadFileName || '').trim() : row.cad_file_name,
      po_number: has('poNumber') ? String(body.poNumber || '').trim() : row.po_number,
      po_date: has('poDate') ? normalizePoDate(body.poDate) : row.po_date,
    };
    if (!isStored(next.program_file_key)) {
      throw refusal(409, 'file_not_stored', 'The program has not reached the server yet. Try again in a moment.');
    }
    if (!isStored(next.cad_file_key)) {
      throw refusal(409, 'file_not_stored', 'The 3D file has not reached the server yet. Try again in a moment.');
    }
    const stamp = now();
    await run(
      `UPDATE work_orders
       SET program_file_key = ?, program_file_name = ?, cad_file_key = ?, cad_file_name = ?,
           po_number = ?, po_date = ?, updated_at = ?
       WHERE id = ?`,
      [
        next.program_file_key, next.program_file_name, next.cad_file_key, next.cad_file_name,
        next.po_number, next.po_date, stamp, woId,
      ],
    );
    if (next.cad_file_key !== (row.cad_file_key || '')) {
      await appendLog(woId, {
        eventType: next.cad_file_key ? 'cad_attached' : 'cad_removed',
        note: next.cad_file_name,
        payload: { cadFileName: next.cad_file_name },
        actorUserId,
        stamp,
      });
    }
    if (next.program_file_key !== (row.program_file_key || '')) {
      await appendLog(woId, {
        eventType: next.program_file_key ? 'program_attached' : 'program_removed',
        note: next.program_file_name,
        payload: { programFileName: next.program_file_name },
        actorUserId,
        stamp,
      });
    }
    return getWorkOrder(woId);
  }

  async function createFromOrder({ orderItemId, quoteId = null, quoteLineId = null }, { actorUserId = null } = {}) {
    const oId = parseIntSafe(orderItemId);
    if (!oId || oId <= 0) {
      throw refusal(400, 'order_item_required', 'orderItemId is required.');
    }
    const orderRes = await desk.ask('orders.get', { id: oId });
    if (!orderRes?.ok || !orderRes.order) {
      throw refusal(404, 'order_not_found', orderRes?.error || 'Order line not found.');
    }
    const order = orderRes.order;
    let cadFileKey = '';
    let cadFileName = '';
    let steps = [];
    if (order.itemId) {
      const itemRes = await desk.ask('items.get', { id: order.itemId });
      const item = itemRes?.ok ? (itemRes.item || itemRes.value) : null;
      if (item) {
        cadFileKey = String(item.cadFileKey || item.cad_file_key || '');
        cadFileName = String(item.cadFileName || item.cad_file_name || '');
      }
      const routeRes = await desk.ask('process_routes.routes.list', {
        partId: order.itemId,
      });
      const routes = routeRes?.ok ? (routeRes.routes || []) : [];
      const primary = routes.find((r) => r.is_default) || routes[0];
      if (primary && Array.isArray(primary.steps) && primary.steps.length) {
        steps = primary.steps;
      }
    }
    if (!steps.length) {
      steps = [{ seq: 1, stage_name: 'CNC Machining', machine_id: null }];
    }

    // A part cut in several steps has a job for each, and those are its stages.
    const pipeline = steps.length === 1 ? await pipelineFor(null) : null;

    const created = [];
    for (let i = 0; i < steps.length; i += 1) {
      const s = steps[i];
      const wo = await createWorkOrder(
        {
          orderItemId: oId,
          orderNo: order.orderNo || '',
          quoteId,
          quoteLineId,
          itemId: order.itemId,
          itemName: order.itemName || '',
          cadFileKey,
          cadFileName,
          clientId: order.clientId,
          clientName: order.clientName || '',
          machineId: s.machine_id ?? s.machineId ?? null,
          machineName: s.machine_name ?? s.machineName ?? '',
          stepSeq: Number(s.seq || i + 1),
          stageName: s.stage_name ?? s.stageName ?? 'CNC Machining',
          targetQty: Math.max(1, parseIntSafe(order.quantity, 1)),
        },
        { actorUserId, pipeline, start: order.status !== 'draft' },
      );
      created.push(wo);
    }
    return created;
  }

  /// Moves a job to stage `seq` of its pipeline; one past the last finishes
  /// it. Back is allowed: a part that fails inspection goes back to a machine.
  async function moveToStage(id, { seq }, { actorUserId = null } = {}) {
    const row = await openWorkOrder(id, 'move');
    refuseLots(row, 'pieces are finished, divided or scrapped');
    const woId = Number(row.id);
    const stages = await pipelines.stagesOf(woId);
    if (!stages.length) {
      throw refusal(409, 'no_pipeline', `${row.item_name || 'This part'} has no pipeline. Choose one for it first.`);
    }
    const to = parseIntSafe(seq);
    if (!to || to < 1 || to > stages.length + 1) {
      throw refusal(400, 'stage_invalid', `${row.pipeline_name || 'This pipeline'} has ${stages.length} stages.`);
    }
    await withSavepoint(run, 'move_stage', () =>
      pipelines.moveTo(woId, to, { by: 'person', actorUserId, stamp: now() }),
    );
    return getWorkOrder(woId);
  }

  /// Gives a job a pipeline after its order was taken: one taken in before
  /// there were pipelines, or given the wrong one. Once it is past the first
  /// stage the one it is on stays.
  async function setPipeline(id, { pipelineId }, { actorUserId = null } = {}) {
    const row = await openWorkOrder(id, 'change the pipeline of');
    const woId = Number(row.id);
    const stages = await pipelines.stagesOf(woId);
    // A job kept as lots changes only while its pieces wait where they came
    // in; they are put back, then come in again on the new one.
    const wasLots = isLots(row);
    const at = wasLots ? 0 : stageAt(stages);
    if (at > landingAt(stages, 1)) {
      const where = stages[at - 1]?.stage_name;
      throw refusal(
        409,
        'pipeline_under_way',
        `${row.item_name || 'This part'} is already ${where ? `at ${where}` : 'through its pipeline'}, so its pipeline cannot be changed.`,
      );
    }
    const pipeline = await pipelineFor(pipelineId);
    const { order } = await desk.ask('orders.get', { id: Number(row.order_item_id) });
    const stamp = now();
    await withSavepoint(run, 'set_pipeline', async () => {
      if (wasLots) await lots.unenter(row, { actorUserId, stamp });
      await pipelines.give(woId, pipeline, { actorUserId, stamp });
      await appendLog(woId, {
        eventType: 'pipeline_chosen',
        note: pipeline.name,
        payload: { pipelineId: pipeline.id },
        actorUserId,
        stamp,
      });
      if (at > 0 || wasLots || order?.status !== 'draft') {
        await startJob(woId, { actorUserId, stamp });
      }
      if (!pipeline.lots) await pipelines.followFloor(woId, row.status, { actorUserId, stamp });
    });
    return getWorkOrder(woId);
  }

  /// Says which of its pipeline's stages a job does without (stage ids), the
  /// whole list each time: one not in it is gone through. Only a stage it has
  /// not come to yet can be left out or put back.
  async function skipStages(id, { stageIds }, { actorUserId = null } = {}) {
    if (!Array.isArray(stageIds)) {
      throw refusal(400, 'stages_required', 'Say which stages to leave out.');
    }
    const row = await openWorkOrder(id, 'change the stages of');
    const woId = Number(row.id);
    const stages = await pipelines.stagesOf(woId);
    const part = row.item_name || 'This part';
    if (!stages.length) {
      throw refusal(409, 'no_pipeline', `${part} has no pipeline. Choose one for it first.`);
    }
    const skip = readSkipped(stageIds, stages);
    const at = stageAt(stages);
    // On a job kept as lots a stage is reached once pieces have come to it.
    const reached = changedBy(stages, skip).find((stage) =>
      isLots(row) ? stage.status === 'in_progress' || stage.status === 'done' : Number(stage.seq) <= at);
    if (reached) {
      throw refusal(
        409,
        'stage_reached',
        `${part} is already at or past ${reached.stage_name}, so that stage cannot be changed.`,
      );
    }
    const stamp = now();
    await withSavepoint(run, 'skip_stages', async () => {
      await pipelines.setSkipped(woId, skip, { actorUserId, stamp });
      await run('UPDATE work_orders SET updated_at = ? WHERE id = ?', [stamp, woId]);
    });
    return getWorkOrder(woId);
  }

  /// A draft order was taken on: every job of the line that was waiting for
  /// that starts its pipeline.
  async function startPipelines(orderItemId, { actorUserId = null } = {}) {
    const waiting = await all(
      `SELECT id FROM work_orders
        WHERE order_item_id = ? AND pipeline_id IS NOT NULL AND pipeline_started_at IS NULL
          AND status NOT IN ('dispatched', 'cancelled')`,
      [orderItemId],
    );
    const stamp = now();
    for (const { id } of waiting) {
      await withSavepoint(run, 'start_pipeline', () => startJob(Number(id), { actorUserId, stamp }));
    }
    return waiting.length;
  }

  /// Puts everything not made yet on one machine, or on none. What another
  /// machine has made stays counted there. A job shared between machines is
  /// changed machine by machine (setMachinePieces), never swept onto one.
  async function assignMachine(id, { machineId, machineName = '' }, { actorUserId = null } = {}) {
    const row = await openWorkOrder(id, 'reassign');
    refuseLots(row, 'hand out the pieces');
    const woId = Number(row.id);
    const mId = parseIntSafe(machineId);
    let name = String(machineName || '').trim();
    if (mId && !name) {
      const mRes = await desk.ask('machines.get', { id: mId });
      if (mRes?.ok && mRes.machine) name = String(mRes.machine.name || '');
    }
    const held = await heldOf(woId);
    if (mId && held.length > 1) {
      throw refusal(
        409,
        'split_across_machines',
        `${row.item_name || 'This part'} is shared between ${held.map((one) => one.machine_name).join(' and ')}. Change the pieces on each machine.`,
      );
    }
    const stamp = now();
    await withSavepoint(run, 'assign_machine', async () => {
      for (const one of held) {
        if (Number(one.machine_id) === mId) continue;
        await writeHeld(
          row,
          { id: Number(one.machine_id), name: one.machine_name },
          Number(one.completed_qty || 0),
          { actorUserId, stamp },
        );
      }
      if (mId) {
        const still = await heldOf(woId);
        const mine = still.find((one) => Number(one.machine_id) === mId);
        const rest = leftToHandOut(row, still);
        if (rest === 0 && !mine) {
          throw refusal(409, 'nothing_left', 'Every piece is already made, so there is nothing left to hand out.');
        }
        await writeHeld(row, { id: mId, name }, Number(mine?.quantity_pcs || 0) + rest, { actorUserId, stamp });
      }
      await followMachines(woId, stamp);
    });
    return getWorkOrder(woId);
  }

  /// Saves the part an order was made for as an item in the Items master
  /// (owner, 2026-12-13: "give a button to save it as item. it's purely for
  /// incase"). The order already keeps a record of its part; this names it and
  /// lets the master show it, with its 3D file and its program.
  async function saveAsItem(id, { name } = {}, { actorUserId = null } = {}) {
    const woId = parseIntSafe(id);
    const row = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
    if (!row) throw refusal(404, 'work_order_not_found', 'Work order not found.');
    const res = await desk.ask('items.orderParts.saveAsItem', {
      id: Number(row.item_id),
      name: String(name || '').trim() || row.item_name,
      files: row.program_file_key
        ? [{ label: 'CNC program', objectKey: row.program_file_key, fileName: row.program_file_name || '' }]
        : [],
      // Given to the job after the order was taken, it is the item's too.
      cadFileKey: row.cad_file_key || '',
      cadFileName: row.cad_file_name || '',
    });
    if (!res?.ok) {
      throw refusal(res?.status || 400, 'save_as_item_failed', res?.error || 'The part could not be saved as an item.');
    }
    if (!res.alreadySaved) {
      await appendLog(woId, {
        eventType: 'saved_as_item',
        note: res.name,
        payload: { itemId: Number(row.item_id), name: res.name },
        actorUserId,
      });
    }
    return { workOrder: await getWorkOrder(woId), itemId: Number(row.item_id), itemName: res.name, alreadySaved: res.alreadySaved };
  }

  /// Good and scrap pieces made, or a status. `machineId` says which machine
  /// made them; with none given, the job's one machine did. A job shared
  /// between machines has to say which, or the counts would be a guess.
  async function recordProgress(id, body, { actorUserId = null } = {}) {
    const row = await openWorkOrder(id, 'update progress on');
    const woId = Number(row.id);
    const said = (key) => body[key] !== undefined && body[key] !== null;
    if (isLots(row)) return lotProgress(row, body, { actorUserId });
    const status = body.status ? String(body.status).trim().toLowerCase() : null;
    if (status && !WORK_ORDER_STATUSES.includes(status)) {
      throw refusal(400, 'invalid_status', `Invalid work order status: ${status}`);
    }
    const counting = ['completedQty', 'completedDelta', 'scrapQty', 'scrapDelta'].some(said);

    const held = await heldOf(woId);
    const mId = parseIntSafe(body.machineId);
    let mine = null;
    if (mId) {
      mine = held.find((one) => Number(one.machine_id) === mId) || null;
      if (!mine) {
        throw refusal(409, 'machine_not_holding', `That machine holds no pieces of ${row.item_name || 'this part'}.`);
      }
      if (status && !['queued', 'in_progress', 'paused'].includes(status)) {
        throw refusal(400, 'invalid_status', 'A machine is started or paused; it is done when its pieces are made.');
      }
    } else if (held.length === 1) {
      [mine] = held;
    } else if (held.length > 1 && counting) {
      throw refusal(
        409,
        'machine_required',
        `${row.item_name || 'This part'} is shared between ${held.map((one) => one.machine_name).join(' and ')}: say which machine made the pieces.`,
      );
    }

    // What is counted is the machine's own total when a machine is named, and
    // the job's otherwise; either way both move by the same amount.
    const base = mId ? mine : row;
    const next = (absolute, delta, now_) => {
      if (said(absolute)) return Math.max(0, parseIntSafe(body[absolute], now_));
      if (said(delta)) return Math.max(0, now_ + parseIntSafe(body[delta], 0));
      return now_;
    };
    const deltaCompleted = next('completedQty', 'completedDelta', Number(base.completed_qty || 0)) - Number(base.completed_qty || 0);
    const deltaScrap = next('scrapQty', 'scrapDelta', Number(base.scrap_qty || 0)) - Number(base.scrap_qty || 0);
    const nextCompleted = Math.max(0, Number(row.completed_qty || 0) + deltaCompleted);
    const nextScrap = Math.max(0, Number(row.scrap_qty || 0) + deltaScrap);
    const targetQty = Number(row.target_qty || 1);

    const stamp = now();
    const startedFor = (one, at) => one.started_at || (at === 'in_progress' || at === 'done' ? stamp : null);

    let mineNext = null;
    if (mine) {
      const completed = Math.max(0, Number(mine.completed_qty || 0) + deltaCompleted);
      const scrap = Math.max(0, Number(mine.scrap_qty || 0) + deltaScrap);
      const asked = status && ['queued', 'in_progress', 'paused'].includes(status) ? status : null;
      const at =
        completed >= Number(mine.quantity_pcs || 0)
          ? 'done'
          : asked || (deltaCompleted !== 0 || deltaScrap !== 0 ? (completed > 0 || scrap > 0 ? 'in_progress' : 'queued') : mine.status);
      mineNext = { completed, scrap, at };
    }

    let nextStatus = mId ? null : status;
    if (!nextStatus) {
      const working =
        mineNext?.at === 'in_progress' ||
        held.some((one) => one !== mine && one.status === 'in_progress');
      if (nextCompleted >= targetQty) nextStatus = 'done';
      else if (nextCompleted > 0 || nextScrap > 0 || working) nextStatus = 'in_progress';
      else nextStatus = mId && ['queued', 'paused'].includes(status || '') ? 'queued' : row.status;
    }

    await withSavepoint(run, 'progress', async () => {
      if (mineNext) {
        await run(
          `UPDATE work_order_machines
              SET completed_qty = ?, scrap_qty = ?, status = ?, started_at = ?, completed_at = ?, updated_at = ?
            WHERE id = ?`,
          [
            mineNext.completed, mineNext.scrap, mineNext.at, startedFor(mine, mineNext.at),
            mineNext.at === 'done' ? mine.completed_at || stamp : null, stamp, mine.id,
          ],
        );
      }
      await run(
        `UPDATE work_orders
         SET completed_qty = ?, scrap_qty = ?, status = ?,
             started_at = ?, completed_at = ?, updated_at = ?
         WHERE id = ?`,
        [
          nextCompleted, nextScrap, nextStatus, startedFor(row, nextStatus),
          nextStatus === 'done' ? row.completed_at || stamp : row.completed_at, stamp, woId,
        ],
      );
      await appendLog(woId, {
        eventType: 'progress',
        deltaCompleted,
        deltaScrap,
        note: String(body.note || ''),
        payload: {
          status: nextStatus,
          completedQty: nextCompleted,
          scrapQty: nextScrap,
          ...(mine ? { machineId: Number(mine.machine_id), machineName: mine.machine_name } : {}),
        },
        actorUserId,
        stamp,
      });
      await pipelines.followFloor(woId, nextStatus, { actorUserId, stamp });
    });
    return getWorkOrder(woId);
  }

  /// Progress on a job kept as lots: a machine's count moves its pieces on
  /// (lots.progress); with no machine and no count, only the job is paused or
  /// started again.
  async function lotProgress(row, body, { actorUserId }) {
    const woId = Number(row.id);
    const counting = ['completedQty', 'completedDelta', 'scrapQty', 'scrapDelta'].some(
      (key) => body[key] !== undefined && body[key] !== null,
    );
    if (body.machineId || counting) {
      await lots.progress(row, body, { actorUserId });
      return getWorkOrder(woId);
    }
    const status = body.status ? String(body.status).trim().toLowerCase() : null;
    if (status === 'paused' || (status === 'in_progress' && row.status === 'paused')) {
      const stamp = now();
      await run('UPDATE work_orders SET status = ?, updated_at = ? WHERE id = ?', [status, stamp, woId]);
      await appendLog(woId, { eventType: 'progress', note: String(body.note || ''), payload: { status }, actorUserId, stamp });
    } else if (status) {
      throw refusal(400, 'invalid_status', 'This job is done when its pieces reach the End.');
    }
    return getWorkOrder(woId);
  }

  /// The floor's actions on a job kept as lots (doc 21 P4), each answering
  /// the job as it is afterwards.
  async function onLots(id, doing, work) {
    const row = await openWorkOrder(id, doing);
    if (!isLots(row)) {
      throw refusal(409, 'job_not_divided', `${row.item_name || 'This part'} goes one stage at a time: move it by its stages.`);
    }
    await work(row);
    return getWorkOrder(Number(row.id));
  }
  const finishPieces = (id, body, { actorUserId = null } = {}) =>
    onLots(id, 'move pieces of', (row) => lots.finish(row, body, { actorUserId, occurredAt: body.occurredAt }));
  const scrapPieces = (id, body, { actorUserId = null } = {}) =>
    onLots(id, 'scrap pieces of', (row) => lots.scrap(row, body, { actorUserId, occurredAt: body.occurredAt }));
  const takePieces = (id, body, { actorUserId = null } = {}) =>
    onLots(id, 'take pieces of', (row) => lots.take(row, body, { actorUserId, occurredAt: body.occurredAt }));
  const dividePieces = (id, body, { actorUserId = null } = {}) =>
    onLots(id, 'divide pieces of', (row) => lots.divide(row, body, { actorUserId, occurredAt: body.occurredAt }));
  /// A report on a stage of a job divided on the floor: from the phone, or
  /// from the desktop when the manager is away (skill cnc-owner-manager).
  async function reportNode(id, body, { actorUserId = null } = {}) {
    const row = await openWorkOrder(id, 'report on');
    const said = reports.read(body);
    const logReport = async (node, pass, written, stamp) => {
      await appendLog(Number(row.id), {
        eventType: 'node_reported',
        note: `${node.name}: ${said.state === 'done' ? 'done' : 'still working'}`,
        payload: {
          reportId: written.id, nodeKey: node.key, pass, state: said.state, pieces: said.pieces,
          weightMg: said.weightMg, note: said.note, photoKey: said.photoKey, photoKeys: said.photoKeys,
          source: said.source,
          occurredAt: written.occurredAt,
        },
        actorUserId,
        stamp,
      });
    };
    if (isLots(row)) {
      await lots.report(row, body, { actorUserId }, async (state, node, pass, full) => {
        const written = await reports.add(row, node.key, pass, said, {
          actorUserId, stamp: full.stamp, occurredAt: body.occurredAt,
        });
        if (!written) return null;
        await logReport(node, pass, written, full.stamp);
        return { state: said.state, pieces: said.pieces };
      });
      return getWorkOrder(Number(row.id));
    }
    // A job that goes one stage at a time: only the stage it is at takes a
    // report, all its pieces are there, and Done moves it to the next one.
    const woId = Number(row.id);
    const part = row.item_name || 'This part';
    const stages = await pipelines.stagesOf(woId);
    const key = String(body?.nodeKey || '').trim();
    const stage = stages.find((one) => String(one.node_key || '') === key);
    if (!stage || stage.status === 'skipped') {
      throw refusal(400, 'node_not_stage', `${part} does not go through that stage.`);
    }
    if (Number(stage.seq) !== stageAt(stages)) {
      const now = stages.find((one) => one.status === 'in_progress');
      throw refusal(
        409,
        'stage_not_current',
        `${part} is ${now ? `at ${now.stage_name}` : 'not on a stage'}, not at ${stage.stage_name}.`,
      );
    }
    const here = Math.max(0, Number(row.target_qty || 0) - Number(row.scrap_qty || 0));
    if (said.pieces > here) {
      throw refusal(409, 'not_enough_here', `${stage.stage_name} has ${here} pieces.`);
    }
    const stamp = now();
    await withSavepoint(run, 'report_stage', async () => {
      const written = await reports.add(row, key, 0, said, {
        actorUserId, stamp, occurredAt: body.occurredAt,
      });
      if (!written) return;
      await logReport({ key, name: stage.stage_name }, 0, written, stamp);
      if (said.state === 'done') {
        await pipelines.moveTo(woId, landingAt(stages, Number(stage.seq) + 1), {
          by: 'person', actorUserId, stamp,
        });
      }
    });
    return getWorkOrder(woId);
  }
  /// The owner's note on a stage of an order (skill cnc-owner-manager §0.5):
  /// text only. Kept in work_order_node_notes and told in What happened.
  async function noteNode(id, body, { actorUserId = null } = {}) {
    const woId = parseIntSafe(id);
    const row = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
    if (!row) throw refusal(404, 'work_order_not_found', 'Work order not found.');
    const said = notes.read(body);
    const part = row.item_name || 'This part';
    let stageName = '';
    if (isLots(row)) {
      const graph = await lots.graphOf(row.pipeline_version_id);
      const node = graph.nodes.find((one) => one.key === said.nodeKey && one.kind === 'operation');
      stageName = node?.name || '';
    } else {
      const stage = (await pipelines.stagesOf(woId)).find((one) => String(one.node_key || '') === said.nodeKey);
      stageName = stage?.stage_name || '';
    }
    if (!stageName) throw refusal(400, 'node_not_stage', `${part} does not go through that stage.`);
    const stamp = now();
    await withSavepoint(run, 'note_stage', async () => {
      const written = await notes.add(row, said, { actorUserId, stamp, occurredAt: body.occurredAt });
      if (!written) return;
      await appendLog(woId, {
        eventType: 'node_noted',
        note: `${stageName}: ${said.text}`,
        payload: {
          noteId: written.id, nodeKey: said.nodeKey, pass: said.pass, text: said.text,
          occurredAt: written.occurredAt,
        },
        actorUserId,
        stamp,
      });
    });
    return getWorkOrder(woId);
  }
  const takeBackMove = (id, moveId, { actorUserId = null } = {}) =>
    onLots(id, 'take back a move on', (row) => lots.takeBack(row, moveId, { actorUserId }));

  async function dispatchWorkOrder(id, { quantity, notes = '' } = {}, { actorUserId = null } = {}) {
    const woId = parseIntSafe(id);
    const row = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
    if (!row) throw refusal(404, 'work_order_not_found', 'Work order not found.');
    if (row.challan_id) {
      return {
        workOrder: await getWorkOrder(woId),
        challanId: Number(row.challan_id),
        challanNo: row.challan_no || '',
        alreadyDispatched: true,
      };
    }

    const qty = Math.max(
      1,
      parseIntSafe(
        quantity,
        Number(row.completed_qty || 0) > 0 ? Number(row.completed_qty) : Number(row.target_qty || 1),
      ),
    );
    const today = now().slice(0, 10);
    const challanRes = await desk.ask('challans.create', {
      query: {},
      data: {
        challanType: 'delivery',
        customerName: row.client_name || 'Customer',
        date: today,
        orderNo: row.order_no || '',
        orderId: row.order_item_id,
        notes: notes || `Dispatched from ${row.wo_no}`,
        items: [
          {
            itemId: Number(row.item_id),
            orderItemId: Number(row.order_item_id),
            particulars: row.item_name || `Item #${row.item_id}`,
            quantityPcs: qty,
          },
        ],
      },
    });
    if (!challanRes?.ok) {
      throw refusal(
        challanRes?.status || 422,
        challanRes?.code || 'challan_dispatch_failed',
        challanRes?.error || 'Could not create dispatch challan.',
      );
    }

    const challan =
      challanRes.data ||
      challanRes.body?.challan ||
      challanRes.challan ||
      challanRes.value ||
      challanRes.body ||
      {};
    const challanId = parseIntSafe(challan.id || challanRes.challanId);
    const challanNo = String(challan.challanNo || challan.challan_no || '');
    const stamp = now();
    await run(
      `UPDATE work_orders
       SET status = 'dispatched',
           dispatched_qty = ?,
           challan_id = ?,
           challan_no = ?,
           completed_qty = CASE WHEN completed_qty < ? THEN ? ELSE completed_qty END,
           completed_at = COALESCE(completed_at, ?),
           updated_at = ?
       WHERE id = ?`,
      [qty, challanId, challanNo, qty, qty, stamp, stamp, woId],
    );
    await appendLog(woId, {
      eventType: 'dispatched',
      note: `Dispatched ${qty} pcs via ${challanNo || `Challan #${challanId}`}`,
      payload: { challanId, challanNo, dispatchedQty: qty },
      actorUserId,
      stamp,
    });
    // It has gone out: whatever stage it was at, its pipeline is over.
    const stages = await pipelines.stagesOf(woId);
    await pipelines.moveTo(woId, stages.length + 1, { by: 'dispatched', actorUserId, stamp });
    return {
      workOrder: await getWorkOrder(woId),
      challanId,
      challanNo,
      alreadyDispatched: false,
    };
  }

  /// The scrap weighed for a job, at one of its stages. A part that has gone
  /// out still takes it: scrap is often weighed, or written down, later.
  async function addScrap(id, { weightMg, stageId, machineId, occurredAt }, { actorUserId = null } = {}) {
    const woId = parseIntSafe(id);
    const row = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
    if (!row) throw refusal(404, 'work_order_not_found', 'Work order not found.');
    const part = row.item_name || 'This part';
    const stages = (await pipelines.stagesOf(woId)).filter((stage) => stage.status !== 'skipped');
    const stage = stages.find((one) => Number(one.stage_id) === parseIntSafe(stageId)) || null;
    if (!stage && stages.length) {
      throw refusal(400, 'stage_required', `Choose the stage of ${part} the scrap came from.`);
    }
    const mId = parseIntSafe(machineId);
    let machine = null;
    if (mId) {
      const held = (await heldOf(woId)).find((one) => Number(one.machine_id) === mId);
      const found = held ? null : await desk.ask('machines.get', { id: mId }).catch(() => null);
      const name = held?.machine_name || found?.machine?.name;
      if (!name) throw refusal(400, 'machine_invalid', 'That machine is not available.');
      machine = { id: mId, name };
    }
    await withSavepoint(run, 'add_scrap', () =>
      scraps.add(row, { weightMg, stage, machine, occurredAt }, { actorUserId, stamp: now() }),
    );
    return getWorkOrder(woId);
  }

  async function takeBackScrap(id, scrapId, { actorUserId = null } = {}) {
    const woId = parseIntSafe(id);
    const row = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
    if (!row) throw refusal(404, 'work_order_not_found', 'Work order not found.');
    await withSavepoint(run, 'take_back_scrap', () =>
      scraps.takeBack(row, parseIntSafe(scrapId), { actorUserId, stamp: now() }),
    );
    return getWorkOrder(woId);
  }

  async function deleteWorkOrder(id) {
    const woId = parseIntSafe(id);
    const row = await get('SELECT id, status FROM work_orders WHERE id = ?', [woId]);
    if (!row) throw refusal(404, 'work_order_not_found', 'Work order not found.');
    if (row.status === 'dispatched') {
      throw refusal(409, 'work_order_dispatched', 'Dispatched work orders cannot be deleted.');
    }
    // Its scrap would go with it, out of the machines' totals.
    if (standing(await scraps.scrapOf(woId)).length) {
      throw refusal(409, 'work_order_has_scrap', 'This work order has scrap recorded. Take that back first.');
    }
    await run('DELETE FROM work_orders WHERE id = ?', [woId]);
    return { deleted: true };
  }

  return {
    listWorkOrders,
    getWorkOrder,
    noteNode,
    createWorkOrder,
    createFromOrder,
    intakeOrder,
    updateDetails,
    assignMachine,
    setMachinePieces,
    moveToStage,
    setPipeline,
    skipStages,
    startPipelines,
    saveAsItem,
    recordProgress,
    finishPieces,
    reportNode,
    scrapPieces,
    dividePieces,
    takePieces,
    takeBackMove,
    pipelineTracking: (versionId) => tracking.ofVersion(versionId),
    weekSummary: () => week.summary(),
    alerts,
    addScrap,
    takeBackScrap,
    dispatchWorkOrder,
    deleteWorkOrder,
    orderFiles,
    benches,
  };
}

module.exports = {
  WORK_ORDER_STATUSES,
  createWorkOrdersService,
};
