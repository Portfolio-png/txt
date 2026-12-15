'use strict';

// ---------------------------------------------------------------------------
// The scrap a job makes, by weight, at a stage and on a machine. One way in
// for everybody: the owner in Production today, the worker at the machine
// once machines are scanned (doc 19).
//
// Weights are whole milligrams (.claude/skills/units). Nothing is changed or
// removed: an entry is taken back by its opposite.
// ---------------------------------------------------------------------------

/// What still stands of [rows]: every entry that was not taken back.
function standing(rows) {
  const gone = new Set(rows.map((row) => row.cancels_id).filter(Boolean));
  return rows.filter((row) => row.cancels_id == null && !gone.has(row.id));
}

function rowToScrapDto(row) {
  return {
    id: Number(row.id),
    stageId: row.stage_id != null ? Number(row.stage_id) : null,
    stageName: row.stage_name || '',
    machineId: row.machine_id != null ? Number(row.machine_id) : null,
    machineName: row.machine_name || '',
    weightMg: Number(row.weight_mg),
    occurredAt: row.occurred_at,
  };
}

function createJobScrap({ get, all, run, appendLog, refusal }) {
  const scrapOf = (woId) => all('SELECT * FROM work_order_scrap WHERE work_order_id = ? ORDER BY id', [woId]);

  /// Writes one weight to [job]. [stage] is the job's own stage row or null,
  /// [machine] `{ id, name }` or null.
  async function add(job, { weightMg, stage, machine, occurredAt }, { actorUserId = null, stamp }) {
    if (!Number.isSafeInteger(weightMg) || weightMg <= 0) {
      throw refusal(400, 'weight_invalid', 'Enter how much the scrap weighs.');
    }
    const at = Date.parse(occurredAt || '');
    await run(
      `INSERT INTO work_order_scrap
         (work_order_id, stage_id, stage_name, machine_id, machine_name, weight_mg, created_by, occurred_at, recorded_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [
        job.id, stage?.stage_id ?? null, stage?.stage_name || '', machine?.id ?? null, machine?.name || '',
        weightMg, actorUserId,
        // Weighed before it was sent, never after.
        Number.isFinite(at) && at < Date.parse(stamp) ? new Date(at).toISOString() : stamp,
        stamp,
      ],
    );
    await follow(job.id, 'scrap_logged', {
      weightMg, stageId: stage?.stage_id ?? null, machineId: machine?.id ?? null,
    }, { actorUserId, stamp });
  }

  /// Takes one entry back. Asked twice, it is taken back once.
  async function takeBack(job, scrapId, { actorUserId = null, stamp }) {
    const entry = await get(
      'SELECT * FROM work_order_scrap WHERE id = ? AND work_order_id = ? AND cancels_id IS NULL',
      [scrapId, job.id],
    );
    if (!entry) throw refusal(404, 'scrap_not_found', 'That scrap is not on this part.');
    const written = await run(
      `INSERT INTO work_order_scrap
         (work_order_id, stage_id, stage_name, machine_id, machine_name, weight_mg, cancels_id, created_by, occurred_at, recorded_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT (cancels_id) DO NOTHING`,
      [
        job.id, entry.stage_id, entry.stage_name, entry.machine_id, entry.machine_name, -entry.weight_mg,
        entry.id, actorUserId, stamp, stamp,
      ],
    );
    if (!written.changes) return;
    await follow(job.id, 'scrap_cancelled', {
      scrapId: entry.id, weightMg: entry.weight_mg, stageId: entry.stage_id, machineId: entry.machine_id,
    }, { actorUserId, stamp });
  }

  /// The job changed: its log says how, and apps holding a copy read it again.
  async function follow(woId, eventType, payload, { actorUserId, stamp }) {
    await run('UPDATE work_orders SET updated_at = ? WHERE id = ?', [stamp, woId]);
    await appendLog(woId, { eventType, payload, actorUserId, stamp });
  }

  return { scrapOf, add, takeBack };
}

module.exports = { createJobScrap, rowToScrapDto, standing };
