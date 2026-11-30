// The factory read as a network: the process stages are its stations and the
// parts' routes are its lines. Nothing here is stored; it is a view over
// GET /api/process-stages/network.

export interface Stage {
  id: number;
  code: string;
  name: string;
  position: number;
}

export interface RouteStep {
  stageId: number;
  seq: number;
  stageName: string;
  machineId: number | null;
  dieId: number | null;
}

export interface PartRoute {
  id: number;
  partId: number;
  version: number;
  status: 'active' | 'draft' | 'retired';
  steps: RouteStep[];
}

/** A part of the business that is not a process stage but stands in the same
 * chain: the order book, the vendors, the stores, dispatch, the clients. */
export interface Zone {
  key: string;
  name: string;
  /** Where it stands: before the first stage or after the last. */
  side: 'before' | 'after';
  /** How many records it holds, or null when they could not be read. */
  count: number | null;
  /** What is counted: "orders", "vendors" … */
  noun: string;
  facts: Array<[label: string, value: string]>;
  /** The records themselves, one line each. */
  rows: string[];
}

/** Where an order line is, as far as Paper records it. */
export type OrderPlace =
  | { kind: 'zone'; key: string }
  /** In production: how much of its run is done, 0 to 1, and the step it is
   * at. The run's steps are its own pipeline's, not the process stages, so
   * this is a place along the production row and not at a named stage. */
  | { kind: 'production'; fraction: number; step: string };

export interface OrderToken {
  /** The order line's id. */
  id: number;
  orderNo: string;
  client: string;
  item: string;
  status: string;
  place: OrderPlace;
  /** The place, said in words. */
  where: string;
  facts: Array<[label: string, value: string]>;
}

/** One route shape, and the parts that follow it. */
export interface Line {
  /** Rank by parts carried, 0 first. Its number and colour come from this. */
  index: number;
  /** "L1", "L2" … so a line is never told apart by colour alone. */
  label: string;
  stageIds: number[];
  routes: PartRoute[];
  draftCount: number;
  /** The grey link that joins the zones to the stages. It carries no parts
   * and is not one of the factory's routes. */
  trunk: boolean;
}

/** One stage, and what stops at it. */
export interface Station {
  stage: Stage;
  partIds: number[];
  lineIndexes: number[];
  machineIds: number[];
  dieIds: number[];
  inUse: boolean;
  /** Set when this station is a zone, not a process stage. */
  zone: Zone | null;
}

export interface Network {
  /** Every stage of the master, in the master's order, routed or not. */
  stations: Station[];
  /** The most-travelled line first, then the trunk links. */
  lines: Line[];
  /** The lines that are routes — every line but the trunk. */
  routeLines: Line[];
  zones: Zone[];
  orders: OrderToken[];
  routedParts: number;
  /** The station most parts stop at; ties go to the earlier stage. */
  busiest: Station | null;
}

const sortedNumbers = (values: Iterable<number>) =>
  [...values].sort((a, b) => a - b);

export function buildNetwork(
  stages: Stage[],
  routes: PartRoute[],
  zones: Zone[] = [],
  orders: OrderToken[] = [],
): Network {
  const ordered = [...stages].sort(
    (a, b) => a.position - b.position || a.id - b.id,
  );
  const known = new Map(ordered.map((stage) => [stage.id, stage]));

  // Routes that share a stage sequence share a line.
  const grouped = new Map<string, PartRoute[]>();
  const sequences = new Map<string, number[]>();
  for (const route of routes) {
    if (route.status === 'retired' || route.steps.length === 0) continue;
    const steps = [...route.steps].sort((a, b) => a.seq - b.seq);
    const ids = steps.map((step) => step.stageId);
    const key = ids.join('>');
    const group = grouped.get(key) ?? [];
    group.push(route);
    grouped.set(key, group);
    sequences.set(key, ids);
    // A stage the master no longer lists but a live route still stands on:
    // drawn from what the step says, after the master's stages.
    for (const step of steps) {
      if (known.has(step.stageId)) continue;
      const stage: Stage = {
        id: step.stageId,
        code: '',
        name: step.stageName || `Stage ${step.stageId}`,
        position: Number.MAX_SAFE_INTEGER,
      };
      known.set(stage.id, stage);
      ordered.push(stage);
    }
  }

  const keys = [...grouped.keys()].sort(
    (a, b) =>
      grouped.get(b)!.length - grouped.get(a)!.length || a.localeCompare(b),
  );
  const lines: Line[] = keys.map((key, index) => {
    const members = [...grouped.get(key)!].sort((a, b) => a.partId - b.partId);
    return {
      index,
      label: `L${index + 1}`,
      stageIds: sequences.get(key)!,
      routes: members,
      draftCount: members.filter((route) => route.status === 'draft').length,
      trunk: false,
    };
  });
  const routeLines = [...lines];

  // Zones stand at either end of the stages, joined to them by a trunk: the
  // order book, vendors, reception and the raw store before the first stage;
  // finished goods, dispatch and the clients after the last. A zone's id is
  // negative so it can never be mistaken for a stage.
  const before = zones.filter((zone) => zone.side === 'before');
  const after = zones.filter((zone) => zone.side === 'after');
  const zoneId = new Map(zones.map((zone, i) => [zone.key, -(i + 1)]));
  const idsOf = (list: Zone[]) => list.map((zone) => zoneId.get(zone.key)!);
  const trunks: number[][] = [];
  const first = ordered[0];
  const last = ordered[ordered.length - 1];
  if (!first || !last) {
    trunks.push([...idsOf(before), ...idsOf(after)]);
  } else {
    if (before.length) trunks.push([...idsOf(before), first.id]);
    if (after.length) trunks.push([last.id, ...idsOf(after)]);
  }
  for (const stageIds of trunks) {
    if (stageIds.length < 2) continue;
    lines.push({
      index: lines.length,
      label: '',
      stageIds,
      routes: [],
      draftCount: 0,
      trunk: true,
    });
  }

  const stations: Station[] = ordered.map((stage) => {
    const parts = new Set<number>();
    const machines = new Set<number>();
    const dies = new Set<number>();
    const through: number[] = [];
    for (const line of routeLines) {
      if (!line.stageIds.includes(stage.id)) continue;
      through.push(line.index);
      for (const route of line.routes) {
        parts.add(route.partId);
        for (const step of route.steps) {
          if (step.stageId !== stage.id) continue;
          if (step.machineId != null) machines.add(step.machineId);
          if (step.dieId != null) dies.add(step.dieId);
        }
      }
    }
    return {
      stage,
      partIds: sortedNumbers(parts),
      lineIndexes: through,
      machineIds: sortedNumbers(machines),
      dieIds: sortedNumbers(dies),
      inUse: through.length > 0,
      zone: null,
    };
  });
  const zoneStation = (zone: Zone): Station => ({
    stage: { id: zoneId.get(zone.key)!, code: zone.key, name: zone.name, position: 0 },
    partIds: [],
    lineIndexes: [],
    machineIds: [],
    dieIds: [],
    inUse: true,
    zone,
  });
  stations.unshift(...before.map(zoneStation));
  stations.push(...after.map(zoneStation));

  let busiest: Station | null = null;
  for (const station of stations) {
    if (!station.inUse || station.zone) continue;
    if (!busiest || station.partIds.length > busiest.partIds.length) {
      busiest = station;
    }
  }

  return {
    stations,
    lines,
    routeLines,
    zones,
    orders,
    routedParts: lines.reduce((sum, line) => sum + line.routes.length, 0),
    busiest,
  };
}

export const stationOf = (network: Network, stageId: number) =>
  network.stations.find((station) => station.stage.id === stageId) ?? null;

export const sequenceText = (network: Network, line: Line) =>
  line.stageIds
    .map((id) => stationOf(network, id)?.stage.name ?? `Stage ${id}`)
    .join(' → ');
