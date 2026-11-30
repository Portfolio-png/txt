import * as THREE from 'three';
import { OrbitControls } from 'three/addons/controls/OrbitControls.js';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';

import { layoutFloor, type FloorDims } from './floor';
import {
  lineColor,
  stationCount,
  stationTitle,
  TRUNK,
  type MapHandlers,
  type Selection,
} from './map';
import type { Network } from './network';

// The factory as a 3D scene: a real machine model for every stage, conveyors
// between neighbours, and a coloured ribbon for every route.
//
// The models are Kenney's Factory Kit (public/kit, CC0). Which model stands
// for which stage is only variety — Paper does not yet say what kind of
// thing a stage is. The ribbons are the data; the rest is set dressing.

/** Sizes in the kit's own units: one floor tile is 1. */
const DIMS: FloorDims = {
  cell: 4,
  aisle: 2.4,
  aisleGap: 0.6,
  pitch: 0.2,
  breadth: 1.5,
  margin: 1.4,
};
const RIBBON = 0.16;
const BELT_TOP = 0.42;
const MACHINES = ['machine', 'machine-window', 'machine-fortified', 'machine-window'];
const BACKGROUND = 0x3b3a4d;

const loader = new GLTFLoader();
const models = new Map<string, Promise<THREE.Object3D>>();

/** A model from the kit, loaded once and copied for each place it stands. */
function model(name: string): Promise<THREE.Object3D> {
  let pending = models.get(name);
  if (!pending) {
    pending = loader.loadAsync(`/kit/${name}.glb`).then((gltf) => {
      gltf.scene.traverse((node) => {
        if (node instanceof THREE.Mesh) {
          node.castShadow = true;
          node.receiveShadow = true;
        }
      });
      return gltf.scene;
    });
    models.set(name, pending);
  }
  return pending.then((scene) => scene.clone(true));
}

interface Label {
  node: HTMLElement;
  at: THREE.Vector3;
}

/** An order on the floor: a crate that rides the chain to where the order is. */
interface Token {
  id: number;
  body: THREE.Object3D;
  label: Label;
  fromS: number;
  toS: number;
  fromOffset: THREE.Vector3;
  toOffset: THREE.Vector3;
}

const TRAVEL_MS = 2200;
const ease = (t: number) => (t < 0.5 ? 2 * t * t : 1 - (-2 * t + 2) ** 2 / 2);

export class Floor3D {
  private renderer: THREE.WebGLRenderer | null = null;
  private scene = new THREE.Scene();
  private camera = new THREE.OrthographicCamera(-1, 1, 1, -1, 0.1, 500);
  private controls: OrbitControls | null = null;
  private overlay: HTMLElement | null = null;
  private labels: Label[] = [];
  private stationLabels = new Map<number, HTMLElement>();
  private lineTags = new Map<number, HTMLElement>();
  private ribbons = new Map<number, THREE.MeshStandardMaterial>();
  private pickable: THREE.Object3D[] = [];
  private bounds = new THREE.Box3();
  private pending = false;
  private drawing = 0;
  private framed = false;
  private tokens: Token[] = [];
  private chain: THREE.Vector3[] = [];
  /** Where each order was last seen, so a refresh moves it from there. */
  private seen = new Map<number, { s: number; offset: THREE.Vector3 }>();
  private travelFrom = 0;
  private travelling = false;

  constructor(
    private readonly host: HTMLElement,
    private readonly handlers: MapHandlers,
  ) {}

  /** Builds the scene for the network. Models arrive a moment later. */
  render(network: Network, selection: Selection): void {
    const turn = (this.drawing += 1);
    void this.build(network).then(
      () => {
        if (turn !== this.drawing) return;
        this.select(network, selection);
        this.frame();
      },
      (problem) => {
        if (turn !== this.drawing) return;
        this.fail(problem);
      },
    );
  }

  private fail(problem: unknown): void {
    this.dispose();
    const notice = document.createElement('div');
    notice.className = 'notice';
    const title = document.createElement('h2');
    title.textContent = 'The 3D view could not be drawn';
    const detail = document.createElement('p');
    detail.textContent =
      problem instanceof Error ? problem.message : 'This browser may not support 3D graphics. The Floor and Metro views show the same factory.';
    notice.append(title, detail);
    this.host.replaceChildren(notice);
  }

  private start(): void {
    if (this.renderer) return;
    const renderer = new THREE.WebGLRenderer({ antialias: true });
    renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
    renderer.shadowMap.enabled = true;
    renderer.shadowMap.type = THREE.PCFShadowMap;
    renderer.domElement.className = 'scene';
    this.renderer = renderer;

    const overlay = document.createElement('div');
    overlay.className = 'scene-labels';
    this.overlay = overlay;

    const controls = new OrbitControls(this.camera, renderer.domElement);
    controls.enableDamping = false;
    controls.maxPolarAngle = Math.PI / 2.15; // never from under the floor
    controls.addEventListener('change', () => this.requestFrame());
    this.controls = controls;

    // A press that does not move is a pick; one that moves turns the view.
    let downAt: { x: number; y: number } | null = null;
    renderer.domElement.addEventListener('pointerdown', (event) => {
      downAt = { x: event.clientX, y: event.clientY };
    });
    renderer.domElement.addEventListener('pointerup', (event) => {
      if (!downAt) return;
      const moved = Math.hypot(event.clientX - downAt.x, event.clientY - downAt.y);
      downAt = null;
      if (moved < 5) this.pick(event);
    });
  }

  private pick(event: PointerEvent): void {
    if (!this.renderer) return;
    const rect = this.renderer.domElement.getBoundingClientRect();
    const pointer = new THREE.Vector2(
      ((event.clientX - rect.left) / rect.width) * 2 - 1,
      -((event.clientY - rect.top) / rect.height) * 2 + 1,
    );
    const ray = new THREE.Raycaster();
    ray.setFromCamera(pointer, this.camera);
    for (const hit of ray.intersectObjects(this.pickable, true)) {
      let node: THREE.Object3D | null = hit.object;
      while (node) {
        if (typeof node.userData.order === 'number') {
          return this.handlers.pickOrder(node.userData.order);
        }
        if (typeof node.userData.stage === 'number') {
          return this.handlers.pickStage(node.userData.stage);
        }
        if (typeof node.userData.line === 'number') {
          return this.handlers.pickLine(node.userData.line);
        }
        node = node.parent;
      }
    }
    this.handlers.clear();
  }

  private async build(network: Network): Promise<void> {
    this.start();
    const scene = new THREE.Scene();
    scene.background = new THREE.Color(BACKGROUND);
    const labels: Label[] = [];
    const stationLabels = new Map<number, HTMLElement>();
    const lineTags = new Map<number, HTMLElement>();
    const ribbons = new Map<number, THREE.MeshStandardMaterial>();
    const pickable: THREE.Object3D[] = [];

    // --- who stands where ---------------------------------------------------
    // The stages stand in a row with the nearest zone at each end of it (the
    // raw store before, finished goods after). The zones further out turn the
    // corner and run back from each end, so the whole chain is a U and not
    // one very long line.
    const before = network.stations.filter((s) => s.zone?.side === 'before');
    const after = network.stations.filter((s) => s.zone?.side === 'after');
    const stages = network.stations.filter((s) => !s.zone);
    const rowStations = [...before.slice(-1), ...stages, ...after.slice(0, 1)];
    const armBefore = before.slice(0, -1).reverse(); // nearest the row first
    const armAfter = after.slice(1);
    const inRow = new Set(rowStations.map((s) => s.stage.id));
    const rowLines = network.lines
      .map((line) => ({
        ...line,
        stageIds: line.stageIds.filter((id) => inRow.has(id)),
      }))
      .map((line, index) => ({ ...line, index }));
    const floor = layoutFloor(
      { ...network, stations: rowStations, lines: rowLines },
      DIMS,
    );
    const place = new Map<number, THREE.Vector3>();
    rowStations.forEach((s, i) => place.set(s.stage.id, new THREE.Vector3(i * DIMS.cell, 0, 0)));
    const endX = Math.max(0, rowStations.length - 1) * DIMS.cell;
    armBefore.forEach((s, j) => place.set(s.stage.id, new THREE.Vector3(0, 0, -(j + 1) * DIMS.cell)));
    armAfter.forEach((s, j) => place.set(s.stage.id, new THREE.Vector3(endX, 0, -(j + 1) * DIMS.cell)));
    const armDepth = Math.max(armBefore.length, armAfter.length) * DIMS.cell;

    // --- the floor ----------------------------------------------------------
    const x0 = -4;
    const x1 = Math.ceil((endX + 4) / 2) * 2;
    const z0 = -Math.ceil((armDepth + 4) / 2) * 2;
    const z1 = Math.ceil((floor.frontEdge + 0.5) / 2) * 2;
    const tile = await model('floor-large');
    for (let x = x0; x < x1; x += 2) {
      for (let z = z0; z < z1; z += 2) {
        const piece = tile.clone(true);
        piece.position.set(x + 1, 0, z + 1);
        scene.add(piece);
      }
    }
    const slab = new THREE.Mesh(
      new THREE.BoxGeometry(x1 - x0, 0.5, z1 - z0),
      new THREE.MeshStandardMaterial({ color: 0x2b2a3a }),
    );
    slab.position.set((x0 + x1) / 2, -0.26, (z0 + z1) / 2);
    slab.receiveShadow = true;
    scene.add(slab);

    // --- machines and zones -------------------------------------------------
    const most = Math.max(1, ...stages.map((s) => s.partIds.length));
    const stack = async (group: THREE.Group, count: number, x: number, z: number) => {
      const crate = await model(count > 2 ? 'box-large' : 'box-small');
      for (let c = 0; c < count; c += 1) {
        const piece = crate.clone(true);
        piece.position.set(x + Math.floor(c / 2) * 1.2, (c % 2) * 0.55, z);
        piece.rotation.y = (c * 0.35) % 0.6;
        group.add(piece);
      }
    };
    await Promise.all(
      network.stations.map(async (station, i) => {
        const id = station.stage.id;
        const at = place.get(id)!;
        const onArm = !inRow.has(id);
        const group = new THREE.Group();
        group.position.copy(at);
        group.userData.stage = id;
        let top = 1.5;
        if (station.zone) {
          // A zone's set piece. The centre piece says roughly what it is;
          // the crates say roughly how much it holds. Its name and exact
          // count are on the label.
          const count = station.zone.count ?? 0;
          const crates = Math.min(6, count);
          const piece = async (name: string, x: number, z: number, turn = 0) => {
            const node = await model(name);
            node.position.set(x, 0, z);
            node.rotation.y = turn;
            group.add(node);
            return node;
          };
          // Things beside a zone go to the side its conveyor does not use.
          const side = (along: number, across: number): [number, number] =>
            onArm ? [across, along] : [along, across];
          switch (station.zone.key) {
            case 'orders':
              await piece('screen-wide', ...side(-0.7, -1.3), onArm ? Math.PI / 2 : 0);
              await piece('screen-panel-wide', ...side(0.7, -1.3), onArm ? Math.PI / 2 : 0);
              top = 1.3;
              break;
            case 'vendors':
            case 'dispatch':
              await piece('crane', ...side(0, -1.6), onArm ? -Math.PI / 2 : Math.PI);
              await stack(group, crates, ...side(-1, 1.5));
              top = 3.1;
              break;
            case 'reception':
            case 'finished':
              await piece('scanner-high', 0, 0, onArm ? Math.PI / 2 : 0);
              await stack(group, crates, ...side(-0.9, -2));
              break;
            case 'store':
              await piece('hopper-high-round', 0, 0);
              await stack(group, crates, ...side(-0.9, -2));
              top = 1.7;
              break;
            default:
              await piece('screen-wide', ...side(0, -1.3), onArm ? Math.PI / 2 : 0);
              await stack(group, crates, ...side(-0.9, 1.4));
              top = 1.3;
          }
        } else if (!station.inUse) {
          // An empty bay, marked out: the stage exists, nothing is routed
          // through it.
          const [mark, cone] = await Promise.all([
            model('indicator-special-area'),
            model('cone'),
          ]);
          mark.scale.set(2, 1, 2);
          mark.position.y = 0.02;
          cone.position.set(0.8, 0, 0.8);
          group.add(mark, cone);
          top = 0.9;
        } else {
          group.add(await model(MACHINES[i % MACHINES.length]!));
          // Crates behind the machine: more of them where more parts stop.
          // The exact number is on the label; this is only for the eye.
          await stack(
            group,
            Math.max(1, Math.round((station.partIds.length / most) * 5)),
            -0.9,
            -2.2,
          );
          // A robot arm at every other machine, tending the conveyor.
          if (i % 2 === 0) {
            const arm = await model(i % 4 === 0 ? 'robot-arm-a' : 'robot-arm-b');
            arm.position.set(1.6, 0.2, -1.3);
            arm.rotation.y = Math.PI / 4;
            group.add(arm);
          }
          if (station.machineIds.length > 0) {
            const screen = await model('screen-wide');
            screen.position.set(-1.4, 0, 1.2);
            screen.rotation.y = Math.PI / 5;
            group.add(screen);
          }
        }
        scene.add(group);
        pickable.push(group);

        const label = document.createElement('button');
        label.type = 'button';
        label.className = 'machine-label';
        label.classList.toggle('idle', !station.inUse);
        label.classList.toggle('zone', station.zone !== null);
        const name = document.createElement('span');
        name.textContent = station.stage.name;
        const count = document.createElement('strong');
        count.textContent = stationCount(station);
        label.append(name, count);
        label.title = stationTitle(station);
        label.setAttribute('aria-label', label.title);
        label.addEventListener('click', () => this.handlers.pickStage(id));
        // Every other name in the row stands back over the crates, so
        // neighbours' names do not sit on one another.
        const back = !onArm && rowStations.indexOf(station) % 2 === 1 ? -3.4 : 0;
        const anchor = at.clone().setY(top + 0.5);
        anchor.z += back;
        labels.push({ node: label, at: anchor });
        stationLabels.set(id, label);
      }),
    );

    // --- conveyors ----------------------------------------------------------
    // Between neighbours in the row that any line runs between …
    const belted = new Set<number>();
    for (const line of rowLines) {
      for (let s = 0; s + 1 < line.stageIds.length; s += 1) {
        const a = rowStations.findIndex((st) => st.stage.id === line.stageIds[s]);
        const b = rowStations.findIndex((st) => st.stage.id === line.stageIds[s + 1]);
        if (Math.abs(a - b) === 1) belted.add(Math.min(a, b));
      }
    }
    const belt = await model('conveyor-stripe');
    for (const stretch of belted) {
      for (let step = 1; step < DIMS.cell; step += 1) {
        const piece = belt.clone(true);
        piece.position.set(stretch * DIMS.cell + step, 0, 0);
        scene.add(piece);
      }
    }
    // … and down each arm, with the grey trunk ribbon on it.
    const trunkInk = new THREE.MeshStandardMaterial({ color: TRUNK, roughness: 0.6 });
    for (const [arm, x] of [
      [armBefore, 0],
      [armAfter, endX],
    ] as const) {
      if (arm.length === 0) continue;
      const depth = arm.length * DIMS.cell;
      for (let z = 1; z < depth; z += 1) {
        if (z % DIMS.cell === 0) continue; // a zone stands here
        const piece = belt.clone(true);
        piece.position.set(x, 0, -z);
        piece.rotation.y = Math.PI / 2;
        scene.add(piece);
      }
      const ribbon = new THREE.Mesh(new THREE.BoxGeometry(RIBBON, 0.04, depth), trunkInk);
      ribbon.position.set(x, BELT_TOP, -depth / 2);
      scene.add(ribbon);
    }

    // --- a ribbon for every line -------------------------------------------
    floor.paths.forEach((path, index) => {
      const line = network.lines[index]!;
      const material = line.trunk
        ? trunkInk
        : new THREE.MeshStandardMaterial({
            color: lineColor(index),
            roughness: 0.55,
            transparent: true,
          });
      if (!line.trunk) ribbons.set(index, material);
      const group = new THREE.Group();
      if (!line.trunk) group.userData.line = index;
      let tagAt: THREE.Vector3 | null = null;
      for (let p = 0; p + 1 < path.length; p += 1) {
        const a = path[p]!;
        const b = path[p + 1]!;
        const alongRow = a.y === b.y;
        const length = Math.abs(alongRow ? b.x - a.x : b.y - a.y);
        if (length === 0) continue;
        // On the belt between neighbours; on the floor along an aisle.
        const onBelt = alongRow && Math.abs(a.y) < 0.5;
        const y = onBelt ? BELT_TOP : 0.03;
        const piece = new THREE.Mesh(
          new THREE.BoxGeometry(
            alongRow ? length + RIBBON : RIBBON,
            0.04,
            alongRow ? RIBBON : length + RIBBON,
          ),
          material,
        );
        piece.position.set((a.x + b.x) / 2, y, (a.y + b.y) / 2);
        piece.receiveShadow = true;
        group.add(piece);
        // Tagged on its first run along the row.
        if (!tagAt && alongRow) {
          const share = (index % 5) / 5;
          tagAt = new THREE.Vector3(
            a.x + (b.x - a.x) * (0.3 + share * 0.4),
            y + 0.25,
            a.y,
          );
        }
      }
      scene.add(group);
      if (line.trunk) return;
      pickable.push(group);
      if (tagAt) {
        const tag = document.createElement('button');
        tag.type = 'button';
        tag.className = 'scene-tag';
        tag.textContent = line.label;
        tag.style.borderColor = lineColor(index);
        tag.title = `${line.label} — ${line.routes.length} ${line.routes.length === 1 ? 'part' : 'parts'}`;
        tag.addEventListener('click', () => this.handlers.pickLine(index));
        labels.push({ node: tag, at: tagAt });
        lineTags.set(index, tag);
      }
    });

    // --- the orders ---------------------------------------------------------
    // The chain is one path: down the first arm, along the row, up the last.
    // An order stands at a distance along it, and rides the path when that
    // changes.
    const chain = network.stations.map((s) => place.get(s.stage.id)!.clone());
    const along: number[] = [0];
    for (let c = 1; c < chain.length; c += 1) {
      along.push(along[c - 1]! + chain[c]!.distanceTo(chain[c - 1]!));
    }
    const distanceTo = new Map(network.stations.map((s, c) => [s.stage.id, along[c]!]));
    const zoneStation = new Map(
      network.stations.filter((s) => s.zone).map((s) => [s.zone!.key, s]),
    );
    const firstStage = stages[0];
    const lastStage = stages[stages.length - 1];
    const crowd = new Map<string, number>();
    const tokens: Token[] = [];
    const crate = network.orders.length ? await model('box-small') : null;
    for (const order of network.orders) {
      let s: number;
      let offset: THREE.Vector3;
      let bucket: string;
      if (order.place.kind === 'production' && firstStage && lastStage) {
        const a = distanceTo.get(firstStage.stage.id)!;
        const b = distanceTo.get(lastStage.stage.id)!;
        s = a + (b - a) * Math.min(1, Math.max(0, order.place.fraction));
        bucket = `row:${Math.round(s)}`;
        const k = crowd.get(bucket) ?? 0;
        // Riding the conveyor, one behind the other.
        offset = new THREE.Vector3(-k * 0.5, BELT_TOP + 0.03, 0);
      } else {
        const key = order.place.kind === 'zone' ? order.place.key : 'orders';
        const station = zoneStation.get(key) ?? network.stations[0]!;
        s = distanceTo.get(station.stage.id)!;
        bucket = `zone:${station.stage.id}`;
        const k = crowd.get(bucket) ?? 0;
        const col = (k % 4) - 1.5;
        const row = Math.floor(k / 4);
        const at = place.get(station.stage.id)!;
        // Waiting beside its zone: in front of one in the row, on the inner
        // side of one on an arm.
        offset = inRow.has(station.stage.id)
          ? new THREE.Vector3(col * 0.55, 0, 1.3 + row * 0.5)
          : new THREE.Vector3((at.x === 0 ? 1 : -1) * (1.5 + row * 0.5), 0, col * 0.55);
      }
      crowd.set(bucket, (crowd.get(bucket) ?? 0) + 1);

      const body = crate!.clone(true);
      body.scale.setScalar(0.62);
      body.userData.order = order.id;
      scene.add(body);
      pickable.push(body);
      const tag = document.createElement('button');
      tag.type = 'button';
      tag.className = 'order-tag';
      tag.textContent = order.orderNo;
      tag.title = `Order ${order.orderNo} — ${order.where}`;
      tag.dataset.order = `${order.id}`;
      tag.addEventListener('click', () => this.handlers.pickOrder(order.id));
      const label = { node: tag, at: new THREE.Vector3() };
      labels.push(label);
      // A new order walks in from the order book; one seen before moves on
      // from where it was. One that has gone back to the start is a new job.
      const was = this.seen.get(order.id);
      const from = was && was.s <= s ? was : { s: 0, offset: new THREE.Vector3() };
      tokens.push({
        id: order.id,
        body,
        label,
        fromS: from.s,
        toS: s,
        fromOffset: from.offset.clone(),
        toOffset: offset,
      });
    }
    this.seen = new Map(tokens.map((t) => [t.id, { s: t.toS, offset: t.toOffset }]));

    // --- light --------------------------------------------------------------
    scene.add(new THREE.HemisphereLight(0xffffff, 0x4a4860, 1.5));
    const sun = new THREE.DirectionalLight(0xffffff, 2.2);
    const centre = new THREE.Vector3((x0 + x1) / 2, 0, (z0 + z1) / 2);
    const reach = Math.max(x1 - x0, z1 - z0) / 2 + 4;
    sun.position.set(centre.x - 12, 22, centre.z + 14);
    sun.target.position.copy(centre);
    sun.castShadow = true;
    sun.shadow.mapSize.set(2048, 2048);
    sun.shadow.camera.left = -reach;
    sun.shadow.camera.right = reach;
    sun.shadow.camera.top = reach;
    sun.shadow.camera.bottom = -reach;
    sun.shadow.camera.far = 80;
    sun.shadow.bias = -0.0006;
    scene.add(sun, sun.target);

    // Everything is ready: swap it in at once.
    this.scene = scene;
    this.labels = labels;
    this.stationLabels = stationLabels;
    this.lineTags = lineTags;
    this.ribbons = ribbons;
    this.pickable = pickable;
    this.tokens = tokens;
    this.chain = chain;
    this.chainAlong = along;
    this.bounds = new THREE.Box3(
      new THREE.Vector3(x0, 0, z0),
      new THREE.Vector3(x1, 2.4, z1),
    );
    this.overlay!.replaceChildren(...labels.map((label) => label.node));
    const stage = document.createElement('div');
    stage.className = 'scene-stage';
    const hint = document.createElement('p');
    hint.className = 'scene-hint';
    hint.textContent = 'Drag to turn · scroll to zoom · right-drag to move';
    stage.append(this.renderer!.domElement, this.overlay!, hint);
    this.host.replaceChildren(stage);
    // The camera is set once; a refresh leaves it where the person put it.
    if (this.framed) this.resize();
    else this.lookAtAll();
    this.framed = true;
    this.travelFrom = performance.now();
    if (!this.travelling) {
      this.travelling = true;
      requestAnimationFrame(() => this.travel());
    }
  }

  private chainAlong: number[] = [];

  /** The point a distance along the chain. */
  private pointAt(s: number): THREE.Vector3 {
    const { chain, chainAlong } = this;
    if (chain.length === 0) return new THREE.Vector3();
    for (let c = 1; c < chain.length; c += 1) {
      if (s <= chainAlong[c]!) {
        const span = chainAlong[c]! - chainAlong[c - 1]!;
        const t = span === 0 ? 0 : (s - chainAlong[c - 1]!) / span;
        return chain[c - 1]!.clone().lerp(chain[c]!, Math.max(0, t));
      }
    }
    return chain[chain.length - 1]!.clone();
  }

  /** Moves every order a little further toward where it now is. */
  private travel(): void {
    if (!this.renderer) {
      this.travelling = false;
      return;
    }
    const still =
      window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    const t = still
      ? 1
      : Math.min(1, (performance.now() - this.travelFrom) / TRAVEL_MS);
    const e = ease(t);
    for (const token of this.tokens) {
      const s = token.fromS + (token.toS - token.fromS) * e;
      const offset = token.fromOffset.clone().lerp(token.toOffset, e);
      token.body.position.copy(this.pointAt(s)).add(offset);
      token.label.at.copy(token.body.position).setY(token.body.position.y + 0.75);
    }
    this.frame();
    if (t < 1) requestAnimationFrame(() => this.travel());
    else this.travelling = false;
  }

  /** Points the camera at the whole floor from the classic corner view. */
  private lookAtAll(): void {
    const centre = this.bounds.getCenter(new THREE.Vector3());
    // Mostly along the row's side, so a long row fills a wide window.
    this.camera.position.copy(centre).add(new THREE.Vector3(-9, 36, 24));
    this.camera.zoom = 1;
    this.controls!.target.copy(centre);
    this.controls!.update();
    this.resize();
    // Zoom so the floor fills the view.
    this.camera.updateMatrixWorld();
    const { min, max } = this.bounds;
    let wide = 0;
    let tall = 0;
    for (const x of [min.x, max.x]) {
      for (const y of [min.y, max.y]) {
        for (const z of [min.z, max.z]) {
          const p = new THREE.Vector3(x, y, z).applyMatrix4(this.camera.matrixWorldInverse);
          wide = Math.max(wide, Math.abs(p.x));
          tall = Math.max(tall, Math.abs(p.y));
        }
      }
    }
    const frustumWide = (this.camera.right - this.camera.left) / 2;
    const frustumTall = (this.camera.top - this.camera.bottom) / 2;
    this.camera.zoom = Math.min(frustumWide / wide, frustumTall / tall) * 0.97;
    this.camera.updateProjectionMatrix();
    this.frame();
  }

  /** Follows the host's size. */
  resize(): void {
    if (!this.renderer) return;
    const width = Math.max(1, this.host.clientWidth);
    const height = Math.max(1, this.host.clientHeight);
    this.renderer.setSize(width, height);
    const aspect = width / height;
    const half = 10;
    this.camera.left = -half * aspect;
    this.camera.right = half * aspect;
    this.camera.top = half;
    this.camera.bottom = -half;
    this.camera.updateProjectionMatrix();
    this.requestFrame();
  }

  private requestFrame(): void {
    if (this.pending) return;
    this.pending = true;
    requestAnimationFrame(() => {
      this.pending = false;
      this.frame();
    });
  }

  /** Draws once, and puts every name over the thing it names. */
  private frame(): void {
    if (!this.renderer) return;
    this.renderer.render(this.scene, this.camera);
    const width = this.renderer.domElement.clientWidth;
    const height = this.renderer.domElement.clientHeight;
    for (const label of this.labels) {
      const p = label.at.clone().project(this.camera);
      label.node.style.left = `${((p.x + 1) / 2) * width}px`;
      label.node.style.top = `${((1 - p.y) / 2) * height}px`;
    }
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
    for (const [index, material] of this.ribbons) {
      const quiet = lit !== null && !lit.has(index);
      material.opacity = quiet ? 0.12 : 1;
      this.lineTags.get(index)?.classList.toggle('quiet', quiet);
    }
    for (const each of network.stations) {
      const node = this.stationLabels.get(each.stage.id);
      const picked = selection.stage === each.stage.id;
      const onLit =
        lit === null ||
        each.zone !== null ||
        each.lineIndexes.some((i) => lit.has(i));
      node?.classList.toggle('picked', picked);
      node?.classList.toggle('quiet', !picked && !onLit);
    }
    for (const token of this.tokens) {
      token.label.node.classList.toggle('picked', selection.order === token.id);
    }
    this.requestFrame();
  }

  /** Lets go of the graphics card when another view takes over. */
  dispose(): void {
    this.drawing += 1;
    this.controls?.dispose();
    this.controls = null;
    this.renderer?.dispose();
    this.renderer = null;
    this.overlay = null;
    this.labels = [];
    this.tokens = [];
    this.framed = false;
  }
}
