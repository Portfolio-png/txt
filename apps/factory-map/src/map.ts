import { layoutNetwork, roundedPath, type Layout, type Point } from './layout';
import type { Line, Network, Station } from './network';

// Draws the map: lines as SVG, stations as real buttons laid over them so
// they can be pressed, focused and read by a screen reader.

/** Line colours, given out in this order and never cycled: the ninth line
 * onward is grey and told apart by its number. The order is checked for
 * colour-blind separation between neighbours; several are light against the
 * surface, which is why every line also carries its "L1" tag. */
export const LINE_COLORS = [
  '#257de0', // blue
  '#f47230', // orange
  '#00b894', // aqua
  '#f2a600', // yellow
  '#ee7fac', // magenta
  '#008a17', // green
  '#6a4ce2', // violet
  '#ec4647', // red
];
export const OTHER_LINE = '#94a3b8';

export const lineColor = (index: number) => LINE_COLORS[index] ?? OTHER_LINE;
/** The link between the zones and the stages: not a route, so not a colour. */
export const TRUNK = '#7c8496';
export const inkOf = (line: Line) => (line.trunk ? TRUNK : lineColor(line.index));

const count = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`;

/** The number a station shows: records in a zone, parts at a stage. */
export const stationCount = (station: Station) =>
  station.zone
    ? station.zone.count == null
      ? '?'
      : `${station.zone.count}`
    : station.inUse
      ? `${station.partIds.length}`
      : '–';

export const stationTitle = (station: Station) =>
  station.zone
    ? station.zone.count == null
      ? `${station.zone.name} — could not be read`
      : `${station.zone.name} — ${station.zone.count} ${station.zone.noun}`
    : station.inUse
      ? `${station.stage.name} — ${count(station.partIds.length, 'part stops', 'parts stop')} here on ${count(station.lineIndexes.length, 'line', 'lines')}`
      : `${station.stage.name} — no route uses this stage yet`;

export interface Selection {
  line: number | null;
  stage: number | null;
  /** An order line's id. */
  order: number | null;
}

export interface MapHandlers {
  pickLine(index: number): void;
  pickStage(stageId: number): void;
  pickOrder(orderId: number): void;
  clear(): void;
}

const SVG = 'http://www.w3.org/2000/svg';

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

const lerp = (a: Point, b: Point, t: number): Point => ({
  x: a.x + (b.x - a.x) * t,
  y: a.y + (b.y - a.y) * t,
});

/** Where each line's "L1" tag sits: on its first stretch, with lines that
 * share a stretch spread along it so their tags do not sit on each other. */
function tagPoints(layout: Layout): Map<number, Point> {
  const sharing = new Map<string, number[]>();
  const stretchOf = new Map<number, [Point, Point]>();
  layout.paths.forEach((points, index) => {
    if (points.length < 2) return;
    // A line that starts by skipping is tagged on its level run.
    const levelRun = points.length >= 4 && points[0]!.y !== points[1]!.y;
    const a = levelRun ? points[1]! : points[0]!;
    const b = levelRun ? points[2]! : points[1]!;
    stretchOf.set(index, [a, b]);
    const key = levelRun
      ? `lane:${index}`
      : `${Math.round(Math.min(a.x, b.x))}-${Math.round(Math.max(a.x, b.x))}`;
    sharing.set(key, [...(sharing.get(key) ?? []), index]);
  });
  const at = new Map<number, Point>();
  for (const group of sharing.values()) {
    group.forEach((index, k) => {
      const [a, b] = stretchOf.get(index)!;
      at.set(index, lerp(a, b, (k + 1) / (group.length + 1)));
    });
  }
  return at;
}

export class FactoryMap {
  private layout: Layout | null = null;
  private lineNodes: SVGGElement[] = [];
  private stationNodes = new Map<number, HTMLElement>();
  private drawnOnce = false;

  constructor(
    private readonly host: HTMLElement,
    private readonly handlers: MapHandlers,
  ) {}

  /** Lays the network out for the host's width and draws it. */
  render(network: Network, selection: Selection): void {
    const layout = layoutNetwork(network, this.host.clientWidth);
    this.layout = layout;
    this.lineNodes = [];
    this.stationNodes.clear();

    const stage = document.createElement('div');
    stage.className = 'map-stage';
    stage.style.width = `${layout.width}px`;
    stage.style.height = `${layout.height}px`;

    const drawing = svg('svg', {
      width: layout.width,
      height: layout.height,
      viewBox: `0 0 ${layout.width} ${layout.height}`,
      role: 'img',
      'aria-label': `Factory map: ${network.stations.length} stations, ${network.lines.length} lines`,
    });
    drawing.addEventListener('click', () => this.handlers.clear());

    const tags = tagPoints(layout);
    // The busiest line is drawn last so it sits on top where lines cross.
    for (let index = network.lines.length - 1; index >= 0; index -= 1) {
      const line = network.lines[index]!;
      const points = layout.paths[index]!;
      const group = svg('g', { class: 'line', 'data-line': index });
      if (points.length >= 2) {
        const d = roundedPath(points, 16);
        // A ring of the surface under each line, so two that cross read as two.
        group.append(
          svg('path', { d, class: 'line-ring', 'stroke-width': layout.stroke + 4 }),
        );
        const ink = svg('path', {
          d,
          class: 'line-ink',
          stroke: inkOf(line),
          'stroke-width': layout.stroke,
          pathLength: 1,
        });
        if (!this.drawnOnce) {
          ink.classList.add('draw-in');
          ink.style.animationDelay = `${index * 90}ms`;
        }
        group.append(ink);
        // Wider than the line, and unseen: an easy thing to press.
        const hit = svg('path', { d, class: 'line-hit' });
        const title = svg('title');
        title.textContent = `${line.label} — ${line.routes.length} ${line.routes.length === 1 ? 'part' : 'parts'}`;
        hit.append(title);
        hit.addEventListener('click', (event) => {
          event.stopPropagation();
          this.handlers.pickLine(index);
        });
        if (!line.trunk) group.append(hit);
      }
      const tagAt = line.trunk ? undefined : tags.get(index);
      if (tagAt) {
        const tag = svg('g', {
          class: 'line-tag',
          transform: `translate(${tagAt.x} ${tagAt.y})`,
        });
        const width = 14 + line.label.length * 9;
        tag.append(
          svg('rect', {
            x: -width / 2,
            y: -12,
            width,
            height: 24,
            rx: 12,
            stroke: lineColor(index),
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
    stage.append(drawing);

    for (const station of network.stations) {
      const id = station.stage.id;
      const centre = layout.stationAt.get(id)!;
      const height = layout.stationHeight.get(id)!;
      const breadth = layout.stationBreadth.get(id)!;
      const wrap = document.createElement('div');
      wrap.className = 'station';
      wrap.classList.toggle('idle', !station.inUse);
      wrap.classList.toggle('zone', station.zone !== null);
      wrap.style.left = `${centre.x - (layout.spacing - 10) / 2}px`;
      wrap.style.top = `${centre.y - height / 2}px`;
      wrap.style.width = `${layout.spacing - 10}px`;

      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'station-mark';
      button.style.width = `${breadth}px`;
      button.style.height = `${height}px`;
      button.textContent = stationCount(station);
      button.title = stationTitle(station);
      button.setAttribute('aria-label', button.title);
      button.addEventListener('click', () => this.handlers.pickStage(id));

      const name = document.createElement('div');
      name.className = 'station-name';
      name.textContent = station.stage.name;

      wrap.append(button, name);
      stage.append(wrap);
      this.stationNodes.set(id, wrap);
    }

    this.host.replaceChildren(stage);
    this.drawnOnce = true;
    this.select(network, selection);
  }

  /** Marks what is picked, and steps everything else back. */
  select(network: Network, selection: Selection): void {
    if (!this.layout) return;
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
      node.classList.toggle('picked', selection.line === index);
    });
    for (const each of network.stations) {
      const node = this.stationNodes.get(each.stage.id);
      if (!node) continue;
      const picked = selection.stage === each.stage.id;
      const onLit =
        lit === null ||
        each.zone !== null ||
        each.lineIndexes.some((i) => lit.has(i));
      node.classList.toggle('picked', picked);
      node.classList.toggle('quiet', !picked && !onLit);
    }
  }
}
