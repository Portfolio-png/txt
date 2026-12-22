'use strict';

// ---------------------------------------------------------------------------
// The stages a job goes through (owner, 2026-12-14: "whenever the order is
// taken or once the order is saved, at that moment, that pipeline starts").
//
// A job is given its own COPY of a pipeline's stages, so changing the
// pipeline later never changes an order already running. It is at one stage
// at a time. Where it is is said as a stage number, not as "the next one", so
// the same request twice moves it once.
//
// A stage is waiting, in_progress or done. One that was passed without being
// entered — a job put on a machine before anybody said its material had come
// — is done with no times, so it is never counted as a stage that took none.
//
// A stage this order does not need is skipped ("user can deselect any of this
// step then and there in order … that custom pipeline will be the instance of
// that pipeline for that order"). It keeps its number, and a job put at it
// lands at the next stage it does go through.
// ---------------------------------------------------------------------------

/// The stages whose work the machines do: the first of them a job goes
/// through follows its machines.
const CUTTING = new Set(['machining', 'turning', 'milling', 'drilling']);

/// The stages the material comes in at. They are not done on a machine or a
/// bench: they say who brings it (owner, 2026-12-15: "one is self and second
/// is client procured").
const MATERIAL = new Set(['material-processing']);
const MATERIAL_FROM = Object.freeze({ self: 'Self', client: 'Client Procured' });

function rowToStageDto(row) {
  return {
    seq: Number(row.seq),
    stageId: Number(row.stage_id),
    code: row.stage_code || '',
    name: row.stage_name || '',
    status: row.status,
    startedAt: row.started_at || null,
    completedAt: row.completed_at || null,
    machineId: row.machine_id != null ? Number(row.machine_id) : null,
    machineName: row.machine_name || '',
    benchId: row.bench_id != null ? Number(row.bench_id) : null,
    benchName: row.bench_name || '',
    materialFrom: row.material_from || '',
    groupName: row.group_name || '',
    nodeKey: row.node_key || '',
  };
}

/// The machine a job's pieces go to, of the ones its stages are done on
/// ([places], by stage id): the first cutting stage's, as that is the one its
/// machines move (followFloor); the first there is in a pipeline that cuts
/// nothing. Null when no stage has one.
function machineOfPlaces(stages, places) {
  const on = stages.filter((stage) => places.get(Number(stage.stageId))?.machineId);
  const first = on.find((stage) => CUTTING.has(stage.code)) || on[0];
  if (!first) return null;
  const { machineId, machineName } = places.get(Number(first.stageId));
  return { machineId, machineName };
}

/// The stage a job is at: 0 before its pipeline starts, one past the last
/// once it is finished.
function stageAt(stages) {
  const now = stages.find((stage) => stage.status === 'in_progress');
  if (now) return Number(now.seq);
  const over = stages.every((stage) => stage.status === 'done' || stage.status === 'skipped');
  return stages.length && over ? stages.length + 1 : 0;
}

/// Where a job put at stage [seq] comes to be: that stage, or the next one it
/// goes through; one past the last when there is none.
function landingAt(stages, seq) {
  const kept = stages.find((stage) => Number(stage.seq) >= seq && stage.status !== 'skipped');
  return kept ? Number(kept.seq) : stages.length + 1;
}

/// The stages that [skip] (stage ids) would leave out or put back.
const changedBy = (stages, skip) =>
  stages.filter((stage) => skip.has(Number(stage.stage_id)) !== (stage.status === 'skipped'));

function createJobPipeline({ all, run, appendLog }) {
  const stagesOf = (woId) =>
    all('SELECT * FROM work_order_stages WHERE work_order_id = ? ORDER BY seq', [woId]);

  const logStage = (woId, eventType, stage, { by, actorUserId, stamp }) =>
    appendLog(woId, {
      eventType,
      note: stage.stage_name,
      payload: {
        seq: Number(stage.seq),
        stageId: Number(stage.stage_id),
        code: stage.stage_code,
        ...(by ? { by } : {}),
      },
      actorUserId,
      stamp,
    });

  /// Gives a job the stages of [pipeline], none of them started, without the
  /// ones in [skip] (stage ids), each where [places] says it is done.
  async function give(woId, pipeline, { skip = new Set(), places = new Map(), actorUserId = null, stamp }) {
    await run('DELETE FROM work_order_stages WHERE work_order_id = ?', [woId]);
    for (const stage of pipeline.stages) {
      const { machineId = null, machineName = '', benchId = null, benchName = '', materialFrom = '' } =
        places.get(Number(stage.stageId)) || {};
      await run(
        `INSERT INTO work_order_stages
           (work_order_id, seq, stage_id, stage_code, stage_name, machine_id, machine_name, bench_id, bench_name,
            material_from, group_name, node_key)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        [
          woId, stage.seq, stage.stageId, stage.code, stage.name, machineId, machineName, benchId, benchName,
          materialFrom, stage.groupName || '', stage.nodeKey || '',
        ],
      );
      if (machineId || benchId || materialFrom) {
        await appendLog(woId, {
          eventType: 'stage_placed',
          note: `${stage.name}: ${[machineName, benchName, MATERIAL_FROM[materialFrom]].filter(Boolean).join(', ')}`,
          payload: {
            seq: Number(stage.seq), stageId: Number(stage.stageId), machineId, benchId,
            ...(materialFrom ? { materialFrom } : {}),
          },
          actorUserId,
          stamp,
        });
      }
    }
    await run(
      `UPDATE work_orders
          SET pipeline_id = ?, pipeline_name = ?, pipeline_version_id = ?, pipeline_version = ?, pipeline_lots = ?,
              pipeline_started_at = NULL, pipeline_completed_at = NULL, updated_at = ?
        WHERE id = ?`,
      [pipeline.id, pipeline.name, pipeline.versionId ?? null, pipeline.version ?? null, pipeline.lots ? 1 : 0, stamp, woId],
    );
    await setSkipped(woId, skip, { actorUserId, stamp });
  }

  /// Leaves the stages in [skip] out of a job and puts every other one back.
  /// Whether each may still be changed is the caller's to have asked.
  async function setSkipped(woId, skip, { actorUserId = null, stamp }) {
    for (const stage of changedBy(await stagesOf(woId), skip)) {
      const out = skip.has(Number(stage.stage_id));
      await run('UPDATE work_order_stages SET status = ? WHERE work_order_id = ? AND seq = ?', [
        out ? 'skipped' : 'waiting', woId, stage.seq,
      ]);
      await logStage(woId, out ? 'stage_skipped' : 'stage_restored', stage, { actorUserId, stamp });
    }
  }

  /// Puts a job at stage [seq]; one past the last finishes its pipeline.
  /// Going back is allowed, and the stages after it wait again. [by] says
  /// what moved it: a person, or something that happened on the floor.
  async function moveTo(woId, seq, { by, actorUserId = null, stamp }) {
    const stages = await stagesOf(woId);
    const at = stageAt(stages);
    const to = landingAt(stages, seq);
    if (!stages.length || at === to) return;
    const finished = to > stages.length;
    await run(
      `UPDATE work_order_stages
          SET status = CASE WHEN status = 'skipped' THEN 'skipped'
                            WHEN seq < ? THEN 'done' WHEN seq = ? THEN 'in_progress' ELSE 'waiting' END,
              completed_at = CASE WHEN seq < ? AND started_at IS NOT NULL THEN COALESCE(completed_at, ?) END,
              started_at = CASE WHEN seq < ? THEN started_at WHEN seq = ? THEN ? END
        WHERE work_order_id = ?`,
      [to, to, to, stamp, to, to, stamp, woId],
    );
    await run(
      `UPDATE work_orders
          SET pipeline_started_at = COALESCE(pipeline_started_at, ?),
              pipeline_completed_at = ?, updated_at = ?
        WHERE id = ?`,
      [stamp, finished ? stamp : null, stamp, woId],
    );
    const left = stages.find((stage) => Number(stage.seq) === at);
    const entered = stages.find((stage) => Number(stage.seq) === to);
    if (left) await logStage(woId, 'stage_exited', left, { by, actorUserId, stamp });
    if (entered) await logStage(woId, 'stage_entered', entered, { by, actorUserId, stamp });
  }

  /// The floor moves the pipeline too, and only ever forward: work starting
  /// on a machine puts the job at the first cutting stage it goes through, and
  /// its last piece made puts it past that one. A second cutting stage is a
  /// person's to finish: pieces are counted once for a part, so nothing says
  /// when that one was done. A pipeline with none is moved by people alone.
  async function followFloor(woId, workStatus, { actorUserId = null, stamp }) {
    const stages = await stagesOf(woId);
    const cutting = stages.find((stage) => CUTTING.has(stage.stage_code) && stage.status !== 'skipped');
    if (!cutting) return;
    const to =
      workStatus === 'done'
        ? landingAt(stages, Number(cutting.seq) + 1)
        : workStatus === 'in_progress' ? Number(cutting.seq) : 0;
    if (to > stageAt(stages)) {
      await moveTo(woId, to, { by: workStatus === 'done' ? 'pieces_made' : 'machine_started', actorUserId, stamp });
    }
  }

  return { stagesOf, give, setSkipped, moveTo, followFloor };
}

module.exports = { MATERIAL, MATERIAL_FROM, changedBy, createJobPipeline, landingAt, machineOfPlaces, rowToStageDto, stageAt };
