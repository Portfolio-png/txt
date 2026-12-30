'use strict';

// ---------------------------------------------------------------------------
// The floor keeps lots (doc 21 P4): a job on a pipeline that splits or decides
// on the floor has its pieces at several nodes at once, so where they are is
// kept as moves, never as one stage at a time.
//
// Pieces at a node = what came in less what went out (work_order_moves): a
// projection, rebuilt from the moves at every read (§4 E5).
//
// Pieces come to rest at a stage, a split, a decision made on the floor, or
// the End. They pass straight through the Start, a merge (owner, 2026-12-19:
// "go on as they arrive"), a decision made when the order was taken (the way
// it chose) and a stage the order leaves out.
//
// Owner's answers, 2026-12-19:
// - a split or a floor decision divides ALL the pieces waiting there at once:
//   amounts that do not add up to them are refused;
// - pieces can be scrapped at any node holding them;
// - each stage's pieces are handed out to machines on their own, and pieces a
//   machine makes move on to the next node.
//
// A way back (doc 22 S2; owner, 2026-12-22: "if it fails, rework and inspect
// again, up to 2 times") sends pieces to an earlier stage on their next
// pass: pieces sent back once are on pass 1, twice on pass 2. The same
// stage's pieces on different passes are kept apart, as places: the node's
// key, with @pass after it from the first rework on. A way back is refused
// once the pieces have gone back as many times as it allows. Pieces that
// leave the loop (from the stage gone back to, to the node going back) join
// the rest on pass 0 (owner, 2026-12-22: the rest "carry on down the main
// list"), so a later loop counts its own times.
// ---------------------------------------------------------------------------

const { withSavepoint } = require('../../kernel/db-kit');

const KINDS_BY_NODE = Object.freeze({ split: 'split', decision: 'decided' });
const EVENT_OF = Object.freeze({
  entered: 'pieces_entered',
  finished: 'pieces_finished',
  split: 'lot_split',
  decided: 'lot_decided',
  scrapped: 'pieces_scrapped',
});

const isFloorDecision = (node) => node?.kind === 'decision' && node.decidedWhen !== 'order';
const isOrderDecision = (node) => node?.kind === 'decision' && node.decidedWhen === 'order';
const isStage = (node) => node?.kind === 'operation';

/// Where pieces are: a node, on a pass (doc 22 S2).
const placeOf = (key, pass = 0) => (Number(pass) > 0 ? `${key}@${Number(pass)}` : key);
function placeParts(place) {
  const at = place.indexOf('@');
  return at < 0 ? { nodeKey: place, pass: 0 } : { nodeKey: place.slice(0, at), pass: Number(place.slice(at + 1)) };
}

/// The graph of a job, indexed: nodes by key, the lines out of each, the way
/// the order chose at each decision made with it, and the stages it leaves
/// out. [stages] are the job's stage rows (node_key, status).
function jobGraph(graph, stages) {
  const byKey = new Map(graph.nodes.map((node) => [node.key, node]));
  const out = new Map(graph.nodes.map((node) => [node.key, []]));
  for (const line of graph.lines) out.get(line.from)?.push(line);
  const onJob = new Set(stages.map((stage) => stage.node_key).filter(Boolean));
  const skipped = new Set(stages.filter((stage) => stage.status === 'skipped').map((stage) => stage.node_key));
  const chosen = new Map();
  for (const node of graph.nodes.filter(isOrderDecision)) {
    const ways = out.get(node.key);
    chosen.set(node.key, (ways.find((line) => onJob.has(line.to)) || ways[0])?.to);
  }
  const rests = (node) =>
    node.kind === 'end' || node.kind === 'split' || isFloorDecision(node) || (isStage(node) && !skipped.has(node.key));
  /// The node pieces sent to [key] come to rest at.
  const restingFrom = (key) => {
    let at = byKey.get(key);
    for (let guard = 0; at && guard <= graph.nodes.length; guard += 1) {
      if (rests(at)) return at.key;
      const next = isOrderDecision(at) ? chosen.get(at.key) : out.get(at.key)[0]?.to;
      at = byKey.get(next);
    }
    return null;
  };
  // The nodes inside a loop: on the way forward from a way back's stage to
  // the node it leaves from (doc 22 S2).
  const forwardFrom = (key) => {
    const seen = new Set();
    const todo = [key];
    while (todo.length) {
      const at = todo.pop();
      if (seen.has(at)) continue;
      seen.add(at);
      for (const line of out.get(at) || []) if (!line.back) todo.push(line.to);
    }
    return seen;
  };
  const inLoop = new Set();
  for (const line of graph.lines.filter((one) => one.back)) {
    for (const key of forwardFrom(line.to)) if (forwardFrom(key).has(line.from)) inLoop.add(key);
  }
  const start = graph.nodes.find((node) => node.kind === 'start');
  const end = graph.nodes.find((node) => node.kind === 'end');
  return {
    byKey,
    out,
    inLoop,
    skipped,
    rests,
    restingFrom,
    entry: start ? restingFrom(out.get(start.key)[0]?.to) : null,
    endKey: end?.key ?? null,
    nameOf: (key) => byKey.get(key)?.name || (key === end?.key ? 'End' : 'that node'),
  };
}

/// Where a job's pieces are, from its moves: pieces at each place, scrapped
/// at each place, how many came in, and how much of each move has been taken
/// back.
function project(moves) {
  const at = new Map();
  const scrapped = new Map();
  const takenBack = new Map();
  let entered = 0;
  const add = (map, key, n) => map.set(key, (map.get(key) || 0) + n);
  for (const move of moves) {
    const n = Number(move.quantity_pcs);
    const from = move.from_key != null ? placeOf(move.from_key, move.from_pass) : null;
    const to = move.to_key != null ? placeOf(move.to_key, move.to_pass) : null;
    if (from != null) add(at, from, -n);
    if (to != null) add(at, to, n);
    const cancels = move.cancels_id != null ? Number(move.cancels_id) : null;
    if (cancels != null) add(takenBack, cancels, n);
    if (move.kind === 'scrapped') add(scrapped, cancels == null ? from : to, cancels == null ? n : -n);
    if (move.kind === 'entered') entered += cancels == null ? n : -n;
  }
  return { at, scrapped, entered, takenBack };
}

/// Pieces of each node that machines hold and have not made or scrapped yet.
function onMachinesOf(held) {
  const open = new Map();
  for (const row of held) {
    if (!row.node_key) continue;
    const place = placeOf(row.node_key, row.pass);
    const left = Number(row.quantity_pcs) - Number(row.completed_qty) - Number(row.scrap_qty);
    if (left > 0) open.set(place, (open.get(place) || 0) + left);
  }
  return open;
}

/// Pieces waiting before each place to be taken (owner, 2026-12-28): those
/// done at the stage before came here and wait until the manager takes them.
/// Pieces that came in at the Start or down a way divided on the floor are
/// taken as they come; pieces that left (done or scrapped) were taken.
function waitingBook(moves, takes = []) {
  const { takenBack } = project(moves);
  const book = new Map();
  const of = (place) => {
    if (!book.has(place)) book.set(place, { came: 0, cameTaken: 0, left: 0, taken: 0 });
    return book.get(place);
  };
  for (const move of moves) {
    if (move.cancels_id != null) continue;
    const n = Number(move.quantity_pcs) - (takenBack.get(Number(move.id)) || 0);
    if (n <= 0) continue;
    if (move.to_key != null) {
      const to = of(placeOf(move.to_key, move.to_pass));
      to.came += n;
      if (move.kind !== 'finished') to.cameTaken += n;
    }
    if (move.from_key != null) of(placeOf(move.from_key, move.from_pass)).left += n;
  }
  for (const take of takes) of(placeOf(take.node_key, take.pass)).taken += Number(take.pieces);
  const waiting = (place) => {
    const one = book.get(place);
    if (!one) return 0;
    return Math.max(0, one.came - Math.max(one.cameTaken + one.taken, one.left));
  };
  return { waiting };
}

/// What the floor shows of a job kept as lots: the nodes holding pieces
/// (and how many of those machines hold), what was scrapped where, and the
/// latest moves, each with how much of it is still standing.
function lotsDto(moves, held, takes = [], names = new Map()) {
  const { at, scrapped, entered, takenBack } = project(moves);
  const { waiting } = waitingBook(moves, takes);
  const open = onMachinesOf(held);
  // Every place pieces came to, with how many came, left and were scrapped
  // there, as the moves stand: an order's run shows each rework pass as
  // steps of its own (doc 22 S2), after its pieces have moved on too.
  const visits = new Map();
  const visitOf = (place) => {
    if (!visits.has(place)) visits.set(place, { ...placeParts(place), came: 0, left: 0, scrapped: 0 });
    return visits.get(place);
  };
  for (const move of moves) {
    if (move.cancels_id != null) continue;
    const n = Number(move.quantity_pcs) - (takenBack.get(Number(move.id)) || 0);
    if (n <= 0) continue;
    if (move.to_key != null) visitOf(placeOf(move.to_key, move.to_pass)).came += n;
    if (move.from_key != null) {
      const from = visitOf(placeOf(move.from_key, move.from_pass));
      from.left += n;
      if (move.kind === 'scrapped') from.scrapped += n;
    }
  }
  // Every lot done at a stage, with when and who, for its days (owner,
  // 2026-12-28: "10 pieces were done on this date").
  const finished = [];
  for (const move of moves) {
    if (move.kind !== 'finished' || move.cancels_id != null || move.from_key == null) continue;
    const n = Number(move.quantity_pcs) - (takenBack.get(Number(move.id)) || 0);
    if (n <= 0) continue;
    finished.push({
      nodeKey: move.from_key,
      pass: Number(move.from_pass || 0),
      pieces: n,
      occurredAt: move.occurred_at,
      by: move.actor_id != null ? names.get(Number(move.actor_id)) || '' : '',
    });
  }
  return {
    visits: [...visits.values()].map((visit) => ({ ...visit, waiting: waiting(placeOf(visit.nodeKey, visit.pass)) })),
    finished,
    entered,
    places: [...at]
      .filter(([, pieces]) => pieces > 0)
      .map(([place, pieces]) => ({ ...placeParts(place), pieces, onMachines: Math.min(pieces, open.get(place) || 0) })),
    scrapped: [...scrapped].filter(([, pieces]) => pieces > 0).map(([place, pieces]) => ({ ...placeParts(place), pieces })),
    moves: moves
      .slice(-60)
      .reverse()
      .map((move) => ({
        id: Number(move.id),
        kind: move.kind,
        from: move.from_key ?? null,
        to: move.to_key ?? null,
        fromPass: Number(move.from_pass || 0),
        toPass: Number(move.to_pass || 0),
        pieces: Number(move.quantity_pcs),
        standing: move.cancels_id != null ? 0 : Number(move.quantity_pcs) - (takenBack.get(Number(move.id)) || 0),
        machineId: move.machine_id != null ? Number(move.machine_id) : null,
        actionId: Number(move.action_id ?? move.id),
        cancelsId: move.cancels_id != null ? Number(move.cancels_id) : null,
        occurredAt: move.occurred_at,
      })),
  };
}

const plural = (n, one = 'piece', many = 'pieces') => `${n} ${n === 1 ? one : many}`;
const times = (n) => (Number(n) === 1 ? 'once' : Number(n) === 2 ? 'twice' : `${n} times`);
const reworkSaid = (pass) => (pass > 0 ? ` (rework ${pass})` : '');

function createLots({ get, all, run, desk, appendLog, refusal, now, followMachines }) {
  // A published version never changes, so its graph is read once.
  const graphs = new Map();
  async function graphOf(versionId) {
    const id = Number(versionId);
    if (!graphs.has(id)) {
      const res = await desk.ask('process_routes.pipelines.versionGraph', { versionId: id });
      if (!res?.graph) throw refusal(409, 'pipeline_version_gone', 'The pipeline this order was taken on is not there.');
      graphs.set(id, res.graph);
    }
    return graphs.get(id);
  }

  // One change to a job's pieces at a time: each is checked against the
  // pieces as they are, and two people dividing the same pieces cannot both.
  const queues = new Map();
  function oneAtATime(woId, work) {
    const before = queues.get(woId) || Promise.resolve();
    const mine = before.catch(() => {}).then(work);
    const tail = mine.catch(() => {});
    queues.set(woId, tail);
    tail.then(() => {
      if (queues.get(woId) === tail) queues.delete(woId);
    });
    return mine;
  }

  const movesOf = (woId) => all('SELECT * FROM work_order_moves WHERE work_order_id = ? ORDER BY id', [woId]);
  const heldOf = (woId) => all('SELECT * FROM work_order_machines WHERE work_order_id = ? ORDER BY id', [woId]);
  const stageRowsOf = (woId) => all('SELECT * FROM work_order_stages WHERE work_order_id = ? ORDER BY seq', [woId]);

  /// Everything a change is checked against, read fresh.
  async function stateOf(row) {
    const woId = Number(row.id);
    const [graph, stages, moves, held, takes] = await Promise.all([
      graphOf(row.pipeline_version_id),
      stageRowsOf(woId),
      movesOf(woId),
      heldOf(woId),
      all('SELECT * FROM work_order_takes WHERE work_order_id = ? ORDER BY id', [woId]),
    ]);
    const g = jobGraph(graph, stages);
    const projected = project(moves);
    const open = onMachinesOf(held);
    const here = (place) => Math.max(0, projected.at.get(place) || 0);
    /// Pieces at [key] on every pass.
    const hereAll = (key) =>
      [...projected.at].reduce((total, [place, n]) => total + (placeParts(place).nodeKey === key ? Math.max(0, n) : 0), 0);
    return {
      woId, g, stages, moves, held, open, takes, ...projected,
      waiting: waitingBook(moves, takes).waiting,
      here,
      hereAll,
      free: (place) => Math.max(0, here(place) - (open.get(place) || 0)),
      part: row.item_name || 'this part',
    };
  }

  async function addMove(state, {
    from, to, pieces, kind, machineId = null, actionId = null, cancels = null, way = null, fromPass = 0, toPass = 0,
  }, ctx) {
    const res = await run(
      `INSERT INTO work_order_moves
         (work_order_id, version_id, from_key, to_key, quantity_pcs, kind, machine_id, action_id, cancels_id,
          actor_id, occurred_at, recorded_at, way_key, from_pass, to_pass)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [
        state.woId, ctx.versionId ?? null, from, to, pieces, kind, machineId, actionId, cancels,
        ctx.actorUserId ?? null, ctx.occurredAt || ctx.stamp, ctx.stamp, way, fromPass, toPass,
      ],
    );
    const id = Number(res.lastID);
    if (actionId == null) await run('UPDATE work_order_moves SET action_id = ? WHERE id = ?', [id, id]);
    return id;
  }

  const log = (state, eventType, note, payload, ctx, deltas = {}) =>
    appendLog(state.woId, { eventType, note, payload, actorUserId: ctx.actorUserId, stamp: ctx.stamp, ...deltas });

  const pieceCount = (value, what = 'The number of pieces') => {
    const n = Number(value);
    if (!Number.isInteger(n) || n < 1 || String(value).trim() !== String(n)) {
      throw refusal(400, 'quantity_invalid', `${what} is a whole number, 1 or more.`);
    }
    return n;
  };

  const restingStage = (state, nodeKey, doing) => {
    const node = state.g.byKey.get(String(nodeKey || ''));
    if (!isStage(node) || state.g.skipped.has(node.key)) {
      throw refusal(400, 'node_not_stage', `Pieces are ${doing} at a stage this order goes through.`);
    }
    return node;
  };

  const machineAt = (state, machineId, nodeKey, pass = 0) => {
    const mine = state.held.find(
      (one) => Number(one.machine_id) === Number(machineId) && one.node_key === nodeKey && Number(one.pass || 0) === pass,
    );
    if (!mine) {
      throw refusal(409, 'machine_not_holding',
        `That machine holds no pieces of ${state.part} at ${state.g.nameOf(nodeKey)}${reworkSaid(pass)}.`);
    }
    return mine;
  };

  /// The pass pieces on [pass] arrive on at [to] down [line]: one more down
  /// a way back, refused once they have gone back as often as it allows; 0
  /// once they have left the loop.
  const passDown = (state, node, pass, line, to) => {
    if (!line?.back) return state.g.inLoop.has(to) ? pass : 0;
    if (pass + 1 > Number(line.mostTimes || 0)) {
      throw refusal(409, 'rework_limit',
        `These pieces of ${state.part} have already gone back ${times(pass)}; pieces go back from ${node.name || 'here'} at most ${times(line.mostTimes)}.`,
        { most: Number(line.mostTimes || 0), pass });
    }
    return pass + 1;
  };

  /// A pass as the floor says it.
  const passOf = (value) => {
    const n = Number(value ?? 0);
    if (!Number.isInteger(n) || n < 0) throw refusal(400, 'pass_invalid', 'A rework is said by its number: 1, 2 and so on.');
    return n;
  };

  const openOn = (mine) =>
    Math.max(0, Number(mine.quantity_pcs) - Number(mine.completed_qty) - Number(mine.scrap_qty));

  async function writeMachine(mine, { completed, scrap }, stamp) {
    const quantity = Number(mine.quantity_pcs);
    const status = completed + scrap >= quantity && quantity > 0
      ? 'done'
      : mine.status === 'paused' ? 'paused' : completed + scrap > 0 ? 'in_progress' : mine.status === 'done' ? 'queued' : mine.status;
    await run(
      `UPDATE work_order_machines
          SET completed_qty = ?, scrap_qty = ?, status = ?, started_at = ?, completed_at = ?, updated_at = ?
        WHERE id = ?`,
      [
        completed, scrap, status,
        mine.started_at || (status === 'in_progress' || status === 'done' ? stamp : null),
        status === 'done' ? mine.completed_at || stamp : null,
        stamp, mine.id,
      ],
    );
  }

  /// The job's own columns and stage rows, read off its moves: the pieces at
  /// the End are its made pieces, the scrapped ones its scrap; a stage holding
  /// pieces is under way, one they have all left is done.
  async function follow(row, ctx) {
    const state = await stateOf(row);
    const completed = state.hereAll(state.g.endKey);
    let scrap = 0;
    for (const [, n] of state.scrapped) scrap += Math.max(0, n);
    const inFlow = [...state.at].reduce(
      (total, [place, n]) => total + (placeParts(place).nodeKey === state.g.endKey ? 0 : Math.max(0, n)), 0);
    const moved = state.moves.some((move) => move.kind !== 'entered');
    const working = state.held.some((one) => one.status === 'in_progress');
    const done = state.entered > 0 && inFlow === 0 && completed > 0;
    const status = done
      ? 'done'
      : row.status === 'paused' ? 'paused' : moved || working ? 'in_progress' : 'queued';
    const stamp = ctx.stamp;
    await run(
      `UPDATE work_orders
          SET completed_qty = ?, scrap_qty = ?, status = ?, started_at = ?, completed_at = ?,
              pipeline_started_at = COALESCE(pipeline_started_at, ?), pipeline_completed_at = ?, updated_at = ?
        WHERE id = ?`,
      [
        completed, scrap, status,
        row.started_at || (status === 'in_progress' || status === 'done' ? stamp : null),
        done ? row.completed_at || stamp : null,
        state.entered > 0 ? stamp : null,
        done ? stamp : null,
        stamp, state.woId,
      ],
    );
    const left = new Set();
    for (const move of state.moves) if (move.from_key != null && move.cancels_id == null) left.add(move.from_key);
    for (const stage of state.stages) {
      if (stage.status === 'skipped' || !stage.node_key) continue;
      const pieces = state.hereAll(stage.node_key);
      const next = pieces > 0 ? 'in_progress' : left.has(stage.node_key) ? 'done' : 'waiting';
      if (next === stage.status) continue;
      await run(
        `UPDATE work_order_stages SET status = ?, started_at = ?, completed_at = ?
          WHERE work_order_id = ? AND seq = ?`,
        [
          next,
          next === 'waiting' ? null : stage.started_at || stamp,
          next === 'done' ? stamp : null,
          state.woId, stage.seq,
        ],
      );
    }
  }

  /// Runs [work] on a job kept as lots: one change at a time, all of it or
  /// none of it, and the job's own columns followed after.
  function change(row, name, ctx, work) {
    const woId = Number(row.id);
    return oneAtATime(woId, () =>
      withSavepoint(run, name, async () => {
        const fresh = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
        const state = await stateOf(fresh);
        const full = { ...ctx, stamp: ctx.stamp || now(), versionId: fresh.pipeline_version_id };
        const result = await work(state, full, fresh);
        await follow(await get('SELECT * FROM work_orders WHERE id = ?', [woId]), full);
        if (followMachines) await followMachines(woId, full.stamp);
        return result;
      }),
    );
  }

  /// The job's pieces come in at the Start, up to its target: the first
  /// time when its pipeline starts, and again if more are wanted later.
  async function enter(row, ctx = {}) {
    return change(row, 'lots_enter', ctx, async (state, full, fresh) => {
      const pieces = Number(fresh.target_qty || 0) - state.entered;
      if (pieces <= 0 || !state.g.entry) return;
      await addMove(state, { from: null, to: state.g.entry, pieces, kind: 'entered' }, full);
      await log(state, EVENT_OF.entered, `${plural(pieces)} in at ${state.g.nameOf(state.g.entry)}`,
        { to: state.g.entry, pieces }, full);
    });
  }

  /// An order taken one stage at a time before every CNC order kept its
  /// pieces step by step (owner, 2026-12-29: pieces slide through the stages
  /// in parts, 20 here and 20 there, while the rest of the order comes along).
  /// All its pieces are put where it stands: each stage it finished left done,
  /// the stage it is at holding them. It is kept as lots from then on; its
  /// reports and log stay as they were. False when there is nothing to do.
  async function convert(row, ctx = {}) {
    const woId = Number(row.id);
    return oneAtATime(woId, () =>
      withSavepoint(run, 'lots_convert', async () => {
        const fresh = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
        if (!fresh || Number(fresh.pipeline_lots || 0) === 1 || !fresh.pipeline_version_id) return false;
        const pieces = Number(fresh.target_qty || 0);
        if (!Number.isInteger(pieces) || pieces <= 0) return false;
        const state = await stateOf(fresh);
        if (state.moves.length || !state.g.entry) return false;
        const stamp = ctx.stamp || now();
        const full = { actorUserId: ctx.actorUserId ?? null, stamp, versionId: fresh.pipeline_version_id };
        const stageOf = new Map(state.stages.filter((one) => one.node_key).map((one) => [one.node_key, one]));
        const reached = (key) => ['done', 'in_progress'].includes(stageOf.get(key)?.status);
        await run('UPDATE work_orders SET pipeline_lots = 1, updated_at = ? WHERE id = ?', [stamp, woId]);
        const first = state.stages.find((one) => one.started_at);
        await addMove(state, { from: null, to: state.g.entry, pieces, kind: 'entered' },
          { ...full, occurredAt: first?.started_at || fresh.created_at || stamp });
        let at = state.g.entry;
        let cameBy = 'entered';
        for (let guard = 0; at && at !== state.g.endKey && guard <= state.g.byKey.size; guard += 1) {
          const node = state.g.byKey.get(at);
          let line = null;
          let kind = 'finished';
          let occurredAt = stamp;
          if (isStage(node)) {
            const stage = stageOf.get(at);
            if (stage?.status !== 'done') break;
            line = state.g.out.get(at)[0];
            occurredAt = stage.completed_at || stamp;
          } else if (isFloorDecision(node)) {
            // The way the order went: the one whose stage it reached.
            line = state.g.out.get(at).find((one) => reached(state.g.restingFrom(one.to)));
            kind = KINDS_BY_NODE[node.kind];
          }
          const to = line && !line.back ? state.g.restingFrom(line.to) : null;
          if (!to) break;
          if (to !== state.g.endKey && !reached(to) && !isStage(node)) break;
          await addMove(state, {
            from: at, to, pieces, kind, way: kind === 'finished' ? null : line.to,
          }, { ...full, occurredAt });
          at = to;
          cameBy = kind;
        }
        // They were being worked where they stand, not waiting to be taken.
        if (cameBy === 'finished' && at !== state.g.endKey) {
          await run(
            `INSERT INTO work_order_takes (work_order_id, node_key, pass, pieces, request_key, created_by, occurred_at, recorded_at)
             VALUES (?, ?, 0, ?, NULL, ?, ?, ?)`,
            [woId, at, pieces, full.actorUserId, stageOf.get(at)?.started_at || stamp, stamp],
          );
        }
        await log(state, 'pieces_go_on_in_parts',
          `${plural(pieces)} now go on in parts, all at ${state.g.nameOf(at)}`,
          { at, pieces }, full);
        await follow(await get('SELECT * FROM work_orders WHERE id = ?', [woId]), full);
        if (followMachines) await followMachines(woId, stamp);
        return true;
      }),
    );
  }

  /// Puts back the pieces that came in, when nothing else has happened to
  /// them: the job is given another pipeline before its floor began.
  async function unenter(row, ctx = {}) {
    return change(row, 'lots_unenter', ctx, async (state, full) => {
      if (state.moves.some((move) => move.kind !== 'entered') || state.held.length) {
        throw refusal(409, 'pipeline_under_way', `Pieces of ${state.part} are already on the floor, so its pipeline cannot be changed.`);
      }
      for (const move of state.moves.filter((one) => one.cancels_id == null)) {
        const left = Number(move.quantity_pcs) - (state.takenBack.get(Number(move.id)) || 0);
        if (left > 0) {
          await addMove(state, {
            from: move.to_key, to: null, pieces: left, kind: 'entered', cancels: Number(move.id), fromPass: Number(move.to_pass || 0),
          }, full);
        }
      }
    });
  }

  async function finishIn(state, node, pass, pieces, machineId, full) {
    const place = placeOf(node.key, pass);
    const at = `${node.name}${reworkSaid(pass)}`;
    let mine = null;
    if (machineId) {
      mine = machineAt(state, machineId, node.key, pass);
      if (pieces > openOn(mine)) {
        throw refusal(409, 'not_on_machine',
          `${mine.machine_name || 'That machine'} has ${plural(openOn(mine))} of ${state.part} left to make at ${at}.`);
      }
    } else if (pieces > state.free(place)) {
      const held = state.open.get(place) || 0;
      throw refusal(409, 'not_enough_here',
        `${plural(state.free(place))} of ${state.part} ${state.free(place) === 1 ? 'is' : 'are'} waiting at ${at}${held ? `; ${held} more are on machines and move on as they are made` : ''}.`);
    }
    const line = state.g.out.get(node.key)[0];
    const to = state.g.restingFrom(line?.to);
    const toPass = passDown(state, node, pass, line, to);
    const id = await addMove(state, {
      from: node.key, to, pieces, kind: 'finished', machineId: mine ? Number(mine.machine_id) : null, fromPass: pass, toPass,
    }, full);
    if (mine) {
      await writeMachine(mine, { completed: Number(mine.completed_qty) + pieces, scrap: Number(mine.scrap_qty) }, full.stamp);
    }
    await log(state, EVENT_OF.finished,
      `${plural(pieces)} done at ${at} → ${line?.back ? 'back to ' : ''}${state.g.nameOf(to)}${reworkSaid(toPass)}`,
      {
        from: node.key, to, pieces, moveId: id, fromPass: pass, toPass,
        ...(mine ? { machineId: Number(mine.machine_id), machineName: mine.machine_name } : {}),
      },
      full, to === state.g.endKey ? { deltaCompleted: pieces } : {});
  }

  async function scrapIn(state, node, pass, pieces, machineId, full) {
    const place = placeOf(node.key, pass);
    const at = `${node.name}${reworkSaid(pass)}`;
    let mine = null;
    if (machineId) {
      mine = machineAt(state, machineId, node.key, pass);
      if (pieces > openOn(mine)) {
        throw refusal(409, 'not_on_machine',
          `${mine.machine_name || 'That machine'} has ${plural(openOn(mine))} of ${state.part} left at ${at}.`);
      }
    } else {
      const most = isStage(node) ? state.free(place) : state.here(place);
      if (pieces > most) {
        throw refusal(409, 'not_enough_here', `${plural(most)} of ${state.part} ${most === 1 ? 'is' : 'are'} at ${at} to scrap.`);
      }
    }
    const id = await addMove(state, {
      from: node.key, to: null, pieces, kind: 'scrapped', machineId: mine ? Number(mine.machine_id) : null, fromPass: pass,
    }, full);
    if (mine) {
      await writeMachine(mine, { completed: Number(mine.completed_qty), scrap: Number(mine.scrap_qty) + pieces }, full.stamp);
    }
    await log(state, EVENT_OF.scrapped, `${plural(pieces)} scrapped at ${at}`,
      { from: node.key, pieces, moveId: id, fromPass: pass, ...(mine ? { machineId: Number(mine.machine_id) } : {}) },
      full, { deltaScrap: pieces });
  }

  /// [pieces] made at a stage, on rework [pass] (0 the first time), move on
  /// to the next node: off a machine when [machineId] names one, else of
  /// the pieces there no machine holds.
  function finish(row, { nodeKey, pass = 0, pieces, machineId = null }, ctx = {}) {
    return change(row, 'lots_finish', ctx, async (state, full) => {
      const node = restingStage(state, nodeKey, 'finished');
      await finishIn(state, node, passOf(pass), pieceCount(pieces), machineId, full);
    });
  }

  /// A report on a stage (reports.js): [write] keeps it, and a report that
  /// says done moves its pieces on, in the same change. A report sent twice
  /// moves nothing the second time.
  function report(row, { nodeKey, pass = 0 }, ctx = {}, write) {
    return change(row, 'lots_report', ctx, async (state, full) => {
      const node = restingStage(state, nodeKey, 'reported on');
      const atPass = passOf(pass);
      const written = await write(state, node, atPass, full);
      if (written?.state === 'done') {
        await finishIn(state, node, atPass, pieceCount(written.pieces, 'Pieces done'), null, full);
      }
      return written;
    });
  }

  /// The manager takes [pieces] of those waiting before a stage (owner,
  /// 2026-12-28): what he does not take keeps waiting. Sent twice with the
  /// same [requestKey], it is taken once.
  function take(row, { nodeKey, pass = 0, pieces, requestKey = null }, ctx = {}) {
    return change(row, 'lots_take', ctx, async (state, full) => {
      const node = restingStage(state, nodeKey, 'taken');
      const atPass = passOf(pass);
      const n = pieceCount(pieces, 'Pieces taken');
      const key = requestKey ? String(requestKey).trim().slice(0, 100) : null;
      if (key && (await get('SELECT id FROM work_order_takes WHERE request_key = ?', [key]))) return;
      const at = `${node.name}${reworkSaid(atPass)}`;
      const waiting = state.waiting(placeOf(node.key, atPass));
      if (n > waiting) {
        throw refusal(409, 'not_enough_waiting',
          waiting ? `${plural(waiting)} of ${state.part} ${waiting === 1 ? 'waits' : 'wait'} before ${at}.`
            : `No pieces of ${state.part} wait before ${at}.`);
      }
      await run(
        `INSERT INTO work_order_takes (work_order_id, node_key, pass, pieces, request_key, created_by, occurred_at, recorded_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
        [state.woId, node.key, atPass, n, key, full.actorUserId ?? null, full.occurredAt || full.stamp, full.stamp],
      );
      await log(state, 'pieces_taken', `${plural(n)} taken at ${at}`, { nodeKey: node.key, pass: atPass, pieces: n }, full);
    });
  }

  /// Pieces that came out bad leave the job at the place they are at.
  function scrap(row, { nodeKey, pass = 0, pieces, machineId = null }, ctx = {}) {
    return change(row, 'lots_scrap', ctx, async (state, full) => {
      const node = state.g.byKey.get(String(nodeKey || ''));
      const holds = node && state.g.rests(node) && node.kind !== 'end';
      if (!holds) throw refusal(400, 'node_not_holding', 'Pieces are scrapped at a node holding them.');
      await scrapIn(state, node, passOf(pass), pieceCount(pieces), machineId, full);
    });
  }

  /// Every piece waiting at a split or a floor decision goes down its ways,
  /// [ways] saying how many down each, in the order the ways are drawn. They
  /// must add up to the pieces there (owner, 2026-12-19).
  function divide(row, { nodeKey, pass: said = 0, ways }, ctx = {}) {
    return change(row, 'lots_divide', ctx, async (state, full) => {
      const node = state.g.byKey.get(String(nodeKey || ''));
      if (!(node?.kind === 'split' || isFloorDecision(node))) {
        throw refusal(400, 'node_not_divided', 'Pieces are divided at a split, or at a decision made on the floor.');
      }
      const pass = passOf(said);
      const lines = state.g.out.get(node.key);
      const named = `${node.name || (node.kind === 'split' ? 'the split' : 'the decision')}${reworkSaid(pass)}`;
      if (!Array.isArray(ways) || ways.length !== lines.length
        || ways.some((n) => !Number.isInteger(Number(n)) || Number(n) < 0 || String(n).trim() !== String(Number(n)))) {
        throw refusal(400, 'ways_invalid', `Say how many pieces go each way out of ${named}: ${lines.map((line) => line.label).join(', ')}.`);
      }
      const here = state.here(placeOf(node.key, pass));
      if (!here) throw refusal(409, 'nothing_here', `No pieces of ${state.part} are waiting at ${named}.`);
      const total = ways.reduce((sum, n) => sum + Number(n), 0);
      if (total !== here) {
        throw refusal(409, 'ways_do_not_add_up',
          `The ways add up to ${total}, but ${plural(here)} ${here === 1 ? 'is' : 'are'} waiting at ${named}. Divide all of them.`,
          { waiting: here, said: total });
      }
      const kind = KINDS_BY_NODE[node.kind];
      let actionId = null;
      const went = [];
      for (let i = 0; i < lines.length; i += 1) {
        const pieces = Number(ways[i]);
        if (!pieces) continue;
        const to = state.g.restingFrom(lines[i].to);
        const toPass = passDown(state, node, pass, lines[i], to);
        const id = await addMove(state, {
          from: node.key, to, pieces, kind, actionId, way: lines[i].to, fromPass: pass, toPass,
        }, full);
        actionId ??= id;
        went.push({ way: lines[i].label, to, pieces, toPass });
      }
      await log(state, EVENT_OF[kind], `${named}: ${went.map((one) => `${one.pieces} ${one.way}`).join(', ')}`,
        { from: node.key, fromPass: pass, ways: went, actionId }, full,
        { deltaCompleted: went.filter((one) => one.to === state.g.endKey).reduce((sum, one) => sum + one.pieces, 0) });
    });
  }

  /// Takes back what [moves] did, [amounts] of each (all of what stands of
  /// it when not said): pieces go back where they came from. Refused when
  /// they have moved on from where they went.
  async function takeBackIn(state, moves, full, amounts = new Map()) {
    const need = new Map();
    for (const move of moves) {
      const left = Number(move.quantity_pcs) - (state.takenBack.get(Number(move.id)) || 0);
      const n = Math.min(left, amounts.get(Number(move.id)) ?? left);
      const to = move.to_key != null ? placeOf(move.to_key, move.to_pass) : null;
      if (n > 0 && to != null) need.set(to, (need.get(to) || 0) + n);
    }
    for (const [place, n] of need) {
      const { nodeKey, pass } = placeParts(place);
      const free = nodeKey === state.g.endKey ? state.here(place) : state.free(place);
      if (n > free) {
        throw refusal(409, 'pieces_moved_on',
          `${plural(n - free)} of those went on from ${state.g.nameOf(nodeKey)}${reworkSaid(pass)}: take back what happened there first.`);
      }
    }
    let actionId = null;
    let any = false;
    for (const move of moves) {
      const left = Number(move.quantity_pcs) - (state.takenBack.get(Number(move.id)) || 0);
      const n = Math.min(left, amounts.get(Number(move.id)) ?? left);
      if (n <= 0) continue;
      any = true;
      const id = await addMove(state, {
        from: move.to_key, to: move.from_key, pieces: n, kind: move.kind,
        machineId: move.machine_id, actionId, cancels: Number(move.id), way: move.way_key ?? null,
        fromPass: Number(move.to_pass || 0), toPass: Number(move.from_pass || 0),
      }, full);
      actionId ??= id;
      if (move.machine_id != null && (move.kind === 'finished' || move.kind === 'scrapped')) {
        const mine = (await heldOf(state.woId)).find(
          (one) => Number(one.machine_id) === Number(move.machine_id) && one.node_key === move.from_key
            && Number(one.pass || 0) === Number(move.from_pass || 0),
        );
        if (mine) {
          await writeMachine(mine, {
            completed: Number(mine.completed_qty) - (move.kind === 'finished' ? n : 0),
            scrap: Number(mine.scrap_qty) - (move.kind === 'scrapped' ? n : 0),
          }, full.stamp);
        }
      }
      await log(state, 'move_taken_back',
        `${plural(n)} back to ${state.g.nameOf(move.from_key)}${reworkSaid(Number(move.from_pass || 0))}`,
        { moveId: Number(move.id), from: move.to_key, to: move.from_key, pieces: n }, full, {
          deltaCompleted: move.to_key === state.g.endKey ? -n : 0,
          deltaScrap: move.kind === 'scrapped' ? -n : 0,
        });
    }
    return any;
  }

  /// Takes back one action (a finish, a scrap, every way of one split) that
  /// was a mistake. The moves stay; new ones name them (§4 E1).
  function takeBack(row, moveId, ctx = {}) {
    return change(row, 'lots_take_back', ctx, async (state, full) => {
      const move = state.moves.find((one) => Number(one.id) === Number(moveId));
      if (!move) throw refusal(404, 'move_not_found', 'That move is not one of this order\'s.');
      if (move.cancels_id != null) throw refusal(409, 'move_is_taking_back', 'That move already takes another back.');
      if (move.kind === 'entered') throw refusal(409, 'move_kept', 'Pieces coming in are not taken back.');
      const action = Number(move.action_id ?? move.id);
      const moves = state.moves.filter((one) => one.cancels_id == null && Number(one.action_id ?? one.id) === action);
      if (!(await takeBackIn(state, moves, full))) {
        throw refusal(409, 'already_taken_back', 'That was already taken back.');
      }
    });
  }

  /// Hands [quantity] pieces waiting at stage [nodeKey] to a machine: the
  /// number it holds there afterwards. It cannot hold fewer than it has made.
  function handOut(row, { machine, quantity, nodeKey, pass: said = 0 }, ctx = {}) {
    return change(row, 'lots_hand_out', ctx, async (state, full) => {
      const node = restingStage(state, nodeKey, 'handed out');
      const pass = passOf(said);
      const place = placeOf(node.key, pass);
      const at = `${node.name}${reworkSaid(pass)}`;
      const mine = state.held.find(
        (one) => Number(one.machine_id) === Number(machine.id) && one.node_key === node.key && Number(one.pass || 0) === pass,
      );
      const holds = Number(mine?.quantity_pcs || 0);
      const made = Number(mine?.completed_qty || 0) + Number(mine?.scrap_qty || 0);
      if (quantity === holds) return;
      if (quantity < made) {
        throw refusal(409, 'already_made',
          `${machine.name} has already made ${made} pieces of ${state.part} at ${at}, so it cannot hold fewer than ${made}.`);
      }
      if (quantity - holds > state.free(place)) {
        const free = state.free(place);
        throw refusal(409, 'not_enough_left', free
          ? `Only ${plural(free)} of ${state.part} ${free === 1 ? 'is' : 'are'} waiting at ${at} to hand out.`
          : `No pieces of ${state.part} are waiting at ${at} to hand out.`);
      }
      if (mine && quantity === 0 && made === 0) {
        await run('DELETE FROM work_order_machines WHERE id = ?', [mine.id]);
      } else if (mine) {
        await run(
          `UPDATE work_order_machines SET machine_name = ?, quantity_pcs = ?, status = ?, completed_at = ?, updated_at = ?
            WHERE id = ?`,
          [
            machine.name, quantity,
            made >= quantity ? 'done' : mine.status === 'done' ? 'in_progress' : mine.status,
            made >= quantity ? mine.completed_at || full.stamp : null,
            full.stamp, mine.id,
          ],
        );
      } else {
        await run(
          `INSERT INTO work_order_machines
             (work_order_id, machine_id, machine_name, quantity_pcs, status, node_key, pass, created_by, created_at, updated_at)
           VALUES (?, ?, ?, ?, 'queued', ?, ?, ?, ?, ?)`,
          [state.woId, machine.id, machine.name, quantity, node.key, pass, full.actorUserId ?? null, full.stamp, full.stamp],
        );
      }
      await log(state, quantity > holds ? 'machine_assigned' : 'machine_released',
        quantity > holds
          ? `${quantity - holds} pcs to ${machine.name} at ${at}`
          : `${holds - quantity} pcs taken back from ${machine.name} at ${at}`,
        { machineId: machine.id, machineName: machine.name, nodeKey: node.key, pass, fromQty: holds, toQty: quantity }, full);
    });
  }

  /// A machine's count on a job kept as lots: pieces it made move on, pieces
  /// it scrapped leave; a count lowered takes back its latest moves. [body]
  /// is the progress request (machineId, nodeKey, completed / scrap as a
  /// total or a change, status).
  function progress(row, body, ctx = {}) {
    return change(row, 'lots_progress', ctx, async (state, full) => {
      const said = (key) => body[key] !== undefined && body[key] !== null && body[key] !== '';
      const machineId = Number(body.machineId) || null;
      if (!machineId) {
        throw refusal(409, 'machine_required', `Say which machine made the pieces of ${state.part}, at which stage.`);
      }
      let rows = state.held.filter((one) => Number(one.machine_id) === machineId && one.node_key);
      if (said('nodeKey')) rows = rows.filter((one) => one.node_key === String(body.nodeKey));
      if (said('pass')) rows = rows.filter((one) => Number(one.pass || 0) === passOf(body.pass));
      if (!rows.length) {
        throw refusal(409, 'machine_not_holding', `That machine holds no pieces of ${state.part}${said('nodeKey') ? ` at ${state.g.nameOf(String(body.nodeKey))}` : ''}.`);
      }
      if (rows.length > 1) {
        throw refusal(409, 'node_required',
          `${rows[0].machine_name} holds pieces of ${state.part} at ${rows.map((one) => `${state.g.nameOf(one.node_key)}${reworkSaid(Number(one.pass || 0))}`).join(' and ')}: say which stage.`);
      }
      const [mine] = rows;
      const node = state.g.byKey.get(mine.node_key);
      const pass = Number(mine.pass || 0);
      const change_ = (absolute, delta, current) =>
        said(absolute) ? Math.max(0, Number(body[absolute])) - current : said(delta) ? Number(body[delta]) : 0;
      const made = change_('completedQty', 'completedDelta', Number(mine.completed_qty));
      const bad = change_('scrapQty', 'scrapDelta', Number(mine.scrap_qty));
      if (!Number.isInteger(made) || !Number.isInteger(bad)) {
        throw refusal(400, 'quantity_invalid', 'The number of pieces is a whole number.');
      }
      if (made > 0) await finishIn(state, node, pass, made, machineId, full);
      if (bad > 0) {
        const after = await stateOf(await get('SELECT * FROM work_orders WHERE id = ?', [state.woId]));
        await scrapIn(after, node, pass, bad, machineId, full);
      }
      for (const [n, kind] of [[made, 'finished'], [bad, 'scrapped']]) {
        if (n >= 0) continue;
        const now_ = await stateOf(await get('SELECT * FROM work_orders WHERE id = ?', [state.woId]));
        const theirs = now_.moves
          .filter((one) => one.cancels_id == null && one.kind === kind && Number(one.machine_id) === machineId
            && one.from_key === node.key && Number(one.from_pass || 0) === pass)
          .reverse();
        let want = -n;
        const amounts = new Map();
        for (const one of theirs) {
          if (!want) break;
          const left = Number(one.quantity_pcs) - (now_.takenBack.get(Number(one.id)) || 0);
          const take = Math.min(left, want);
          if (take > 0) amounts.set(Number(one.id), take);
          want -= take;
        }
        if (want) throw refusal(409, 'already_made', `${mine.machine_name} has not ${kind === 'finished' ? 'made' : 'scrapped'} that many at ${node.name}.`);
        await takeBackIn(now_, theirs.filter((one) => amounts.has(Number(one.id))), full, amounts);
      }
      const status = body.status ? String(body.status).trim().toLowerCase() : null;
      if (status && ['queued', 'in_progress', 'paused'].includes(status)) {
        const fresh = (await heldOf(state.woId)).find((one) => Number(one.id) === Number(mine.id));
        if (fresh && fresh.status !== 'done' && fresh.status !== status) {
          await run('UPDATE work_order_machines SET status = ?, started_at = COALESCE(started_at, ?), updated_at = ? WHERE id = ?', [
            status, status === 'in_progress' ? full.stamp : null, full.stamp, mine.id,
          ]);
        }
      } else if (status) {
        throw refusal(400, 'invalid_status', 'A machine is started or paused; it is done when its pieces are made.');
      }
    });
  }

  return { enter, unenter, convert, finish, report, take, scrap, divide, takeBack, handOut, progress, graphOf };
}

module.exports = { createLots, jobGraph, lotsDto, project, placeOf, placeParts };
