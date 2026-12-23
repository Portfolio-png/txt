'use strict';

// ---------------------------------------------------------------------------
// The owner is told when pieces wait at a step too long (doc 22 S3; owner,
// 2026-12-22: "let's say 2 days are over or coming to be over … for this
// order ID, this 'check material'").
//
// A step's notify time (stage_pipeline_nodes.notify_after_s, set on its card)
// counts from when the pieces got there:
//   - a job kept as lots (doc 21 P4): the oldest of its pieces still waiting
//     at the step, first in, first out, on its own pass (a rework brings
//     pieces back, and their clock starts again);
//   - a job that goes one stage at a time: when its stage was started.
// 'soon' is raised when a quarter of the time is left, 'late' when it is
// over; a late one closes the soon one. Each is raised once for each arrival
// (the arrival's time is part of its key), and cleared when the pieces leave
// or the order is closed. Only super admins read them.
//
// 'done' (doc 22, "Version 1"; owner, 2026-12-22: "if the operator working
// on it has given the status completed, then the owner will get the
// notification") is raised for every stage the order's log says was done in
// the last day, with who did it, and put away a day after it was raised.
//
// Read off what the floor recorded at every check; the alerts themselves are
// the only thing written, so what the owner was told stays as it was told.
// ---------------------------------------------------------------------------

const crypto = require('crypto');
const { jobGraph, placeOf } = require('./lots');
const { standingMoves } = require('./tracking');

/// How much of the time is left when 'soon' is raised.
const SOON_LEFT = 0.25;
/// How often the server looks (milliseconds).
const CHECK_EVERY_MS = 5 * 60 * 1000;
/// At most this many steps are named after "Next:".
const MOST_NEXT = 4;
/// How far back a check looks for stages done, and how long a 'done' alert
/// stays (milliseconds).
const DONE_KEPT_MS = 24 * 3600 * 1000;

const CLOSED = ['done', 'dispatched', 'cancelled'];

const ms = (stamp) => {
  const out = Date.parse(stamp || '');
  return Number.isFinite(out) ? out : null;
};

const plural = (n, word) => `${n} ${word}${n === 1 ? '' : 's'}`;

/// "2 days", "1 day 4 hours", "5 hours", "40 minutes".
function waited(seconds) {
  const s = Math.max(0, Math.floor(seconds));
  const days = Math.floor(s / 86400);
  const hours = Math.floor((s % 86400) / 3600);
  const minutes = Math.floor((s % 3600) / 60);
  if (days) return hours ? `${plural(days, 'day')} ${plural(hours, 'hour')}` : plural(days, 'day');
  if (hours) return plural(hours, 'hour');
  return plural(Math.max(1, minutes), 'minute');
}

/// The steps after [key] on the drawing, by forward lines: stages and the
/// question of a decision, up to the end or a split.
function nextOnGraph(graph, key) {
  const byKey = new Map(graph.nodes.map((node) => [node.key, node]));
  const out = new Map(graph.nodes.map((node) => [node.key, []]));
  for (const line of graph.lines) if (!line.back) out.get(line.from)?.push(line);
  const names = [];
  const seen = new Set([key]);
  let ways = out.get(key) || [];
  while (ways.length === 1 && names.length <= MOST_NEXT) {
    const at = byKey.get(ways[0].to);
    if (!at || seen.has(at.key) || at.kind === 'end') break;
    seen.add(at.key);
    if (at.kind === 'operation' || at.kind === 'decision' || at.kind === 'split') names.push(at.name || 'a step');
    if (at.kind === 'split' || (at.kind === 'decision' && at.decidedWhen === 'floor')) break;
    ways = out.get(at.key) || [];
    // A decision made when the order was taken goes the one way it was given;
    // with that unknown here, the list stops.
    if (at.kind === 'decision' && ways.length !== 1) break;
  }
  return names;
}

/// What a step is called on a phone: an option of a node is said with its
/// node, "Material · Client procured" (doc 22, "Version 1").
function titleOf(graph, key) {
  const byKey = new Map(graph.nodes.map((node) => [node.key, node]));
  const node = byKey.get(key);
  const name = node?.name || 'A step';
  const into = graph.lines.filter((line) => line.to === key && !line.back);
  const from = into.length === 1 ? byKey.get(into[0].from) : null;
  return from?.kind === 'decision' && from.decidedWhen !== 'order' && from.name ? `${from.name} · ${name}` : name;
}

const said = (names) => {
  if (!names.length) return 'done';
  return names.length > MOST_NEXT
    ? `${names.slice(0, MOST_NEXT).join(' → ')} → …`
    : names.join(' → ');
};

/// Where pieces of one job wait now, and since when:
/// [{ nodeKey, pass, pieces, since (the arrival's own stamp), machines, next }].
function waitingOf({ row, stages, moves, machines }, graph) {
  const nodes = new Map(graph.nodes.map((node) => [node.key, node]));
  const onMachines = (key, pass) => [
    ...new Set(
      machines
        .filter((one) => one.node_key === key && Number(one.pass || 0) === pass
          && Number(one.quantity_pcs) > Number(one.completed_qty || 0) + Number(one.scrap_qty || 0))
        .map((one) => one.machine_name)
        .filter(Boolean),
    ),
  ];

  if (Number(row.pipeline_lots || 0) !== 1) {
    const at = stages.find((stage) => stage.status === 'in_progress');
    if (!at?.node_key || !at.started_at || !nodes.has(at.node_key)) return [];
    const after = stages
      .filter((stage) => Number(stage.seq) > Number(at.seq) && stage.status === 'waiting')
      .map((stage) => stage.stage_name);
    return [{
      nodeKey: at.node_key,
      pass: 0,
      pieces: Math.max(0, Number(row.target_qty || 0) - Number(row.scrap_qty || 0)),
      since: at.started_at,
      machines: at.machine_name ? [at.machine_name] : [],
      next: after,
    }];
  }

  // Kept as lots: first in, first out at every place, as the floor numbers.
  const g = jobGraph(graph, stages);
  const queues = new Map();
  const queueOf = (key, pass) => {
    const place = placeOf(key, pass);
    if (!queues.has(place)) queues.set(place, { key, pass, pieces: [] });
    return queues.get(place).pieces;
  };
  for (const move of standingMoves(moves)) {
    if (move.from_key != null) {
      const queue = queueOf(move.from_key, Number(move.from_pass || 0));
      let want = move.pieces;
      while (want > 0 && queue.length) {
        const take = Math.min(want, queue[0].pieces);
        queue[0].pieces -= take;
        want -= take;
        if (!queue[0].pieces) queue.shift();
      }
    }
    if (move.to_key != null && move.to_key !== g.endKey) {
      queueOf(move.to_key, Number(move.to_pass || 0)).push({
        since: move.occurred_at,
        pieces: move.pieces,
      });
    }
  }
  const found = [];
  for (const { key, pass, pieces: queue } of queues.values()) {
    const pieces = queue.reduce((sum, one) => sum + one.pieces, 0);
    if (!pieces || !nodes.has(key)) continue;
    const first = queue.filter((one) => one.pieces > 0)
      .sort((a, b) => (ms(a.since) ?? 0) - (ms(b.since) ?? 0))[0];
    found.push({
      nodeKey: key,
      pass,
      pieces,
      since: first.since,
      machines: onMachines(key, pass),
      next: nextOnGraph(graph, key),
    });
  }
  return found;
}

const alertDto = (row) => ({
  id: Number(row.id),
  workOrderId: Number(row.work_order_id),
  woNo: row.wo_no || '',
  orderNo: row.order_no || '',
  itemName: row.item_name || '',
  nodeKey: row.node_key,
  pass: Number(row.pass || 0),
  kind: row.kind,
  waitingSince: row.waiting_since,
  dueAt: row.due_at,
  raisedAt: row.raised_at,
  pieces: Number(row.pieces || 0),
  stepName: row.step_name || '',
  machineNames: row.machine_names || '',
  nextSteps: row.next_steps || '',
  message: row.message,
});

function createAlerts({ get, all, run, desk, refusal, now }) {
  const stampNow = () => (typeof now === 'function' ? now() : new Date().toISOString());

  /// Raises what is due at [at] (an ISO time; now when not given) and clears
  /// what no longer waits. Returns the ids raised and how many were cleared.
  async function check({ at } = {}) {
    const stamp = at == null || at === '' ? stampNow() : String(at);
    const nowMs = ms(stamp);
    if (nowMs == null) throw refusal(400, 'time_invalid', 'Say the time as a date and time.');
    const iso = new Date(nowMs).toISOString();

    const jobs = await all(
      `SELECT * FROM work_orders
        WHERE pipeline_version_id IS NOT NULL
          AND status NOT IN (${CLOSED.map(() => '?').join(', ')})
        ORDER BY id`,
      CLOSED,
    );
    const graphs = new Map();
    const graphOf = async (versionId) => {
      if (!graphs.has(versionId)) {
        const res = await desk
          .ask('process_routes.pipelines.versionGraph', { versionId })
          .catch(() => null);
        graphs.set(versionId, res?.graph || null);
      }
      return graphs.get(versionId);
    };

    const waiting = new Set();
    const raised = [];
    for (const row of jobs) {
      const graph = await graphOf(Number(row.pipeline_version_id));
      if (!graph) continue;
      const timed = graph.nodes.some((node) => Number(node.notifyAfterS || 0) > 0);
      if (!timed) continue;
      const [stages, moves, machines] = await Promise.all([
        all('SELECT * FROM work_order_stages WHERE work_order_id = ? ORDER BY seq', [row.id]),
        Number(row.pipeline_lots || 0) === 1
          ? all('SELECT * FROM work_order_moves WHERE work_order_id = ? ORDER BY id', [row.id])
          : [],
        all('SELECT * FROM work_order_machines WHERE work_order_id = ?', [row.id]),
      ]);
      const nodes = new Map(graph.nodes.map((node) => [node.key, node]));
      for (const here of waitingOf({ row, stages, moves, machines }, graph)) {
        const node = nodes.get(here.nodeKey);
        const limitS = Number(node?.notifyAfterS || 0);
        const sinceMs = ms(here.since);
        if (!(limitS > 0) || sinceMs == null) continue;
        waiting.add([row.id, here.nodeKey, here.pass, here.since].join('|'));
        const dueMs = sinceMs + limitS * 1000;
        const soonMs = dueMs - limitS * 1000 * SOON_LEFT;
        const kind = nowMs >= dueMs ? 'late' : nowMs >= soonMs ? 'soon' : null;
        if (!kind) continue;

        const step = titleOf(graph, here.nodeKey);
        const stepName = here.pass ? `${step} (rework ${here.pass})` : step;
        const machineNames = here.machines.join(', ');
        const nextSteps = said(here.next);
        const order = row.order_no || row.wo_no || `Order ${row.id}`;
        const part = row.item_name || 'Part';
        const left = Math.round((dueMs - nowMs) / 1000);
        // Order, node, status (doc 22, "Version 1": no pieces).
        const message = `${order} · ${part} — ${stepName}`
          + `${machineNames ? ` on ${machineNames}` : ''}: `
          + `${kind === 'late' ? 'time up' : `due in ${waited(left)}`}, waiting ${waited((nowMs - sinceMs) / 1000)}`
          + `. Next: ${nextSteps}`;
        const res = await run(
          `INSERT OR IGNORE INTO pipeline_alerts (
             work_order_id, node_key, pass, kind, waiting_since, due_at, raised_at,
             pieces, step_name, machine_names, next_steps, message
           ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
          [
            row.id, here.nodeKey, here.pass, kind, here.since, new Date(dueMs).toISOString(), iso,
            here.pieces, stepName, machineNames, nextSteps, message,
          ],
        );
        if (res?.changes) raised.push(Number(res.lastID));
        if (kind === 'late') {
          // The soon one is said again by the late one.
          await run(
            `UPDATE pipeline_alerts SET cleared_at = ?
              WHERE work_order_id = ? AND node_key = ? AND pass = ? AND waiting_since = ?
                AND kind = 'soon' AND cleared_at IS NULL`,
            [iso, row.id, here.nodeKey, here.pass, here.since],
          );
        }
      }
    }

    raised.push(...(await raiseDone(nowMs, iso, graphOf)));

    // What no longer waits: the pieces left, or the order was closed. A done
    // one is put away a day after it was raised.
    let cleared = 0;
    const open = await all('SELECT * FROM pipeline_alerts WHERE cleared_at IS NULL');
    for (const alert of open) {
      if (alert.kind === 'done') {
        if (nowMs - (ms(alert.raised_at) ?? nowMs) < DONE_KEPT_MS) continue;
        await run('UPDATE pipeline_alerts SET cleared_at = ? WHERE id = ?', [iso, alert.id]);
        cleared += 1;
        continue;
      }
      const key = [alert.work_order_id, alert.node_key, Number(alert.pass || 0), alert.waiting_since].join('|');
      if (waiting.has(key)) continue;
      await run('UPDATE pipeline_alerts SET cleared_at = ? WHERE id = ?', [iso, alert.id]);
      cleared += 1;
    }
    return { raised, cleared };
  }

  /// A 'done' alert for each stage the log says was done in the last day:
  /// pieces finished at a stage (a job kept as lots), or a stage left for a
  /// later one (one stage at a time). Each is raised once.
  async function raiseDone(nowMs, iso, graphOf) {
    const since = new Date(nowMs - DONE_KEPT_MS).toISOString();
    const logs = await all(
      `SELECT l.id, l.event_type, l.payload_json, l.actor_user_id, l.created_at,
              w.id AS wo_id, w.wo_no, w.order_no, w.item_name, w.pipeline_version_id
         FROM work_order_logs l
         JOIN work_orders w ON w.id = l.work_order_id
        WHERE l.event_type IN ('pieces_finished', 'stage_exited')
          AND l.created_at >= ? AND l.created_at <= ?
          AND w.pipeline_version_id IS NOT NULL
        ORDER BY l.id`,
      [since, iso],
    );
    if (!logs.length) return [];
    const ids = [...new Set(logs.map((log) => log.actor_user_id).filter((id) => id != null).map(Number))];
    const names = ids.length
      ? new Map(((await desk.ask('accounts.users.byIds', { ids }).catch(() => null))?.rows || [])
        .map((user) => [Number(user.id), user.name]))
      : new Map();
    const raised = [];
    for (const log of logs) {
      let payload = {};
      try {
        payload = JSON.parse(log.payload_json || '{}');
      } catch (_) {}
      const graph = await graphOf(Number(log.pipeline_version_id));
      if (!graph) continue;
      let nodeKey = null;
      let pass = 0;
      if (log.event_type === 'pieces_finished') {
        nodeKey = payload.from || null;
        pass = Number(payload.fromPass || 0);
      } else {
        // Left for a later stage, not put back to an earlier one.
        const stage = await get(
          'SELECT node_key, status FROM work_order_stages WHERE work_order_id = ? AND seq = ?',
          [log.wo_id, Number(payload.seq)],
        );
        if (stage?.status === 'done') nodeKey = stage.node_key || null;
      }
      if (!nodeKey || !graph.nodes.some((node) => node.key === nodeKey && node.kind === 'operation')) continue;
      const step = titleOf(graph, nodeKey);
      const stepName = pass ? `${step} (rework ${pass})` : step;
      const by = names.get(Number(log.actor_user_id)) || '';
      const nextSteps = said(nextOnGraph(graph, nodeKey));
      const order = log.order_no || log.wo_no || `Order ${log.wo_id}`;
      const part = log.item_name || 'Part';
      const message = `${order} · ${part} — ${stepName}: done${by ? ` by ${by}` : ''}. Next: ${nextSteps}`;
      const res = await run(
        `INSERT OR IGNORE INTO pipeline_alerts (
           work_order_id, node_key, pass, kind, waiting_since, due_at, raised_at,
           pieces, step_name, machine_names, next_steps, message
         ) VALUES (?, ?, ?, 'done', ?, ?, ?, ?, ?, '', ?, ?)`,
        [
          log.wo_id, nodeKey, pass, log.created_at, log.created_at, iso,
          Math.max(0, Number(payload.pieces || 0)), stepName, nextSteps, message,
        ],
      );
      if (res?.changes) raised.push(Number(res.lastID));
    }
    return raised;
  }

  /// The alerts still open: neither cleared nor dismissed, latest first.
  async function list() {
    const rows = await all(
      `SELECT a.*, w.wo_no, w.order_no, w.item_name
         FROM pipeline_alerts a
         JOIN work_orders w ON w.id = a.work_order_id
        WHERE a.cleared_at IS NULL AND a.dismissed_at IS NULL
        ORDER BY a.raised_at DESC, a.id DESC`,
    );
    return rows.map(alertDto);
  }

  async function dismiss(id, { actorUserId = null } = {}) {
    const row = await get('SELECT id FROM pipeline_alerts WHERE id = ?', [Number(id)]);
    if (!row) throw refusal(404, 'alert_not_found', 'That alert is not there any more.');
    await run(
      'UPDATE pipeline_alerts SET dismissed_at = COALESCE(dismissed_at, ?), dismissed_by = COALESCE(dismissed_by, ?) WHERE id = ?',
      [stampNow(), actorUserId, row.id],
    );
    return { dismissed: true };
  }

  const hashKey = (key) => crypto.createHash('sha256').update(String(key)).digest('hex');

  // A phone's own key for the alerts (doc 22 S4): shown once, kept as a hash.
  async function addDevice({ userId, label = '' }) {
    const at = stampNow();
    await run(
      'UPDATE pipeline_alert_devices SET revoked_at = ? WHERE user_id = ? AND revoked_at IS NULL',
      [at, userId],
    );
    const key = `pak_${crypto.randomBytes(32).toString('base64url')}`;
    const res = await run(
      'INSERT INTO pipeline_alert_devices (user_id, key_hash, label, created_at) VALUES (?, ?, ?, ?)',
      [userId, hashKey(key), String(label || '').slice(0, 80), at],
    );
    return { deviceId: Number(res.lastID), key };
  }

  async function revokeDevice(id, { userId }) {
    const row = await get('SELECT id, user_id, revoked_at FROM pipeline_alert_devices WHERE id = ?', [id]);
    if (!row || Number(row.user_id) !== Number(userId)) {
      throw refusal(404, 'alert_device_not_found', 'That phone is not set up for alerts.');
    }
    if (!row.revoked_at) {
      await run('UPDATE pipeline_alert_devices SET revoked_at = ? WHERE id = ?', [stampNow(), id]);
    }
    return { revoked: true };
  }

  // What the phone asks for. Null when the key is unknown or ended, or its
  // person is no longer an active super admin: the route answers 401.
  async function feed(key) {
    const text = String(key || '').trim();
    if (!text.startsWith('pak_') || text.length < 20) return null;
    const device = await get(
      'SELECT id, user_id FROM pipeline_alert_devices WHERE key_hash = ? AND revoked_at IS NULL',
      [hashKey(text)],
    );
    if (!device) return null;
    const res = await desk.ask('accounts.users.get', { id: Number(device.user_id) });
    const user = res && res.row;
    if (!user || !Number(user.is_active) || user.role !== 'super_admin') return null;
    await run('UPDATE pipeline_alert_devices SET last_used_at = ? WHERE id = ?', [stampNow(), device.id]);
    await check();
    return list();
  }

  return { check, list, dismiss, addDevice, revokeDevice, feed };
}

module.exports = { createAlerts, waitingOf, nextOnGraph, titleOf, waited, CHECK_EVERY_MS, SOON_LEFT, DONE_KEPT_MS };
