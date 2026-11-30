import { describe, expect, it } from 'vitest';

import { layoutNetwork, MIN_SPACING, roundedPath } from './layout';
import { buildNetwork, sequenceText, stationOf, type PartRoute, type Stage } from './network';
import { sampleFactory } from './sample';

const stages: Stage[] = ['Die', 'Shearing', 'Cutting', 'Riveting', 'Packing'].map(
  (name, i) => ({ id: i + 1, code: name.toLowerCase(), name, position: i + 1 }),
);

const route = (
  partId: number,
  stageIds: number[],
  status: PartRoute['status'] = 'active',
  machineAtFirst: number | null = null,
): PartRoute => ({
  id: partId * 10,
  partId,
  version: 1,
  status,
  steps: stageIds.map((stageId, i) => ({
    stageId,
    seq: i + 1,
    stageName: '',
    machineId: i === 0 ? machineAtFirst : null,
    dieId: null,
  })),
});

const routes = [
  route(101, [1, 2, 3, 5], 'active', 7),
  route(102, [1, 2, 3, 5]),
  route(103, [1, 2, 3, 5], 'draft'),
  route(104, [1, 3, 5]), // skips Shearing, then Riveting
  route(105, [2, 3]),
];

describe('the network', () => {
  const network = buildNetwork(stages, routes);

  it('puts routes with the same stages in the same order on one line', () => {
    expect(network.lines).toHaveLength(3);
    expect(network.lines[0]!.stageIds).toEqual([1, 2, 3, 5]);
    expect(network.lines[0]!.routes).toHaveLength(3);
    expect(network.lines[0]!.draftCount).toBe(1);
    expect(network.lines[0]!.label).toBe('L1');
    expect(network.routedParts).toBe(5);
    expect(sequenceText(network, network.lines[0]!)).toBe(
      'Die → Shearing → Cutting → Packing',
    );
  });

  it('knows the parts, lines and machines that stop at a station', () => {
    const cutting = stationOf(network, 3)!;
    expect(cutting.partIds).toEqual([101, 102, 103, 104, 105]);
    expect(cutting.lineIndexes).toHaveLength(3);
    expect(stationOf(network, 1)!.machineIds).toEqual([7]);
    expect(network.busiest!.stage.name).toBe('Cutting');
  });

  it('keeps a stage no route uses as a station, marked unused', () => {
    expect(stationOf(network, 4)!.inUse).toBe(false);
    expect(network.stations).toHaveLength(5);
  });

  it('draws nothing for a retired route or an empty one', () => {
    const quiet = buildNetwork(stages, [route(1, [1, 2], 'retired'), route(2, [])]);
    expect(quiet.lines).toEqual([]);
    expect(quiet.busiest).toBeNull();
  });

  it('draws a stage the master no longer lists from the step itself', () => {
    const odd = buildNetwork(stages, [
      {
        ...route(1, [1, 99]),
        steps: [
          { stageId: 1, seq: 1, stageName: '', machineId: null, dieId: null },
          { stageId: 99, seq: 2, stageName: 'Plating', machineId: null, dieId: null },
        ],
      },
    ]);
    expect(odd.stations.at(-1)!.stage.name).toBe('Plating');
    expect(layoutNetwork(odd, 1000).stationAt.get(99)).toBeDefined();
  });
});

describe('the whole chain', () => {
  const sample = sampleFactory();
  const whole = buildNetwork(sample.stages, sample.routes, sample.zones);

  it('stands the zones before the first stage and after the last', () => {
    const names = whole.stations.map((s) => s.stage.name);
    expect(names.slice(0, 4)).toEqual(['Orders', 'Vendors', 'Reception', 'Raw store']);
    expect(names.slice(-3)).toEqual(['Finished goods', 'Dispatch', 'Clients']);
    expect(whole.stations.filter((s) => s.zone).every((s) => s.stage.id < 0)).toBe(true);
  });

  it('joins them with a trunk that is not one of the routes', () => {
    const trunks = whole.lines.filter((line) => line.trunk);
    expect(trunks).toHaveLength(2);
    expect(trunks[0]!.stageIds.at(-1)).toBe(1); // into the first stage
    expect(trunks[1]!.stageIds[0]).toBe(9); // out of the last
    expect(whole.routeLines).toHaveLength(5);
    expect(whole.routeLines.every((line) => !line.trunk)).toBe(true);
  });

  it('counts neither a zone nor the trunk as production', () => {
    const plain = buildNetwork(sample.stages, sample.routes);
    expect(whole.routedParts).toBe(plain.routedParts);
    expect(whole.busiest!.stage.name).toBe(plain.busiest!.stage.name);
    // The first stage is not made "in use" by the trunk running into it.
    const lonely = buildNetwork(sample.stages, [], sample.zones);
    expect(lonely.stations.find((s) => s.stage.id === 1)!.inUse).toBe(false);
    expect(layoutNetwork(whole, 1400).paths).toHaveLength(whole.lines.length);
  });

  it('still joins the zones when there are no stages at all', () => {
    const bare = buildNetwork([], [], sample.zones);
    expect(bare.stations).toHaveLength(7);
    expect(bare.lines).toHaveLength(1);
  });
});

describe('the layout', () => {
  const network = buildNetwork(stages, routes);
  const layout = layoutNetwork(network, 1100);

  it('stands the stations on one baseline in the master’s order', () => {
    const xs = network.stations.map((s) => layout.stationAt.get(s.stage.id)!.x);
    expect(xs).toEqual([...xs].sort((a, b) => a - b));
    for (const s of network.stations) {
      expect(layout.stationAt.get(s.stage.id)!.y).toBe(layout.baseline);
    }
  });

  it('runs a line that skips a station above it, not through it', () => {
    const skipping = network.lines.find(
      (line) => line.stageIds.length === 3 && line.stageIds[0] === 1,
    )!;
    const raised = layout.paths[skipping.index]!.filter((p) => p.y < layout.baseline);
    expect(raised).toHaveLength(4); // two skips, two raised runs
    const shearing = layout.stationAt.get(2)!;
    expect(raised[0]!.x).toBeLessThan(shearing.x);
    expect(raised[1]!.x).toBeGreaterThan(shearing.x);
    expect(layout.baseline - raised[0]!.y).toBeGreaterThan(
      layout.stationHeight.get(2)! / 2,
    );
  });

  it('runs lines that share a stretch side by side', () => {
    const ys = new Set<number>();
    for (const line of network.lines) {
      const path = layout.paths[line.index]!;
      for (let i = 0; i + 1 < path.length; i += 1) {
        if (
          path[i]!.x === layout.stationAt.get(2)!.x &&
          path[i + 1]!.x === layout.stationAt.get(3)!.x
        ) {
          ys.add(path[i]!.y);
        }
      }
    }
    expect(ys.size).toBe(2);
  });

  it('gives lanes that leave one station their own diagonals', () => {
    const sample = sampleFactory();
    const big = buildNetwork(sample.stages, sample.routes);
    const drawn = layoutNetwork(big, 1200);
    // Packing → Delivery is skipped over by four lines; no two leave from
    // the same point.
    const packing = drawn.stationAt.get(6)!;
    const leaving = new Set<number>();
    for (const path of drawn.paths) {
      for (let i = 0; i + 1 < path.length; i += 1) {
        const here = path[i]!;
        const next = path[i + 1]!;
        if (here.y === drawn.baseline && next.y < here.y && next.x > here.x &&
            Math.abs(here.x - packing.x) < 60) {
          leaving.add(here.x);
        }
      }
    }
    expect(leaving.size).toBe(4);
    expect(drawn.stationBreadth.get(6)!).toBeGreaterThan(drawn.stationBreadth.get(7)!);
  });

  it('keeps its spacing with many stages and widens the map instead', () => {
    const many = buildNetwork(
      Array.from({ length: 14 }, (_, i) => ({
        id: i + 1,
        code: `s${i}`,
        name: `Stage ${i + 1}`,
        position: i + 1,
      })),
      [],
    );
    const wide = layoutNetwork(many, 900);
    expect(wide.spacing).toBe(MIN_SPACING);
    expect(wide.width).toBeGreaterThan(900);
  });

  it('rounds the corners of a path and keeps its ends', () => {
    const d = roundedPath(
      [
        { x: 0, y: 0 },
        { x: 50, y: 0 },
        { x: 50, y: 50 },
      ],
      10,
    );
    expect(d.startsWith('M0 0')).toBe(true);
    expect(d).toContain('Q50 0 50 10');
    expect(d.endsWith('L50 50')).toBe(true);
  });
});
