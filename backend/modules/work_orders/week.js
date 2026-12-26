'use strict';

// ---------------------------------------------------------------------------
// The owner's week (owner, 2026-12-26; skill cnc-owner-manager §0.5): a few
// plain numbers on his phone. Read off what the floor recorded at every ask,
// never stored (design philosophy §4 E5).
//
// - waits: per stage name, across every pipeline, the average time a piece
//   spent there among the pieces that left it this week (tracking.js, first
//   in first out), and how many orders wait there now. Longest first.
// - timeUps: the "time up" alerts raised this week, by stage and the machine
//   it was on (the variant picked).
// - done: orders finished this week, stages told done this week, notes left
//   this week.
// - latest: the last reports and notes, newest first ("From the floor").
//
// The week starts Monday 00:00 on the server's clock. Times are whole seconds.
// ---------------------------------------------------------------------------

const { trackVersion } = require('./tracking');

/// Monday 00:00 of the week [stamp] is in, on the server's clock.
function weekStartOf(stamp) {
  const day = new Date(stamp);
  day.setHours(0, 0, 0, 0);
  const back = (day.getDay() + 6) % 7; // Monday 0 … Sunday 6
  day.setDate(day.getDate() - back);
  return day;
}

function createWeek({ all, get, desk, now }) {
  async function summary() {
    const stamp = typeof now === 'function' ? now() : new Date().toISOString();
    const start = weekStartOf(stamp);
    const since = start.toISOString();

    // Every version jobs were taken on, read as tracking reads one.
    const rows = await all(
      `SELECT * FROM work_orders WHERE pipeline_version_id IS NOT NULL ORDER BY id`,
    );
    const byVersion = new Map();
    for (const row of rows) {
      const id = Number(row.pipeline_version_id);
      if (!byVersion.has(id)) byVersion.set(id, []);
      byVersion.get(id).push(row);
    }
    const waits = new Map();
    for (const [versionId, jobsRows] of byVersion) {
      const res = await desk.ask('process_routes.pipelines.versionGraph', { versionId }).catch(() => null);
      const graph = res?.graph;
      if (!graph) continue;
      const jobs = [];
      for (const row of jobsRows) {
        const [stages, moves] = await Promise.all([
          all('SELECT * FROM work_order_stages WHERE work_order_id = ? ORDER BY seq', [row.id]),
          Number(row.pipeline_lots || 0) === 1
            ? all('SELECT * FROM work_order_moves WHERE work_order_id = ? ORDER BY id', [row.id])
            : [],
        ]);
        jobs.push({ row, stages, moves });
      }
      const tracked = trackVersion(graph, jobs, { now: Date.parse(stamp), since: start.getTime() });
      const nameOf = new Map(graph.nodes.map((node) => [node.key, node]));
      for (const node of tracked.nodes) {
        const graphNode = nameOf.get(node.nodeKey);
        if (graphNode?.kind !== 'operation') continue;
        const name = String(graphNode.name || '').trim();
        if (!name) continue;
        const key = name.toLowerCase();
        if (!waits.has(key)) waits.set(key, { name, spentS: 0, timedPieces: 0, ordersNow: 0 });
        const one = waits.get(key);
        one.spentS += node.averageS * node.timedPieces;
        one.timedPieces += node.timedPieces;
        if (node.waiting > 0) one.ordersNow += node.orders;
      }
    }

    const timeUps = await all(
      `SELECT step_name AS stepName, machine_names AS machineNames, COUNT(*) AS times
         FROM pipeline_alerts
        WHERE kind = 'late' AND raised_at >= ?
        GROUP BY step_name, machine_names
        ORDER BY times DESC, step_name`,
      [since],
    );
    const ordersDone = await get(
      `SELECT COUNT(*) AS n FROM work_orders
        WHERE status IN ('done', 'dispatched')
          AND COALESCE(pipeline_completed_at, completed_at, updated_at) >= ?`,
      [since],
    );
    const nodesDone = await get(
      `SELECT COUNT(*) AS n FROM pipeline_alerts WHERE kind = 'done' AND raised_at >= ?`,
      [since],
    );
    const notes = await get('SELECT COUNT(*) AS n FROM work_order_node_notes WHERE recorded_at >= ?', [since]);

    // What the floor said last, newest first: the owner's "From the floor".
    const said = await all(
      `SELECT l.id, l.work_order_id, l.event_type, l.note, l.payload_json, l.actor_user_id, l.created_at,
              w.order_no, w.wo_no, w.item_name
         FROM work_order_logs l JOIN work_orders w ON w.id = l.work_order_id
        WHERE l.event_type IN ('node_reported', 'node_noted')
        ORDER BY l.id DESC LIMIT 12`,
    );
    const ids = [...new Set(said.map((one) => one.actor_user_id).filter((id) => id != null).map(Number))];
    const names = ids.length
      ? new Map((await desk.ask('accounts.users.byIds', { ids })).rows.map((user) => [Number(user.id), user.name]))
      : new Map();
    const latest = said.map((one) => {
      let payload = {};
      try {
        payload = JSON.parse(one.payload_json || '{}');
      } catch (_) {}
      return {
        id: Number(one.id),
        workOrderId: Number(one.work_order_id),
        orderNo: one.order_no || one.wo_no || '',
        itemName: one.item_name || '',
        eventType: one.event_type,
        note: one.note || '',
        payload,
        actorName: names.get(Number(one.actor_user_id)) || '',
        createdAt: one.created_at,
      };
    });

    return {
      weekStart: since,
      waits: [...waits.values()]
        .map(({ spentS, timedPieces, ...rest }) => ({
          ...rest,
          averageS: timedPieces ? Math.round(spentS / timedPieces) : 0,
          pieces: timedPieces,
        }))
        .filter((one) => one.pieces > 0 || one.ordersNow > 0)
        .sort((a, b) => b.averageS - a.averageS || b.ordersNow - a.ordersNow),
      timeUps: timeUps.map((one) => ({
        stepName: one.stepName || '',
        machineNames: one.machineNames || '',
        times: Number(one.times || 0),
      })),
      done: {
        orders: Number(ordersDone?.n || 0),
        nodes: Number(nodesDone?.n || 0),
        notes: Number(notes?.n || 0),
      },
      latest,
    };
  }

  return { summary };
}

module.exports = { createWeek, weekStartOf };
