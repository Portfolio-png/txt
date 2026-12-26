'use strict';

// ---------------------------------------------------------------------------
// The floor's numbers for one version of a pipeline (doc 21 P5): how many
// pieces wait at each node now, how long a piece spends there, how much is
// scrapped there, and how the pieces (or the orders) went at each split and
// decision. Read off what the floor recorded, at every ask, and never stored:
// a projection (design philosophy §4 E5).
//
// - A job kept as lots (P4) is read from its moves. A move partly taken back
//   counts for what still stands of it; the moves taking it back count for
//   nothing, so a mistake leaves no trace in the times.
// - A job that goes one stage at a time (P3) is read from its stage rows: the
//   whole job is at the stage under way, and a done stage that was entered
//   and left took the time between. Its scrap is the job's own, not a stage's.
//
// Times are whole seconds. A piece's time at a node is first in, first out:
// the pieces that came in first are the ones that leave first.
//
// A rework (doc 22 S2) counts at the stages it goes through again, as every
// pass does; pieces on different passes queue apart. cameBack is how many
// pieces came back to a node down a way back, passes the most times any
// pieces there had been sent back.
// ---------------------------------------------------------------------------

const { jobGraph, placeOf } = require('./lots');

const at = (stamp) => {
  const ms = Date.parse(stamp || '');
  return Number.isFinite(ms) ? ms : null;
};
const seconds = (ms) => Math.max(0, Math.round(ms / 1000));

/// The moves of a job as they stand: each first-hand move less what was taken
/// back of it, in the order they were recorded (a piece is always recorded
/// coming in before it is recorded leaving, whatever floor times were typed).
function standingMoves(moves) {
  const takenBack = new Map();
  for (const move of moves) {
    if (move.cancels_id == null) continue;
    const id = Number(move.cancels_id);
    takenBack.set(id, (takenBack.get(id) || 0) + Number(move.quantity_pcs));
  }
  return moves
    .filter((move) => move.cancels_id == null)
    .map((move) => ({ ...move, pieces: Number(move.quantity_pcs) - (takenBack.get(Number(move.id)) || 0) }))
    .filter((move) => move.pieces > 0)
    .sort((a, b) => Number(a.id) - Number(b.id));
}

/// [graph] (nodes, lines) and the jobs taken on it: each { row, stages, moves }.
/// [now] in milliseconds. With [since] (milliseconds), a piece's time at a
/// node counts only when it left there at or after it (the owner's week).
function trackVersion(graph, jobs, { now, since = null }) {
  const counts = (when) => since == null || (when != null && when >= since);
  const byKey = new Map(graph.nodes.map((node) => [node.key, node]));
  const outOf = new Map(graph.nodes.map((node) => [node.key, []]));
  for (const line of graph.lines) outOf.get(line.from)?.push(line);

  const nodes = new Map();
  const nodeOf = (key) => {
    if (!nodes.has(key)) {
      nodes.set(key, {
        nodeKey: key, waiting: 0, orders: 0, oldestS: 0, spentS: 0, timedPieces: 0, left: 0, scrapped: 0,
        cameBack: 0, passes: 0, _orders: new Set(),
      });
    }
    return nodes.get(key);
  };
  const ways = new Map();
  const wayOf = (from, to) => {
    const key = `${from}>${to}`;
    if (!ways.has(key)) ways.set(key, { from, to, pieces: 0, orders: 0, _orders: new Set() });
    return ways.get(key);
  };

  let orders = 0;
  let open = 0;
  let pieces = 0;
  let made = 0;
  let scrapped = 0;
  let leadS = 0;
  let leadOrders = 0;

  for (const { row, stages, moves } of jobs) {
    const id = Number(row.id);
    const live = row.status !== 'cancelled';
    const done = ['done', 'dispatched', 'cancelled'].includes(row.status);
    orders += 1;
    if (!done) open += 1;
    pieces += Number(row.target_qty || 0);
    made += Number(row.completed_qty || 0);
    scrapped += Number(row.scrap_qty || 0);
    const started = at(row.pipeline_started_at);
    const ended = at(row.pipeline_completed_at);
    if (started != null && ended != null) {
      leadS += seconds(ended - started);
      leadOrders += 1;
    }

    // The way it was given at each decision made when the order was taken:
    // the one whose first stage the job has.
    const onJob = new Set(stages.map((stage) => stage.node_key).filter(Boolean));
    for (const node of graph.nodes) {
      if (node.kind !== 'decision' || node.decidedWhen !== 'order') continue;
      const chosen = outOf.get(node.key).find((line) => onJob.has(line.to));
      if (!chosen) continue;
      const way = wayOf(node.key, chosen.to);
      way.pieces += Number(row.target_qty || 0);
      way._orders.add(id);
    }

    if (Number(row.pipeline_lots || 0) !== 1) {
      const pieceCount = Math.max(0, Number(row.target_qty || 0) - Number(row.scrap_qty || 0));
      for (const stage of stages) {
        if (!stage.node_key || !byKey.has(stage.node_key)) continue;
        const from = at(stage.started_at);
        if (stage.status === 'in_progress' && live) {
          const here = nodeOf(stage.node_key);
          here.waiting += pieceCount;
          here._orders.add(id);
          if (from != null) here.oldestS = Math.max(here.oldestS, seconds(now - from));
        } else if (stage.status === 'done' && from != null && at(stage.completed_at) != null && counts(at(stage.completed_at))) {
          const here = nodeOf(stage.node_key);
          here.spentS += seconds(at(stage.completed_at) - from) * pieceCount;
          here.timedPieces += pieceCount;
          here.left += pieceCount;
        }
      }
      continue;
    }

    // Kept as lots: first in, first out at every node.
    const g = jobGraph(graph, stages);
    const queues = new Map();
    const queueOf = (key, pass) => {
      const place = placeOf(key, pass);
      if (!queues.has(place)) queues.set(place, { key, pieces: [] });
      return queues.get(place).pieces;
    };
    for (const move of standingMoves(moves)) {
      const when = at(move.occurred_at) ?? now;
      const fromPass = Number(move.from_pass || 0);
      const toPass = Number(move.to_pass || 0);
      if (move.from_key != null) {
        const here = nodeOf(move.from_key);
        const queue = queueOf(move.from_key, fromPass);
        let want = move.pieces;
        while (want > 0 && queue.length) {
          const first = queue[0];
          const take = Math.min(want, first.pieces);
          if (counts(when)) {
            here.spentS += seconds(when - first.when) * take;
            here.timedPieces += take;
          }
          first.pieces -= take;
          want -= take;
          if (!first.pieces) queue.shift();
        }
        if (move.to_key == null) here.scrapped += move.pieces;
        else here.left += move.pieces;
        if (move.kind === 'split' || move.kind === 'decided') {
          const lines = outOf.get(move.from_key) || [];
          const line = lines.find((one) => one.to === move.way_key)
            || lines.find((one) => g.restingFrom(one.to) === move.to_key);
          if (line) {
            const way = wayOf(move.from_key, line.to);
            way.pieces += move.pieces;
            way._orders.add(id);
          }
        }
      }
      if (move.to_key != null && toPass > fromPass) {
        const there = nodeOf(move.to_key);
        there.cameBack += move.pieces;
        there.passes = Math.max(there.passes, toPass);
      }
      if (move.to_key != null && move.to_key !== g.endKey) {
        queueOf(move.to_key, toPass).push({ when, pieces: move.pieces });
      }
    }
    if (!live) continue;
    for (const { key, pieces: queue } of queues.values()) {
      const waiting = queue.reduce((sum, one) => sum + one.pieces, 0);
      if (!waiting) continue;
      const here = nodeOf(key);
      here.waiting += waiting;
      here._orders.add(id);
      const first = Math.min(...queue.filter((one) => one.pieces > 0).map((one) => one.when));
      here.oldestS = Math.max(here.oldestS, seconds(now - first));
    }
  }

  const finish = ({ _orders, ...rest }) => ({ ...rest, orders: _orders.size });
  return {
    orders,
    open,
    pieces,
    made,
    scrapped,
    leadS: leadOrders ? Math.round(leadS / leadOrders) : 0,
    leadOrders,
    nodes: [...nodes.values()]
      .map(({ spentS, ...node }) => finish({ ...node, averageS: node.timedPieces ? Math.round(spentS / node.timedPieces) : 0 }))
      .filter((node) => node.waiting || node.left || node.scrapped),
    ways: [...ways.values()].map(finish),
  };
}

function createTracking({ all, desk, refusal, now }) {
  /// The numbers of published (or retired) version [versionId].
  async function ofVersion(versionId) {
    const id = Number(versionId);
    if (!Number.isInteger(id) || id < 1) throw refusal(400, 'version_invalid', 'Say which version of the pipeline.');
    const res = await desk.ask('process_routes.pipelines.versionGraph', { versionId: id });
    if (!res?.graph) throw refusal(404, 'version_not_found', 'That version of the pipeline is not published.');
    const rows = await all('SELECT * FROM work_orders WHERE pipeline_version_id = ? ORDER BY id', [id]);
    const jobs = [];
    for (const row of rows) {
      const [stages, moves] = await Promise.all([
        all('SELECT * FROM work_order_stages WHERE work_order_id = ? ORDER BY seq', [row.id]),
        Number(row.pipeline_lots || 0) === 1
          ? all('SELECT * FROM work_order_moves WHERE work_order_id = ? ORDER BY id', [row.id])
          : [],
      ]);
      jobs.push({ row, stages, moves });
    }
    const stamp = typeof now === 'function' ? now() : new Date().toISOString();
    return { versionId: id, ...trackVersion(res.graph, jobs, { now: Date.parse(stamp) }) };
  }

  return { ofVersion };
}

module.exports = { createTracking, standingMoves, trackVersion };
