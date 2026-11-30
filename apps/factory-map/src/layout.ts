import type { Network } from './network';

// Where everything on the map sits, worked out from the network and the
// width there is to draw in.
//
// Stations stand on one baseline in the master's order. A line running to
// the next station along stays on the baseline, beside the other lines on
// that stretch. A line that skips stations (or doubles back) leaves at 45°,
// runs level above the baseline in a lane of its own and comes down at 45°,
// so it never passes through a station it does not stop at.

export interface Point {
  x: number;
  y: number;
}

export interface Layout {
  width: number;
  height: number;
  baseline: number;
  spacing: number;
  /** Line thickness: thinner where many lines share a stretch. */
  stroke: number;
  stationAt: Map<number, Point>;
  /** A station is as tall as the lines stacked through it … */
  stationHeight: Map<number, number>;
  /** … and as wide as the lanes that leave it overhead, side by side. */
  stationBreadth: Map<number, number>;
  /** One polyline per line of the network, by line index. */
  paths: Point[][];
}

const MARGIN_X = 72;
const MARGIN_TOP = 40;
export const LABEL_BAND = 92;
export const STATION_SIZE = 46;
export const MIN_SPACING = 120;
export const MAX_SPACING = 230;

const clamp = (value: number, low: number, high: number) =>
  Math.min(high, Math.max(low, value));

const pushUnique = (list: number[], value: number) => {
  if (!list.includes(value)) list.push(value);
};

export function layoutNetwork(network: Network, width: number): Layout {
  const { stations, lines } = network;
  const count = stations.length;
  const spacing =
    count < 2
      ? MAX_SPACING
      : clamp((width - 2 * MARGIN_X) / (count - 1), MIN_SPACING, MAX_SPACING);
  const indexOf = new Map(stations.map((s, i) => [s.stage.id, i]));

  // Which lines run each baseline stretch (station i to i + 1), which need a
  // lane overhead, and which lanes meet each station on which side.
  const onStretch = new Map<number, number[]>();
  const laneOf = new Map<number, number>();
  const onRight = new Map<number, number[]>();
  const onLeft = new Map<number, number[]>();
  const listIn = (map: Map<number, number[]>, key: number) => {
    let list = map.get(key);
    if (!list) map.set(key, (list = []));
    return list;
  };
  for (const line of lines) {
    for (let s = 0; s + 1 < line.stageIds.length; s += 1) {
      const a = indexOf.get(line.stageIds[s]!)!;
      const b = indexOf.get(line.stageIds[s + 1]!)!;
      const gap = Math.abs(a - b);
      if (gap === 1) {
        pushUnique(listIn(onStretch, Math.min(a, b)), line.index);
      } else if (gap > 1) {
        if (!laneOf.has(line.index)) laneOf.set(line.index, laneOf.size + 1);
        pushUnique(listIn(onRight, Math.min(a, b)), line.index);
        pushUnique(listIn(onLeft, Math.max(a, b)), line.index);
      }
    }
  }
  for (const users of onStretch.values()) users.sort((x, y) => x - y);
  const byLane = (x: number, y: number) => laneOf.get(x)! - laneOf.get(y)!;
  for (const users of onRight.values()) users.sort(byLane);
  for (const users of onLeft.values()) users.sort(byLane);

  const busiestStretch = Math.max(
    1,
    ...[...onStretch.values()].map((users) => users.length),
  );
  const stroke = busiestStretch <= 4 ? 9 : busiestStretch <= 8 ? 7 : 5;
  const pitch = stroke + 3;

  // A lane's rise has to fit inside a two-station skip, so with many lanes
  // they sit closer together rather than climbing off the diagonal.
  const lanes = laneOf.size;
  const highest = Math.min(spacing - 24, 160);
  const laneGap = lanes === 0 ? 0 : Math.min(26, (highest - 34) / lanes);
  const laneRise = (lineIndex: number) =>
    34 + (laneOf.get(lineIndex)! - 1) * laneGap;

  const stack = (busiestStretch - 1) * pitch;
  const headroom = lanes === 0 ? 0 : 34 + (lanes - 1) * laneGap;
  const baseline = MARGIN_TOP + Math.max(headroom, stack / 2) + 34;

  const stationAt = new Map<number, Point>(
    stations.map((s, i) => [s.stage.id, { x: MARGIN_X + i * spacing, y: baseline }]),
  );

  // A line's place among the others on a stretch.
  const offsetOn = (stretch: number, lineIndex: number) => {
    const users = onStretch.get(stretch)!;
    return (users.indexOf(lineIndex) - (users.length - 1) / 2) * pitch;
  };
  // Lanes meeting a station on one side each get their own diagonal, the
  // highest lane outermost, so they nest instead of lying on one another.
  const spread = pitch * 1.42; // side by side once turned 45°
  const laneShift = (station: number, lineIndex: number, right: boolean) => {
    const users = (right ? onRight : onLeft).get(station)!;
    const rank = users.indexOf(lineIndex);
    const middle = (users.length - 1) / 2;
    return (right ? middle - rank : rank - middle) * spread;
  };

  const stationHeight = new Map<number, number>(
    stations.map((s) => [s.stage.id, STATION_SIZE]),
  );
  const stationBreadth = new Map<number, number>(
    stations.map((s, i) => [
      s.stage.id,
      Math.max(
        STATION_SIZE,
        (Math.max(onRight.get(i)?.length ?? 0, onLeft.get(i)?.length ?? 0) - 1) *
          spread +
          stroke +
          24,
      ),
    ]),
  );
  const grow = (stageId: number, offset: number) => {
    const needed = 2 * Math.abs(offset) + stroke + 20;
    if (needed > stationHeight.get(stageId)!) stationHeight.set(stageId, needed);
  };

  const paths = lines.map((line) => {
    const points: Point[] = [];
    const add = (x: number, y: number) => {
      const last = points[points.length - 1];
      if (!last || last.x !== x || last.y !== y) points.push({ x, y });
    };
    for (let s = 0; s + 1 < line.stageIds.length; s += 1) {
      const fromId = line.stageIds[s]!;
      const toId = line.stageIds[s + 1]!;
      const a = indexOf.get(fromId)!;
      const b = indexOf.get(toId)!;
      const from = stationAt.get(fromId)!;
      const to = stationAt.get(toId)!;
      if (a === b) continue; // the same stage twice in a row
      if (Math.abs(a - b) === 1) {
        const offset = offsetOn(Math.min(a, b), line.index);
        grow(fromId, offset);
        grow(toId, offset);
        add(from.x, from.y + offset);
        add(to.x, to.y + offset);
      } else {
        const rise = laneRise(line.index);
        const forward = b > a;
        const dir = forward ? 1 : -1;
        const leave = from.x + laneShift(a, line.index, forward);
        const reach = to.x + laneShift(b, line.index, !forward);
        add(leave, from.y);
        add(leave + dir * rise, from.y - rise);
        add(reach - dir * rise, to.y - rise);
        add(reach, to.y);
      }
    }
    // A one-stage route still has somewhere to be.
    if (points.length === 0 && line.stageIds.length > 0) {
      const only = stationAt.get(line.stageIds[0]!)!;
      add(only.x, only.y);
    }
    return points;
  });

  const tallest = Math.max(STATION_SIZE, ...stationHeight.values());
  return {
    width: Math.max(width, 2 * MARGIN_X + Math.max(0, count - 1) * spacing),
    height: baseline + tallest / 2 + LABEL_BAND,
    baseline,
    spacing,
    stroke,
    stationAt,
    stationHeight,
    stationBreadth,
    paths,
  };
}

/** A polyline as an SVG path with its corners rounded off. */
export function roundedPath(points: Point[], radius: number): string {
  if (points.length === 0) return '';
  const first = points[0]!;
  let d = `M${first.x} ${first.y}`;
  for (let i = 1; i < points.length; i += 1) {
    const here = points[i]!;
    const next = points[i + 1];
    if (!next) {
      d += ` L${here.x} ${here.y}`;
      break;
    }
    const before = points[i - 1]!;
    const inLength = Math.hypot(here.x - before.x, here.y - before.y);
    const outLength = Math.hypot(next.x - here.x, next.y - here.y);
    const r = Math.min(radius, inLength / 2, outLength / 2);
    if (r < 1) {
      d += ` L${here.x} ${here.y}`;
      continue;
    }
    const enter = {
      x: here.x - ((here.x - before.x) / inLength) * r,
      y: here.y - ((here.y - before.y) / inLength) * r,
    };
    const exit = {
      x: here.x + ((next.x - here.x) / outLength) * r,
      y: here.y + ((next.y - here.y) / outLength) * r,
    };
    d += ` L${enter.x} ${enter.y} Q${here.x} ${here.y} ${exit.x} ${exit.y}`;
  }
  return d;
}
