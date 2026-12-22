'use strict';

// ---------------------------------------------------------------------------
// A pipeline drawn as a graph (doc 21; owner, 2026-12-19: "This is something
// that I've intuitively wanted the user to do and make for themselves").
//
// A pipeline has versions. A version is nodes joined by lines. A published
// version is never changed: changing it makes the next draft, so an order keeps
// the version it was taken on. A draft may break the rules while it is being
// drawn; publishing checks them all and names every one that is broken.
//
// Node kinds:
//   start      0 in, 1 out   where the pieces come in
//   operation  1 in, 1 out   work on the pieces: a stage of the stage master
//   split      1 in, 2..6    the pieces are divided, every way runs; how many
//                            go each way is typed on the floor
//   decision   1 in, 2..6    each piece goes ONE way. Decided when the order is
//                            taken (it is then a stage done one of several
//                            ways, and names that stage) or on the floor
//   merge      2.. in, 1 out the ways come back together
//   end        1 in, 0 out   the finished pieces
//
// Nothing here knows a screen: the same rules hold for every way a graph
// comes in (design philosophy §2 P2).
// ---------------------------------------------------------------------------

const KINDS = Object.freeze(['start', 'operation', 'split', 'decision', 'merge', 'end']);
const DECIDED = Object.freeze(['order', 'floor']);
const MOST_WAYS = 6;
const MOST_NODES = 80;
const MOST_MERGED = 12;
const KEY = /^[A-Za-z0-9_-]{1,40}$/;

/// The pictures a step's card can carry (doc 22 S1, the owner's Figma bubbles).
const ICONS = Object.freeze([
  'material', 'buying', 'outside', 'shipping', 'machining', 'quality', 'approval', 'wait', 'problem',
]);
const MOST_NOTE = 120;
/// Pieces may be left at a step at most this long before the owner is told.
const MOST_NOTIFY_S = 90 * 24 * 3600;
/// A way back (doc 22 S2: "if it fails, rework and inspect again, up to 2
/// times") is taken at most this many times by the same pieces.
const MOST_TIMES = 9;

/// Whether pieces wait at a node of [kind], so that being told about it means
/// something: a stage, or a choice made on the floor.
const holdsPieces = (node) => node.kind === 'operation' || (node.kind === 'decision' && node.decidedWhen === 'floor');

/// How many lines each kind takes in and gives out: [least, most].
const SHAPE = Object.freeze({
  start: { in: [0, 0], out: [1, 1] },
  operation: { in: [1, 1], out: [1, 1] },
  split: { in: [1, 1], out: [2, MOST_WAYS] },
  decision: { in: [1, 1], out: [2, MOST_WAYS] },
  merge: { in: [2, MOST_MERGED], out: [1, 1] },
  end: { in: [1, 1], out: [0, 0] },
});

const WORD = Object.freeze({
  start: 'Start',
  operation: 'A stage',
  split: 'A split',
  decision: 'A decision',
  merge: 'A merge',
  end: 'End',
});

const tidy = (value) => String(value ?? '').trim().replace(/\s+/g, ' ');
const no = (status, code, error, extra = {}) => ({ ok: false, status, code, error, ...extra });

/// Whether a node of [kind] names a stage of the stage master.
const namesStage = (node) =>
  node.kind === 'operation' || (node.kind === 'decision' && node.decidedWhen === 'order');

/// The default name of a node that needs none.
const defaultName = (kind) => (kind === 'start' ? 'Start' : kind === 'end' ? 'End product' : '');

/// [body] as sent: nodes [{ key, kind, name, decidedWhen, uses }] and lines
/// [{ from, to, label }]. Refuses what can never be drawn (an unknown kind, a
/// line to a node that is not there); leaves the rules a draft may break to
/// [check]. Names and labels tidied; uses left as sent, for readUses.
function parse(body) {
  const rawNodes = Array.isArray(body?.nodes) ? body.nodes : null;
  const rawLines = Array.isArray(body?.lines) ? body.lines : null;
  if (!rawNodes || !rawLines) {
    return no(400, 'graph_malformed', 'A pipeline is sent as its nodes and the lines between them.');
  }
  if (rawNodes.length > MOST_NODES) {
    return no(400, 'graph_large', `A pipeline has at most ${MOST_NODES} nodes.`);
  }
  const nodes = [];
  const byKey = new Map();
  for (const raw of rawNodes) {
    const key = String(raw?.key ?? '');
    if (!KEY.test(key)) {
      return no(400, 'node_key_invalid', 'Each node needs a key of letters, digits, - or _.');
    }
    if (byKey.has(key)) return no(400, 'node_key_twice', `Two nodes have the key ${key}.`);
    const kind = String(raw?.kind ?? '');
    if (!KINDS.includes(kind)) return no(400, 'node_kind_invalid', `${kind || 'A node'} is not a kind of node.`);
    const decidedWhen = kind === 'decision' ? String(raw?.decidedWhen ?? 'floor') : null;
    if (decidedWhen !== null && !DECIDED.includes(decidedWhen)) {
      return no(400, 'decision_when_invalid', 'A decision is made when the order is taken or on the floor.');
    }
    const name = tidy(raw?.name) || defaultName(kind);
    if (name.length > 60) return no(400, 'node_name_long', 'Keep a name under 60 characters.');
    const node = { key, kind, name, decidedWhen };
    if (namesStage(node) && !name) {
      return no(400, 'node_name_required', kind === 'operation' ? 'Name the stage.' : 'Name the stage it decides.');
    }
    const uses = Array.isArray(raw?.uses) ? raw.uses : [];
    if (uses.length && kind !== 'operation') {
      return no(400, 'node_uses_kind', `Only a stage is done with a machine, a bench or anything else: ${name || WORD[kind]} is not one.`);
    }
    node.uses = uses;
    const icon = String(raw?.icon ?? '');
    if (icon && !ICONS.includes(icon)) return no(400, 'node_icon_invalid', `${icon} is not a picture a step can have.`);
    const note = tidy(raw?.note);
    if (note.length > MOST_NOTE) return no(400, 'node_note_long', `Keep the line under a step under ${MOST_NOTE} characters.`);
    const notify = raw?.notifyAfterS ?? null;
    if (notify !== null) {
      if (!Number.isInteger(notify) || notify <= 0 || notify > MOST_NOTIFY_S) {
        return no(400, 'node_notify_invalid', 'Notify after a time from an hour to 90 days.');
      }
      if (!holdsPieces(node)) {
        return no(400, 'node_notify_kind', `Pieces do not wait at ${name || WORD[kind]}, so there is nothing to be told about.`);
      }
    }
    Object.assign(node, { icon, note, notifyAfterS: notify });
    nodes.push(node);
    byKey.set(key, node);
  }
  const lines = [];
  const seen = new Set();
  for (const raw of rawLines) {
    const from = String(raw?.from ?? '');
    const to = String(raw?.to ?? '');
    if (!byKey.has(from) || !byKey.has(to)) {
      return no(400, 'line_node_missing', 'A line joins two nodes of this pipeline.');
    }
    if (from === to) return no(400, 'line_self', 'A line cannot go from a node back into itself.');
    if (seen.has(`${from}>${to}`)) return no(400, 'line_twice', 'Two lines join the same nodes.');
    seen.add(`${from}>${to}`);
    const label = tidy(raw?.label);
    if (label.length > 40) return no(400, 'line_label_long', 'Keep a label under 40 characters.');
    const back = raw?.back === true || raw?.back === 1;
    const mostTimes = raw?.mostTimes ?? null;
    if (back && (!Number.isInteger(mostTimes) || mostTimes < 1 || mostTimes > MOST_TIMES)) {
      return no(400, 'line_times_invalid', `Pieces go back from 1 to ${MOST_TIMES} times.`);
    }
    if (!back && mostTimes !== null) return no(400, 'line_times_forward', 'Only a way back is taken a number of times.');
    lines.push({ from, to, label, back, mostTimes: back ? mostTimes : null });
  }
  return { ok: true, nodes, lines };
}

/// Every rule [graph] breaks, each naming the node it is about (null for the
/// pipeline as a whole), so the builder can mark it. Empty when it can be
/// published. Nodes carry stageId and repeatable once their stages are known.
function check({ nodes, lines }) {
  const problems = [];
  const say = (code, node, message) => problems.push({ code, node, message });
  const named = (node) => node.name || WORD[node.kind];

  const starts = nodes.filter((node) => node.kind === 'start');
  const ends = nodes.filter((node) => node.kind === 'end');
  if (starts.length !== 1) {
    say('start_count', starts[1]?.key ?? null, starts.length ? 'A pipeline has one Start.' : 'A pipeline needs a Start.');
  }
  if (ends.length !== 1) {
    say('end_count', ends[1]?.key ?? null, ends.length ? 'A pipeline has one End.' : 'A pipeline needs an End.');
  }

  // A way back (doc 22 S2) leaves a node as one of its lines out, but is
  // not a line into the stage it goes back to: that stage still takes one.
  const out = new Map(nodes.map((node) => [node.key, []]));
  const into = new Map(nodes.map((node) => [node.key, []]));
  const intoAll = new Map(nodes.map((node) => [node.key, []]));
  const ahead = new Map(nodes.map((node) => [node.key, []]));
  for (const line of lines) {
    out.get(line.from).push(line);
    intoAll.get(line.to).push(line);
    if (line.back) continue;
    into.get(line.to).push(line);
    ahead.get(line.from).push(line);
  }

  for (const node of nodes) {
    const shape = SHAPE[node.kind];
    const ins = into.get(node.key).length;
    const outs = out.get(node.key).length;
    if (ins < shape.in[0] || ins > shape.in[1]) {
      say('node_lines_in', node.key, linesSaid(named(node), 'into', ins, shape.in));
    }
    if (outs < shape.out[0] || outs > shape.out[1]) {
      say('node_lines_out', node.key, linesSaid(named(node), 'out of', outs, shape.out));
    }
    if (node.kind === 'split' || node.kind === 'decision') {
      const labels = new Set();
      for (const line of out.get(node.key)) {
        if (!line.label) {
          say('line_label_missing', node.key, `Name each way out of ${named(node)}.`);
          break;
        }
        const key = line.label.toLowerCase();
        if (labels.has(key)) {
          say('line_label_twice', node.key, `Two ways out of ${named(node)} are called ${line.label}.`);
          break;
        }
        labels.add(key);
      }
    }
    // An order chooses the way of a decision made when it is taken by the
    // stage the way starts with (doc 21 P3), so every way starts with one.
    if (node.kind === 'decision' && node.decidedWhen === 'order') {
      const byKey = new Map(nodes.map((one) => [one.key, one]));
      if (out.get(node.key).some((line) => !namesStage(byKey.get(line.to) || {}))) {
        say('decision_way_stage', node.key, `Each way out of ${named(node)} starts with a stage: an order chooses the way by it.`);
      }
    }
  }

  // Every node is reached from the Start and reaches the End.
  const walk = (from, next) => {
    const reached = new Set();
    const todo = from ? [from] : [];
    while (todo.length) {
      const key = todo.pop();
      if (reached.has(key)) continue;
      reached.add(key);
      for (const line of next.get(key)) todo.push(line.to);
    }
    return reached;
  };
  if (starts.length === 1) {
    const reached = walk(starts[0].key, out);
    for (const node of nodes) {
      if (!reached.has(node.key)) say('node_unreachable', node.key, `Nothing leads to ${named(node)} from the Start.`);
    }
  }
  if (ends.length === 1) {
    const back = new Map([...intoAll].map(([key, ins]) => [key, ins.map((line) => ({ to: line.from }))]));
    const reaches = walk(ends[0].key, back);
    for (const node of nodes) {
      if (!reaches.has(node.key)) say('node_dead_end', node.key, `${named(node)} does not lead to the End.`);
    }
  }

  // No way round but a way back: pieces go forward (doc 21, open question
  // 1) unless the floor sends them back on a line drawn as one (doc 22 S2).
  const left = new Map(nodes.map((node) => [node.key, into.get(node.key).length]));
  const ready = nodes.filter((node) => left.get(node.key) === 0).map((node) => node.key);
  let done = 0;
  while (ready.length) {
    const key = ready.pop();
    done += 1;
    for (const line of ahead.get(key)) {
      left.set(line.to, left.get(line.to) - 1);
      if (left.get(line.to) === 0) ready.push(line.to);
    }
  }
  if (done < nodes.length) {
    const inLoop = nodes.find((node) => left.get(node.key) > 0);
    say('pipeline_loop', inLoop.key, `${named(inLoop)} leads back round to itself. Pieces only go forward.`);
  }

  // A way back goes from a stage, or a decision made on the floor, to an
  // earlier stage, and only after someone on the floor has decided the
  // pieces go that way (owner, 2026-12-22: "if it fails, rework").
  const byKey = new Map(nodes.map((node) => [node.key, node]));
  const forwardFrom = (key) => walk(key, ahead);
  for (const line of lines.filter((one) => one.back)) {
    const from = byKey.get(line.from);
    const to = byKey.get(line.to);
    if (!(from.kind === 'operation' || (from.kind === 'decision' && from.decidedWhen === 'floor'))) {
      say('back_from', from.key, `Pieces go back from a stage, or from a decision made on the floor: ${named(from)} is neither.`);
      continue;
    }
    if (to.kind !== 'operation') {
      say('back_to', from.key, `Pieces go back to a stage, not to ${named(to)}.`);
      continue;
    }
    const after = forwardFrom(to.key);
    if (!after.has(from.key)) {
      say('back_not_back', from.key, `${named(to)} does not come before ${named(from)}: a way back goes to an earlier step.`);
      continue;
    }
    const decided = nodes.some(
      (node) => node.kind === 'decision' && node.decidedWhen === 'floor' && after.has(node.key) && forwardFrom(node.key).has(from.key),
    );
    if (!decided) {
      say('back_undecided', from.key,
        `Pieces would always go back from ${named(from)}: decide on the floor which ones go back, before it.`);
    }
  }

  // A stage once, unless the master says it repeats (as a route's steps).
  const stagesSeen = new Map();
  for (const node of nodes) {
    if (!namesStage(node) || !node.stageId) continue;
    const first = stagesSeen.get(node.stageId);
    if (first && !node.repeatable) {
      say('route_stage_repeated', node.key, `${node.name} is already in this pipeline.`);
    } else if (!first) {
      stagesSeen.set(node.stageId, node.key);
    }
  }
  return problems;
}

function linesSaid(name, way, count, [least, most]) {
  const wanted = least === most ? `${least}` : most >= MOST_MERGED ? `at least ${least}` : `${least} to ${most}`;
  const lines = (n) => `${n} line${n === 1 ? '' : 's'}`;
  if (least === 0 && most === 0) return `No line goes ${way} ${name}.`;
  return `${name} takes ${wanted} line${least === 1 && most === 1 ? '' : 's'} ${way} it, not ${lines(count)}.`;
}

/// Today's list of stages (each followed by the nodes under it, an order
/// going through one of them; doc 19 c329) as a graph: Start, each stage,
/// each main node a decision made when the order is taken whose ways meet at
/// a merge, End. [flat] is [{ stageId, uses, under }] in reading order, under
/// being the place of the main node a step is under, or null.
function listToGraph(flat) {
  const nodes = [{ key: 'start', kind: 'start', name: 'Start', stageId: null, decidedWhen: null, uses: [] }];
  const lines = [];
  let last = 'start';
  for (let i = 0; i < flat.length; i += 1) {
    if (flat[i].under !== null) continue;
    const key = `n${i + 1}`;
    const options = [];
    for (let j = i + 1; j < flat.length && flat[j].under === i; j += 1) options.push(j);
    if (!options.length) {
      nodes.push({ key, kind: 'operation', stageId: flat[i].stageId, decidedWhen: null, uses: flat[i].uses || [] });
      lines.push({ from: last, to: key, label: '' });
      last = key;
      continue;
    }
    nodes.push({ key, kind: 'decision', stageId: flat[i].stageId, decidedWhen: 'order', uses: [] });
    lines.push({ from: last, to: key, label: '' });
    const merge = `m${i + 1}`;
    for (const j of options) {
      const way = `n${j + 1}`;
      nodes.push({ key: way, kind: 'operation', stageId: flat[j].stageId, decidedWhen: null, uses: flat[j].uses || [] });
      lines.push({ from: key, to: way, label: flat[j].name || way });
      lines.push({ from: way, to: merge, label: '' });
    }
    nodes.push({ key: merge, kind: 'merge', name: '', stageId: null, decidedWhen: null, uses: [] });
    last = merge;
  }
  nodes.push({ key: 'end', kind: 'end', name: 'End product', stageId: null, decidedWhen: null, uses: [] });
  lines.push({ from: last, to: 'end', label: '' });
  return { nodes, lines };
}

/// [graph] (as read: nodes with stageId, code, name, uses) as today's list
/// of stages, for New Order until orders go through graphs (doc 21 P3): null
/// when it splits, decides on the floor, or is not a single line.
function graphToList({ nodes, lines }) {
  const byKey = new Map(nodes.map((node) => [node.key, node]));
  const out = new Map(nodes.map((node) => [node.key, []]));
  for (const line of lines) out.get(line.from)?.push(line);
  const starts = nodes.filter((node) => node.kind === 'start');
  if (starts.length !== 1) return null;
  const stages = [];
  let seq = 0;
  const stageOf = (node) => ({
    seq: (seq += 1),
    stageId: node.stageId,
    code: node.code || '',
    name: node.name,
    uses: node.uses || [],
  });
  const only = (key) => (out.get(key).length === 1 ? byKey.get(out.get(key)[0].to) : null);
  let at = only(starts[0].key);
  for (let guard = 0; at && guard <= nodes.length; guard += 1) {
    if (at.kind === 'end') return stages;
    if (at.kind === 'operation') {
      stages.push({ ...stageOf(at), options: [] });
      at = only(at.key);
      continue;
    }
    if (at.kind !== 'decision' || at.decidedWhen !== 'order') return null;
    const main = { ...stageOf(at), options: [] };
    let merge = null;
    for (const line of out.get(at.key)) {
      const way = byKey.get(line.to);
      const next = way?.kind === 'operation' ? only(way.key) : null;
      if (!next || next.kind !== 'merge' || (merge && merge !== next)) return null;
      merge = next;
      main.options.push(stageOf(way));
    }
    if (!merge || out.get(at.key).length !== (lines.filter((line) => line.to === merge.key).length)) return null;
    stages.push(main);
    at = only(merge.key);
  }
  return null;
}

/// The stages an order goes through on [graph] (as read: nodes with stageId,
/// code, name, uses; lines in the order they leave a node), one after
/// another (doc 21 P3). At each decision made when the order is taken it
/// goes the way [choices] names (a Map of the decision's stage id to the
/// stage id the way starts with), its first way when none does. Each stage
/// carries its node's key and the name of the decision it was chosen under.
///
/// `{ stages }`, or `{ refused }`: 'floor' when the pieces are split or
/// decided on the floor (doc 21 P4), 'choice' when a choice names no way of
/// that decision, 'shape' when the graph is not one an order can walk.
function orderPath({ nodes, lines }, choices = new Map()) {
  const byKey = new Map(nodes.map((node) => [node.key, node]));
  const out = new Map(nodes.map((node) => [node.key, []]));
  for (const line of lines) out.get(line.from)?.push(line);
  for (const [groupStageId, stageId] of choices) {
    const decision = nodes.find(
      (node) => node.kind === 'decision' && node.decidedWhen === 'order' && Number(node.stageId) === Number(groupStageId),
    );
    const way = decision && out.get(decision.key).find((line) => Number(byKey.get(line.to)?.stageId) === Number(stageId));
    if (!way) return { refused: 'choice' };
  }
  const starts = nodes.filter((node) => node.kind === 'start');
  if (starts.length !== 1) return { refused: 'shape' };
  const only = (key) => (out.get(key).length === 1 ? byKey.get(out.get(key)[0].to) : null);
  const stages = [];
  const under = [];
  let at = only(starts[0].key);
  for (let guard = 0; at && guard <= nodes.length; guard += 1) {
    if (at.kind === 'end') return { stages };
    if (at.kind === 'operation') {
      stages.push({
        seq: stages.length + 1,
        stageId: at.stageId,
        code: at.code || '',
        name: at.name,
        uses: at.uses || [],
        nodeKey: at.key,
        groupName: under.at(-1) || '',
      });
      at = only(at.key);
    } else if (at.kind === 'merge') {
      under.pop();
      at = only(at.key);
    } else if (at.kind === 'decision' && at.decidedWhen === 'order') {
      const ways = out.get(at.key);
      const wanted = choices.get(Number(at.stageId));
      const way = ways.find((line) => Number(byKey.get(line.to)?.stageId) === Number(wanted)) || ways[0];
      if (!way) return { refused: 'shape' };
      under.push(at.name);
      at = byKey.get(way.to);
    } else {
      return { refused: at.kind === 'split' || at.kind === 'decision' ? 'floor' : 'shape' };
    }
  }
  return { refused: 'shape' };
}

/// Whether pieces of an order going through [graph] are divided on the
/// floor: it splits, or decides on the floor (doc 21 P4). Such an order's
/// pieces are kept as lots at each node, not as one stage at a time.
const hasLots = ({ nodes }) =>
  nodes.some((node) => node.kind === 'split' || (node.kind === 'decision' && node.decidedWhen !== 'order'));

/// The stages an order goes through on a graph that splits or decides on the
/// floor (doc 21 P4): every way of a split or a floor decision, since its
/// pieces may go down any of them, and at a decision made when the order is
/// taken only the way [choices] names (the first when none does). Stages come
/// one way after another, each way whole, and what follows a merge after all
/// the ways into it. `groupName` is the order decision a stage is under.
function lotPath({ nodes, lines }, choices = new Map()) {
  const byKey = new Map(nodes.map((node) => [node.key, node]));
  const out = new Map(nodes.map((node) => [node.key, []]));
  for (const line of lines) out.get(line.from)?.push(line);
  // Pieces sent back (doc 22 S2) go through stages already listed.
  for (const [key, ways] of out) out.set(key, ways.filter((line) => !line.back));
  const chosenWay = (decision) => {
    const wanted = choices.get(Number(decision.stageId));
    const ways = out.get(decision.key);
    return ways.find((line) => Number(byKey.get(line.to)?.stageId) === Number(wanted)) || ways[0];
  };
  for (const [groupStageId, stageId] of choices) {
    const decision = nodes.find(
      (node) => node.kind === 'decision' && node.decidedWhen === 'order' && Number(node.stageId) === Number(groupStageId),
    );
    if (!decision || !out.get(decision.key).some((line) => Number(byKey.get(line.to)?.stageId) === Number(stageId))) {
      return { refused: 'choice' };
    }
  }
  const starts = nodes.filter((node) => node.kind === 'start');
  if (starts.length !== 1) return { refused: 'shape' };
  const ahead = (node) =>
    node.kind === 'decision' && node.decidedWhen === 'order' ? [chosenWay(node)].filter(Boolean) : out.get(node.key);

  // The nodes pieces can reach, and how many reachable lines lead into each.
  const reached = new Set();
  const todo = [starts[0].key];
  while (todo.length) {
    const key = todo.pop();
    if (reached.has(key) || !byKey.has(key)) continue;
    reached.add(key);
    for (const line of ahead(byKey.get(key))) todo.push(line.to);
  }
  if (![...reached].some((key) => byKey.get(key).kind === 'end')) return { refused: 'shape' };
  const waiting = new Map([...reached].map((key) => [key, 0]));
  for (const key of reached) for (const line of ahead(byKey.get(key))) waiting.set(line.to, waiting.get(line.to) + 1);

  // Ready nodes on a stack, so each way is walked whole before the next.
  const group = new Map();
  const stages = [];
  const stack = [starts[0].key];
  while (stack.length) {
    const node = byKey.get(stack.pop());
    const under = group.get(node.key) || [];
    if (node.kind === 'operation') {
      stages.push({
        seq: stages.length + 1,
        stageId: node.stageId,
        code: node.code || '',
        name: node.name,
        uses: node.uses || [],
        nodeKey: node.key,
        groupName: under.filter(Boolean).at(-1) || '',
      });
    }
    const ways = ahead(node);
    const opened = node.kind === 'decision' && node.decidedWhen === 'order' ? [...under, node.name]
      : node.kind === 'split' || node.kind === 'decision' ? [...under, '']
        : node.kind === 'merge' ? under.slice(0, -1) : under;
    for (let i = ways.length - 1; i >= 0; i -= 1) {
      const to = ways[i].to;
      if (!group.has(to)) group.set(to, opened);
      waiting.set(to, waiting.get(to) - 1);
      if (waiting.get(to) === 0) stack.push(to);
    }
  }
  return { stages };
}

/// Whether an order can go through [graph]: from its Start, and down every
/// way of every decision made when the order is taken, to the End. One that
/// splits or decides on the floor keeps its pieces as lots (doc 21 P4).
function takesOrders(graph) {
  const { nodes, lines } = graph;
  const walk = hasLots(graph) ? lotPath : orderPath;
  const byKey = new Map(nodes.map((node) => [node.key, node]));
  for (const decision of nodes.filter((node) => node.kind === 'decision' && node.decidedWhen === 'order')) {
    for (const line of lines.filter((one) => one.from === decision.key)) {
      const first = byKey.get(line.to);
      if (!first || !namesStage(first)) return false;
      if (walk(graph, new Map([[Number(decision.stageId), Number(first.stageId)]])).refused) return false;
    }
  }
  const walked = walk(graph);
  return !walked.refused && walked.stages.length > 0;
}

/// What a graph is, for telling two apart: a save that changes nothing makes
/// no new version.
function signature({ nodes, lines }) {
  return JSON.stringify({
    nodes: nodes.map((node) => [
      node.key,
      node.kind,
      node.stageId ?? null,
      namesStage(node) ? '' : node.name || '',
      node.decidedWhen ?? null,
      (node.uses || []).map((use) => [use.kind, use.id ?? null, use.kind === 'other' ? use.name : '']),
    ]),
    lines: lines.map((line) => [line.from, line.to, line.label || '', line.back ? line.mostTimes : 0]),
  });
}

/// Writes [graph] as version [versionId], replacing what it had. Nodes carry
/// stageId (stages already in the master) and uses already checked.
async function writeGraph(run, versionId, { nodes, lines }) {
  await run('DELETE FROM stage_pipeline_node_uses WHERE version_id = ?', [versionId]);
  await run('DELETE FROM stage_pipeline_lines WHERE version_id = ?', [versionId]);
  await run('DELETE FROM stage_pipeline_nodes WHERE version_id = ?', [versionId]);
  for (let i = 0; i < nodes.length; i += 1) {
    const node = nodes[i];
    await run(
      `INSERT INTO stage_pipeline_nodes
         (version_id, node_key, position, kind, stage_id, label, decided_when, icon, note, notify_after_s)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [
        versionId,
        node.key,
        i + 1,
        node.kind,
        namesStage(node) ? node.stageId : null,
        namesStage(node) ? '' : node.name || defaultName(node.kind),
        node.decidedWhen ?? null,
        node.icon || '',
        node.note || '',
        node.notifyAfterS ?? null,
      ],
    );
    const uses = node.uses || [];
    for (let j = 0; j < uses.length; j += 1) {
      await run(
        `INSERT INTO stage_pipeline_node_uses (version_id, node_key, position, kind, ref_id, name)
         VALUES (?, ?, ?, ?, ?, ?)`,
        [versionId, node.key, j + 1, uses[j].kind, uses[j].kind === 'other' ? null : uses[j].id, uses[j].name],
      );
    }
  }
  const positions = new Map();
  for (const line of lines) {
    const position = (positions.get(line.from) || 0) + 1;
    positions.set(line.from, position);
    await run(
      `INSERT INTO stage_pipeline_lines (version_id, from_key, to_key, position, label, back, most_times)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
      [versionId, line.from, line.to, position, line.label || '', line.back ? 1 : 0, line.back ? line.mostTimes : null],
    );
  }
}

module.exports = {
  ICONS,
  MOST_TIMES,
  holdsPieces,
  hasLots,
  lotPath,
  KINDS,
  DECIDED,
  MOST_WAYS,
  MOST_NODES,
  namesStage,
  parse,
  check,
  listToGraph,
  graphToList,
  orderPath,
  takesOrders,
  signature,
  writeGraph,
};
