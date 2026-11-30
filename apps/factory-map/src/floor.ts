import {
  inkOf,
  stationCount,
  stationTitle,
  type MapHandlers,
  type Selection,
} from './map';
import type { Network } from './network';

// The same network drawn as a factory floor seen from above and to one side:
// every stage is a machine block on a slab, every route is a conveyor.
//
// The floor is laid out flat first, in floor units, and only then turned into
// the isometric picture. Machines stand in one row in the master's order. A
// route to the next machine is a stripe on the conveyor between the two; a
// route that skips machines leaves by the front, runs along an aisle of its
// own and comes back in, so it never passes through a machine it skips.

interface P {
  x: number;
  y: number;
}

const SVG = 'http://www.w3.org/2000/svg';
const CELL = 150; // machine to machine
const DEPTH = 66; // a machine, front to back
const AISLE = 96; // the first aisle, from the machine row
const AISLE_GAP = 26;
const STRIPE = 7;
const PITCH = STRIPE + 3;
const COS = Math.cos(Math.PI / 6);
const SIN = Math.sin(Math.PI / 6);

/** Floor (x along the row, y toward the viewer, z up) to the page. */
const iso = (x: number, y: number, z = 0): P => ({
  x: (x - y) * COS,
  y: (x + y) * SIN - z,
});

function svg<K extends keyof SVGElementTagNameMap>(
  tag: K,
  attrs: Record<string, string | number> = {},
): SVGElementTagNameMap[K] {
  const node = document.createElementNS(SVG, tag);
  for (const [name, value] of Object.entries(attrs)) {
    node.setAttribute(name, `${value}`);
  }
  return node;
}

const points = (list: P[]) => list.map((p) => `${p.x},${p.y}`).join(' ');
const polygon = (list: P[], fill: string, extra: Record<string, string | number> = {}) =>
  svg('polygon', { points: points(list), fill, ...extra });

/** A box standing on the floor: its top and the two faces that can be seen. */
function box(
  cx: number,
  cy: number,
  w: number,
  d: number,
  z0: number,
  z1: number,
  colors: { top: string; front: string; side: string },
): SVGGElement {
  const x0 = cx - w / 2;
  const x1 = cx + w / 2;
  const y0 = cy - d / 2;
  const y1 = cy + d / 2;
  const g = svg('g');
  g.append(
    // the face toward the viewer's left (y = y1)
    polygon(
      [iso(x0, y1, z0), iso(x1, y1, z0), iso(x1, y1, z1), iso(x0, y1, z1)],
      colors.front,
    ),
    // the face toward the viewer's right (x = x1)
    polygon(
      [iso(x1, y0, z0), iso(x1, y1, z0), iso(x1, y1, z1), iso(x1, y0, z1)],
      colors.side,
    ),
    polygon(
      [iso(x0, y0, z1), iso(x1, y0, z1), iso(x1, y1, z1), iso(x0, y1, z1)],
      colors.top,
    ),
  );
  return g;
}

const BODY = { top: '#f7f8fb', front: '#dfe3ec', side: '#c4cad9' };
const BAND = { top: '#2f4f8f', front: '#2f4f8f', side: '#24407a' };
const STORE = { top: '#e9dcc4', front: '#d8c6a4', side: '#bfab86' };
const ROOF = { top: '#39445c', front: '#2c3548', side: '#232b3b' };
const STEEL = { top: '#b9c0cf', front: '#8f98ab', side: '#6f788c' };
const CRATE = { top: '#e6bd8a', front: '#cf9c63', side: '#b5834d' };

export interface FloorLayout {
  /** One flat polyline per line, in floor units. */
  paths: P[][];
  /** The machine's breadth along the row, by stage id. */
  breadth: Map<number, number>;
  /** How far forward the aisles reach. */
  frontEdge: number;
  rowLength: number;
}

/** The sizes a floor is laid out with, in whatever units the drawing uses. */
export interface FloorDims {
  cell: number; // machine to machine
  aisle: number; // the first aisle, from the machine row
  aisleGap: number;
  pitch: number; // one stripe to the next
  breadth: number; // the least a machine is wide
  margin: number; // past the last aisle
}

const FLAT: FloorDims = {
  cell: CELL,
  aisle: AISLE,
  aisleGap: AISLE_GAP,
  pitch: PITCH,
  breadth: 68,
  margin: 44,
};

export function layoutFloor(network: Network, dims: FloorDims = FLAT): FloorLayout {
  const { cell: CELL, aisle: AISLE, aisleGap: AISLE_GAP, pitch: PITCH } = dims;
  const { stations, lines } = network;
  const indexOf = new Map(stations.map((s, i) => [s.stage.id, i]));
  const onStretch = new Map<number, number[]>();
  const laneOf = new Map<number, number>();
  const leaving = new Map<number, number[]>(); // lanes at their near end
  const arriving = new Map<number, number[]>(); // lanes at their far end
  const listIn = (map: Map<number, number[]>, key: number) => {
    let list = map.get(key);
    if (!list) map.set(key, (list = []));
    return list;
  };
  const pushUnique = (list: number[], value: number) => {
    if (!list.includes(value)) list.push(value);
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
        pushUnique(listIn(leaving, Math.min(a, b)), line.index);
        pushUnique(listIn(arriving, Math.max(a, b)), line.index);
      }
    }
  }
  for (const users of onStretch.values()) users.sort((x, y) => x - y);
  const byLane = (x: number, y: number) => laneOf.get(x)! - laneOf.get(y)!;
  for (const users of leaving.values()) users.sort(byLane);
  for (const users of arriving.values()) users.sort(byLane);

  const aisleOf = (lineIndex: number) =>
    AISLE + (laneOf.get(lineIndex)! - 1) * AISLE_GAP;
  // Aisles nest: at a machine, the lanes arriving take the left of its front
  // and the lanes leaving take the right, the furthest aisle nearest the
  // middle on both, so no two cross.
  const shift = (station: number, lineIndex: number, isLeaving: boolean) => {
    const users = (isLeaving ? leaving : arriving).get(station)!;
    const fromMiddle = users.length - 1 - users.indexOf(lineIndex);
    const out = PITCH / 2 + fromMiddle * PITCH;
    return isLeaving ? out : -out;
  };

  const breadth = new Map<number, number>(
    stations.map((s, i) => [
      s.stage.id,
      Math.max(
        dims.breadth,
        2 *
          Math.max(leaving.get(i)?.length ?? 0, arriving.get(i)?.length ?? 0) *
          PITCH +
          dims.breadth * 0.44,
      ),
    ]),
  );

  const paths = lines.map((line) => {
    const out: P[] = [];
    const add = (x: number, y: number) => {
      const last = out[out.length - 1];
      if (!last || last.x !== x || last.y !== y) out.push({ x, y });
    };
    for (let s = 0; s + 1 < line.stageIds.length; s += 1) {
      const a = indexOf.get(line.stageIds[s]!)!;
      const b = indexOf.get(line.stageIds[s + 1]!)!;
      if (a === b) continue;
      if (Math.abs(a - b) === 1) {
        const users = onStretch.get(Math.min(a, b))!;
        const offset =
          (users.indexOf(line.index) - (users.length - 1) / 2) * PITCH;
        add(a * CELL, offset);
        add(b * CELL, offset);
      } else {
        const aisle = aisleOf(line.index);
        const from = a * CELL + shift(a, line.index, a < b);
        const to = b * CELL + shift(b, line.index, b < a);
        add(from, 0);
        add(from, aisle);
        add(to, aisle);
        add(to, 0);
      }
    }
    if (out.length === 0 && line.stageIds.length > 0) {
      add(indexOf.get(line.stageIds[0]!)! * CELL, 0);
    }
    return out;
  });

  return {
    paths,
    breadth,
    frontEdge:
      laneOf.size === 0
        ? AISLE
        : AISLE + (laneOf.size - 1) * AISLE_GAP + dims.margin,
    rowLength: Math.max(0, stations.length - 1) * CELL,
  };
}

export class FloorMap {
  private lineNodes: SVGGElement[] = [];
  private machineNodes = new Map<number, SVGGElement>();
  private labelNodes = new Map<number, HTMLElement>();

  constructor(
    private readonly host: HTMLElement,
    private readonly handlers: MapHandlers,
  ) {}

  render(network: Network, selection: Selection): void {
    const floor = layoutFloor(network);
    this.lineNodes = [];
    this.machineNodes.clear();
    this.labelNodes.clear();

    // The slab, in floor units.
    const sx0 = -110;
    const sx1 = floor.rowLength + 110;
    const sy0 = -112;
    const sy1 = floor.frontEdge;
    const thick = 26;
    const corners = [
      iso(sx0, sy0),
      iso(sx1, sy0),
      iso(sx1, sy1),
      iso(sx0, sy1),
      iso(sx1, sy1, -thick),
      iso(sx0, sy1, -thick),
      iso(sx1, sy0, -thick),
    ];
    const pad = 36;
    const headroom = 150; // machines and their labels rise above the slab
    const minX = Math.min(...corners.map((p) => p.x)) - pad;
    const maxX = Math.max(...corners.map((p) => p.x)) + pad;
    const minY = Math.min(...corners.map((p) => p.y)) - headroom;
    const maxY = Math.max(...corners.map((p) => p.y)) + pad;
    const width = maxX - minX;
    const height = maxY - minY;
    // The whole floor is shrunk to fit the space there is, down to a little
    // over half size; past that it scrolls. Names and line tags are kept at
    // their full size whatever the floor does.
    const fit = Math.min(
      1,
      (this.host.clientWidth - 16) / width,
      (this.host.clientHeight - 16) / height,
    );
    const k = Math.max(0.55, fit > 0 ? fit : 1);

    const stage = document.createElement('div');
    stage.className = 'map-stage floor-stage';
    stage.style.width = `${width * k}px`;
    stage.style.height = `${height * k}px`;
    const drawing = svg('svg', {
      width: width * k,
      height: height * k,
      viewBox: `${minX} ${minY} ${width} ${height}`,
      role: 'img',
      'aria-label': `Factory floor: ${network.stations.length} machines, ${network.lines.length} conveyor lines`,
    });
    drawing.addEventListener('click', () => this.handlers.clear());

    // --- the slab ---------------------------------------------------------
    drawing.append(
      polygon(
        [iso(sx0, sy1), iso(sx1, sy1), iso(sx1, sy1, -thick), iso(sx0, sy1, -thick)],
        '#2b3348',
      ),
      polygon(
        [iso(sx1, sy0), iso(sx1, sy1), iso(sx1, sy1, -thick), iso(sx1, sy0, -thick)],
        '#222a3c',
      ),
      polygon(
        [iso(sx0, sy0), iso(sx1, sy0), iso(sx1, sy1), iso(sx0, sy1)],
        '#e1e4ec',
      ),
    );
    const tiles = svg('g', { class: 'floor-tiles' });
    for (let x = sx0 + 75; x < sx1; x += 75) {
      const a = iso(x, sy0);
      const b = iso(x, sy1);
      tiles.append(svg('line', { x1: a.x, y1: a.y, x2: b.x, y2: b.y }));
    }
    for (let y = sy0 + 75; y < sy1; y += 75) {
      const a = iso(sx0, y);
      const b = iso(sx1, y);
      tiles.append(svg('line', { x1: a.x, y1: a.y, x2: b.x, y2: b.y }));
    }
    drawing.append(tiles);
    // The yellow safety line along the two near edges.
    drawing.append(
      svg('polyline', {
        class: 'safety',
        points: points([
          iso(sx0 + 14, sy1 - 14),
          iso(sx1 - 14, sy1 - 14),
          iso(sx1 - 14, sy0 + 14),
        ]),
      }),
    );

    // --- conveyors --------------------------------------------------------
    const screen = floor.paths.map((path) => path.map((p) => iso(p.x, p.y)));
    const d = (path: P[]) =>
      path.map((p, i) => `${i === 0 ? 'M' : 'L'}${p.x} ${p.y}`).join(' ');
    // Every belt's edge, then every belt's bed, then the stripes: lines that
    // share a conveyor read as one belt carrying several stripes.
    const edges = svg('g', { class: 'belt-edges' });
    const beds = svg('g', { class: 'belt-beds' });
    for (const path of screen) {
      if (path.length < 2) continue;
      edges.append(svg('path', { d: d(path), 'stroke-width': STRIPE + 10 }));
      beds.append(svg('path', { d: d(path), 'stroke-width': STRIPE + 6 }));
    }
    drawing.append(edges, beds);

    const tagged = new Map<string, number[]>();
    const tagStretch = new Map<number, [P, P]>();
    screen.forEach((path, index) => {
      if (path.length < 2) return;
      const flat = floor.paths[index]!;
      // A line that starts by skipping is tagged on its run along the aisle.
      const aisleRun = flat.length >= 4 && flat[0]!.x === flat[1]!.x;
      const a = aisleRun ? path[1]! : path[0]!;
      const b = aisleRun ? path[2]! : path[1]!;
      tagStretch.set(index, [a, b]);
      const fa = aisleRun ? flat[1]! : flat[0]!;
      const fb = aisleRun ? flat[2]! : flat[1]!;
      const key = aisleRun
        ? `aisle:${index}`
        : `${Math.min(fa.x, fb.x)}-${Math.max(fa.x, fb.x)}`;
      tagged.set(key, [...(tagged.get(key) ?? []), index]);
    });
    const tagAt = new Map<number, P>();
    for (const group of tagged.values()) {
      group.forEach((index, k) => {
        const [a, b] = tagStretch.get(index)!;
        const t = (k + 1) / (group.length + 1);
        tagAt.set(index, { x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t });
      });
    }

    for (let index = network.lines.length - 1; index >= 0; index -= 1) {
      const line = network.lines[index]!;
      const path = screen[index]!;
      const group = svg('g', { class: 'line', 'data-line': index });
      if (path.length >= 2) {
        group.append(
          svg('path', {
            d: d(path),
            class: 'line-ink',
            stroke: inkOf(line),
            'stroke-width': STRIPE,
          }),
        );
        const hit = svg('path', { d: d(path), class: 'line-hit' });
        const title = svg('title');
        title.textContent = `${line.label} — ${line.routes.length} ${line.routes.length === 1 ? 'part' : 'parts'}`;
        hit.append(title);
        hit.addEventListener('click', (event) => {
          event.stopPropagation();
          this.handlers.pickLine(index);
        });
        if (!line.trunk) group.append(hit);
      }
      const at = line.trunk ? undefined : tagAt.get(index);
      if (at) {
        const tag = svg('g', {
          class: 'line-tag',
          transform: `translate(${at.x} ${at.y}) scale(${1 / k})`,
        });
        const w = 14 + line.label.length * 9;
        tag.append(
          svg('rect', {
            x: -w / 2,
            y: -12,
            width: w,
            height: 24,
            rx: 12,
            stroke: inkOf(line),
          }),
        );
        const label = svg('text', { 'text-anchor': 'middle', dy: '0.35em' });
        label.textContent = line.label;
        tag.append(label);
        tag.addEventListener('click', (event) => {
          event.stopPropagation();
          this.handlers.pickLine(index);
        });
        group.append(tag);
      }
      drawing.append(group);
      this.lineNodes[index] = group;
    }

    // --- machines, the far end of the row first ---------------------------
    const most = Math.max(1, ...network.stations.map((s) => s.partIds.length));
    const labels: HTMLElement[] = [];
    network.stations.forEach((station, i) => {
      const id = station.stage.id;
      const cx = i * CELL;
      const w = floor.breadth.get(id)!;
      const group = svg('g', { class: 'machine' });
      let top = 0;
      if (!station.inUse) {
        // An empty bay, marked out and waiting: the stage exists, nothing
        // is routed through it.
        group.classList.add('idle');
        group.append(
          svg('polygon', {
            class: 'bay',
            points: points([
              iso(cx - w / 2, -DEPTH / 2),
              iso(cx + w / 2, -DEPTH / 2),
              iso(cx + w / 2, DEPTH / 2),
              iso(cx - w / 2, DEPTH / 2),
            ]),
          }),
        );
      } else {
        // Crates behind the machine: more of them where more parts stop.
        // The exact number is on the label; this is only for the eye.
        const crates = Math.max(1, Math.round((station.partIds.length / most) * 5));
        for (let c = 0; c < crates; c += 1) {
          const column = Math.floor(c / 2);
          const level = c % 2;
          group.append(
            box(
              cx + w / 2 - 10 - column * 20,
              -DEPTH / 2 - 30,
              16,
              16,
              level * 16,
              level * 16 + 15,
              CRATE,
            ),
          );
        }
        const h = 58 + (i % 3) * 8;
        top = h;
        group.append(
          box(cx, 0, w, DEPTH, 0, 12, BAND),
          box(cx, 0, w, DEPTH, 12, h, station.zone ? STORE : BODY),
          box(cx, 0, w - 18, DEPTH - 18, h, h + 3, ROOF),
        );
        // The opening the conveyor runs out of, on the face toward the next
        // machine.
        group.append(
          polygon(
            [
              iso(cx + w / 2, -15, 4),
              iso(cx + w / 2, 15, 4),
              iso(cx + w / 2, 15, 30),
              iso(cx + w / 2, -15, 30),
            ],
            '#1f2533',
          ),
        );
        // A window on the face toward the viewer.
        group.append(
          polygon(
            [
              iso(cx - w / 2 + 12, DEPTH / 2, h - 26),
              iso(cx + w / 2 - 12, DEPTH / 2, h - 26),
              iso(cx + w / 2 - 12, DEPTH / 2, h - 12),
              iso(cx - w / 2 + 12, DEPTH / 2, h - 12),
            ],
            '#2f4f8f',
          ),
        );
        if (i % 2 === 0) {
          group.append(box(cx - w / 4, -8, 12, 12, h + 3, h + 22, STEEL));
          top = h + 22;
        }
      }
      group.addEventListener('click', (event) => {
        event.stopPropagation();
        this.handlers.pickStage(id);
      });
      drawing.append(group);
      this.machineNodes.set(id, group);

      // Its name and count, as a real button above it.
      // An empty bay's name floats where a machine's would, so it does not
      // sit on the next machine's.
      const anchor = iso(cx, 0, (station.inUse ? top : 58) + 14);
      const label = document.createElement('button');
      label.type = 'button';
      label.className = 'machine-label';
      label.classList.toggle('idle', !station.inUse);
      label.classList.toggle('zone', station.zone !== null);
      label.style.left = `${(anchor.x - minX) * k}px`;
      label.style.top = `${(anchor.y - minY) * k}px`;
      const name = document.createElement('span');
      name.textContent = station.stage.name;
      const count = document.createElement('strong');
      count.textContent = stationCount(station);
      label.append(name, count);
      label.title = stationTitle(station);
      label.setAttribute('aria-label', label.title);
      label.addEventListener('click', () => this.handlers.pickStage(id));
      labels.push(label);
      this.labelNodes.set(id, label);
    });

    stage.append(drawing, ...labels);
    this.host.replaceChildren(stage);
    this.select(network, selection);
  }

  select(network: Network, selection: Selection): void {
    const station =
      selection.stage == null
        ? null
        : network.stations.find((s) => s.stage.id === selection.stage) ?? null;
    const lit: Set<number> | null =
      selection.line != null
        ? new Set([selection.line])
        : station && !station.zone
          ? new Set(station.lineIndexes)
          : null;
    this.lineNodes.forEach((node, index) => {
      const trunk = network.lines[index]?.trunk === true;
      node.classList.toggle('quiet', lit !== null && !lit.has(index) && !trunk);
    });
    for (const each of network.stations) {
      const picked = selection.stage === each.stage.id;
      const onLit =
        lit === null ||
        each.zone !== null ||
        each.lineIndexes.some((i) => lit.has(i));
      for (const node of [
        this.machineNodes.get(each.stage.id),
        this.labelNodes.get(each.stage.id),
      ]) {
        node?.classList.toggle('picked', picked);
        node?.classList.toggle('quiet', !picked && !onLit);
      }
    }
  }
}
