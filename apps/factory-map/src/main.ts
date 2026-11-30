import './style.css';

import {
  ApiError,
  forgetToken,
  loadFactory,
  savedToken,
  signIn,
  type FactoryData,
  type Names,
} from './api';
import { FloorMap } from './floor';
import { Floor3D } from './floor3d';
import { FactoryMap, lineColor, type MapHandlers, type Selection } from './map';
import {
  buildNetwork,
  sequenceText,
  stationOf,
  type Line,
  type Network,
  type OrderToken,
  type PartRoute,
  type Station,
} from './network';
import { sampleFactory } from './sample';

type Child = Node | string | null | false | undefined;

function el<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  props: { class?: string; text?: string; title?: string } = {},
  ...children: Child[]
): HTMLElementTagNameMap[K] {
  const node = document.createElement(tag);
  if (props.class) node.className = props.class;
  if (props.text != null) node.textContent = props.text;
  if (props.title) node.title = props.title;
  for (const child of children) {
    if (child) node.append(child);
  }
  return node;
}

const partsText = (count: number) => (count === 1 ? '1 part' : `${count} parts`);
const named = (names: Map<number, string>, id: number, kind: string) =>
  names.get(id) ?? `${kind} #${id}`;

const app = document.querySelector<HTMLDivElement>('#app')!;

type View = '3d' | 'floor' | 'metro';
const VIEW_NAMES: Record<View, string> = { '3d': '3D', floor: 'Floor', metro: 'Metro' };
const VIEW_KEY = 'paper.factory-map.view';
const savedView = (): View => {
  // `?view=` picks one for this visit; otherwise the last one chosen.
  const asked = new URLSearchParams(location.search).get('view');
  const kept = asked ?? localStorage.getItem(VIEW_KEY);
  return kept === 'metro' || kept === 'floor' ? kept : '3d';
};

// --- sign in -----------------------------------------------------------------

function showSignIn(message = ''): void {
  const email = el('input');
  email.type = 'email';
  email.autocomplete = 'username';
  email.required = true;
  const password = el('input');
  password.type = 'password';
  password.autocomplete = 'current-password';
  password.required = true;
  const error = el('p', { class: 'error', text: message });
  error.setAttribute('role', 'alert');
  const submit = el('button', { class: 'primary', text: 'Sign in' });
  submit.type = 'submit';
  const sample = el('button', { class: 'plain', text: 'Look at a sample factory' });
  sample.type = 'button';
  sample.addEventListener('click', () => showMap({ sample: true }));

  const form = el(
    'form',
    { class: 'signin' },
    el('h1', { text: 'Factory Map' }),
    el('p', {
      class: 'lede',
      text: 'Your process stages as stations, your parts’ routes as lines. Sign in with your Paper account.',
    }),
    el('label', {}, el('span', { text: 'Email' }), email),
    el('label', {}, el('span', { text: 'Password' }), password),
    error,
    submit,
    sample,
  );
  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    submit.disabled = true;
    submit.textContent = 'Signing in…';
    error.textContent = '';
    try {
      await signIn(email.value.trim(), password.value);
      showMap({ sample: false });
    } catch (problem) {
      error.textContent =
        problem instanceof Error ? problem.message : 'Could not sign in.';
      submit.disabled = false;
      submit.textContent = 'Sign in';
    }
  });
  app.replaceChildren(el('main', { class: 'centre' }, form));
  email.focus();
}

// --- the map -----------------------------------------------------------------

function showMap({ sample }: { sample: boolean }): void {
  let network: Network | null = null;
  let names: Names = { parts: new Map(), machines: new Map(), dies: new Map() };
  const selection: Selection = { line: null, stage: null, order: null };

  const status = el('p', { class: 'status' });
  status.setAttribute('role', 'status');
  const mapHost = el('div', { class: 'map-host' });
  const panel = el('aside', { class: 'panel' });
  const refresh = el('button', { class: 'outline', text: 'Refresh' });
  refresh.type = 'button';
  const leave = el('button', {
    class: 'plain',
    text: sample ? 'Sign in instead' : 'Sign out',
  });
  leave.type = 'button';
  leave.addEventListener('click', () => {
    forgetToken();
    showSignIn();
  });

  const pick = (next: Partial<Selection>) => {
    selection.line = next.line ?? null;
    selection.stage = next.stage ?? null;
    selection.order = next.order ?? null;
    if (!network) return;
    drawing().select(network, selection);
    drawPanel();
  };
  const handlers: MapHandlers = {
    pickLine: (index) => pick({ line: selection.line === index ? null : index }),
    pickStage: (id) => pick({ stage: selection.stage === id ? null : id }),
    pickOrder: (id) => pick({ order: selection.order === id ? null : id }),
    clear: () => pick({}),
  };
  // Three drawings of the one network: a 3D floor built from real models, a
  // flat-drawn floor, and a metro map.
  const scene = new Floor3D(mapHost, handlers);
  const views = {
    '3d': scene,
    floor: new FloorMap(mapHost, handlers),
    metro: new FactoryMap(mapHost, handlers),
  };
  let view: View = savedView();
  const drawing = () => views[view];

  const switcher = el('div', { class: 'switch' });
  switcher.setAttribute('role', 'group');
  switcher.setAttribute('aria-label', 'How the factory is drawn');
  const viewButtons = (['3d', 'floor', 'metro'] as const).map((each) => {
    const button = el('button', { text: VIEW_NAMES[each] });
    button.type = 'button';
    button.addEventListener('click', () => {
      if (view === each) return;
      if (view === '3d') scene.dispose();
      view = each;
      localStorage.setItem(VIEW_KEY, each);
      markView();
      draw();
    });
    switcher.append(button);
    return [each, button] as const;
  });
  const markView = () => {
    for (const [each, button] of viewButtons) {
      button.setAttribute('aria-pressed', `${view === each}`);
    }
    mapHost.classList.toggle('floor', view === 'floor');
    mapHost.classList.toggle('scene-host', view === '3d');
  };
  markView();

  const partRow = (route: PartRoute) =>
    el(
      'li',
      {},
      el('span', { text: named(names.parts, route.partId, 'Part') }),
      route.status === 'draft' && el('span', { class: 'draft', text: 'Draft' }),
    );

  const lineTag = (line: Line) => {
    const tag = el('span', { class: 'tag', text: line.label });
    tag.style.borderColor = lineColor(line.index);
    return tag;
  };

  const fact = (label: string, value: string) =>
    el('div', { class: 'fact' }, el('dt', { text: label }), el('dd', { text: value }));

  const back = () => {
    const button = el('button', { class: 'plain back', text: '← Whole factory' });
    button.type = 'button';
    button.addEventListener('click', () => pick({}));
    return button;
  };

  /** The whole business in the order a job meets it, each part a way in. */
  function chain(net: Network): Node[] {
    if (net.zones.length === 0) return [];
    const list = el('div', { class: 'chain' });
    const zoneRow = (station: Station) => {
      const zone = station.zone!;
      const button = el(
        'button',
        {},
        el('span', { text: zone.name }),
        el('strong', {
          text: zone.count == null ? 'not read' : `${zone.count} ${zone.noun}`,
        }),
      );
      button.type = 'button';
      button.addEventListener('click', () => pick({ stage: station.stage.id }));
      return button;
    };
    const zones = net.stations.filter((station) => station.zone);
    for (const station of zones.filter((s) => s.zone!.side === 'before')) {
      list.append(zoneRow(station));
    }
    const stages = net.stations.filter((station) => !station.zone);
    list.append(
      el(
        'div',
        { class: 'stages-row' },
        el('span', { text: 'Production' }),
        el('span', { text: `${stages.length} stages · ${partsText(net.routedParts)}` }),
      ),
    );
    for (const station of zones.filter((s) => s.zone!.side === 'after')) {
      list.append(zoneRow(station));
    }
    return [el('h2', { text: 'The whole chain' }), list];
  }

  function zonePanel(station: Station): Node[] {
    const zone = station.zone!;
    const shown = zone.rows.slice(0, 60);
    const list = el('ul', { class: 'parts' });
    for (const row of shown) list.append(el('li', {}, el('span', { text: row })));
    const nodes: Array<Node | false> = [
      back(),
      el('h2', { text: zone.name }),
      el(
        'dl',
        {},
        fact(
          zone.noun[0]!.toUpperCase() + zone.noun.slice(1),
          zone.count == null ? 'Could not be read' : `${zone.count}`,
        ),
        ...zone.facts.map(([label, value]) => fact(label, value)),
      ),
      zone.rows.length === 0
        ? el('p', {
            class: 'muted',
            text: zone.count === 0 ? `No ${zone.noun} yet.` : '',
          })
        : list,
      zone.rows.length > shown.length &&
        el('p', {
          class: 'muted',
          text: `And ${zone.rows.length - shown.length} more.`,
        }),
      el('p', {
        class: 'muted note',
        text: 'A count of records in Paper. Quantities are not added up here: they are in different units from one record to the next.',
      }),
    ];
    return nodes.filter((node): node is Node => node !== false);
  }

  const placeName = (net: Network, order: OrderToken) =>
    order.place.kind === 'production'
      ? 'Production'
      : (net.zones.find((zone) => order.place.kind === 'zone' && zone.key === order.place.key)
          ?.name ?? 'Orders');

  /** Every order line and where it is, in the order of the chain. */
  function whereabouts(net: Network): Node[] {
    if (net.orders.length === 0) return [];
    const places = [
      ...net.zones.filter((zone) => zone.side === 'before').map((zone) => zone.name),
      'Production',
      ...net.zones.filter((zone) => zone.side === 'after').map((zone) => zone.name),
    ];
    const list = el('ul', { class: 'orders' });
    const sorted = [...net.orders].sort(
      (a, b) =>
        places.indexOf(placeName(net, a)) - places.indexOf(placeName(net, b)) ||
        a.orderNo.localeCompare(b.orderNo),
    );
    for (const order of sorted) {
      const row = el(
        'button',
        {},
        el('strong', { text: order.orderNo }),
        el(
          'span',
          { class: 'order-text' },
          el('span', { text: [order.client, order.item].filter(Boolean).join(' · ') }),
          el('span', { class: 'muted', text: `${placeName(net, order)} — ${order.where}` }),
        ),
      );
      row.type = 'button';
      row.addEventListener('click', () => pick({ order: order.id }));
      list.append(el('li', {}, row));
    }
    return [el('h2', { text: 'Where each order is' }), list];
  }

  function orderPanel(net: Network, order: OrderToken): Node[] {
    const nodes: Array<Node | false> = [
      back(),
      el('h2', { text: `Order ${order.orderNo}` }),
      el(
        'dl',
        {},
        fact('Client', order.client || '—'),
        fact('Part', order.item || '—'),
        fact('Status in Paper', order.status),
        fact('Where', placeName(net, order)),
        ...order.facts.map(([label, value]) => fact(label, value)),
      ),
      el('p', { class: 'sequence', text: order.where }),
      order.place.kind === 'production' &&
        el('p', {
          class: 'muted note',
          text: 'Its place along the production row is how much of its run is done. The run’s steps are its own pipeline’s, so it is not shown at a named process stage.',
        }),
    ];
    return nodes.filter((node): node is Node => node !== false);
  }

  function overview(net: Network): Node[] {
    const stages = net.stations.filter((station) => !station.zone);
    const inUse = stages.filter((station) => station.inUse).length;
    const list = el('ul', { class: 'lines' });
    for (const line of net.routeLines) {
      const row = el(
        'button',
        { class: 'line-row' },
        lineTag(line),
        el(
          'span',
          { class: 'line-text' },
          el('strong', { text: sequenceText(net, line) }),
          el('span', {
            text:
              line.draftCount === 0
                ? partsText(line.routes.length)
                : `${partsText(line.routes.length)} · ${line.draftCount} still a draft`,
          }),
        ),
      );
      row.type = 'button';
      row.addEventListener('click', () => pick({ line: line.index }));
      list.append(el('li', {}, row));
    }
    return [
      el('h2', { text: 'Factory at a glance' }),
      el(
        'dl',
        {},
        fact('Stages in use', `${inUse} of ${stages.length}`),
        fact('Lines', `${net.routeLines.length}`),
        fact('Routed parts', `${net.routedParts}`),
        fact(
          'Busiest station',
          net.busiest
            ? `${net.busiest.stage.name} · ${partsText(net.busiest.partIds.length)}`
            : '—',
        ),
      ),
      ...chain(net),
      ...whereabouts(net),
      el('h2', { text: 'Lines' }),
      net.routeLines.length === 0
        ? el('p', { class: 'muted', text: 'None yet.' })
        : list,
      el('p', {
        class: 'muted note',
        text: 'Drawn from routes as they are authored. Material moving on the floor is not on the map yet: a production run does not record which stage it is at.',
      }),
    ];
  }

  function linePanel(net: Network, line: Line): Node[] {
    const list = el('ul', { class: 'parts' });
    for (const route of line.routes) list.append(partRow(route));
    return [
      back(),
      el('h2', {}, lineTag(line), ` Line ${line.index + 1}`),
      el('p', { class: 'sequence', text: sequenceText(net, line) }),
      el('h3', { text: partsText(line.routes.length) }),
      list,
    ];
  }

  function stationPanel(net: Network, station: Station): Node[] {
    if (!station.inUse) {
      return [
        back(),
        el('h2', { text: station.stage.name }),
        el('p', { class: 'muted', text: 'No route uses this stage yet.' }),
      ];
    }
    const routes = station.lineIndexes
      .flatMap((index) => net.lines[index]!.routes)
      .sort((a, b) => a.partId - b.partId);
    const list = el('ul', { class: 'parts' });
    for (const route of routes) list.append(partRow(route));
    const tags = el('div', { class: 'tags' });
    for (const index of station.lineIndexes) {
      const line = net.lines[index]!;
      const button = el('button', { class: 'tag-button' }, lineTag(line));
      button.type = 'button';
      button.title = sequenceText(net, line);
      button.addEventListener('click', () => pick({ line: index }));
      tags.append(button);
    }
    const namesOf = (ids: number[], from: Map<number, string>, kind: string) =>
      ids.length === 0
        ? el('p', { class: 'muted', text: 'None named on a route.' })
        : el('p', { text: ids.map((id) => named(from, id, kind)).join(', ') });
    return [
      back(),
      el('h2', { text: station.stage.name }),
      el(
        'dl',
        {},
        fact('Parts stopping here', `${station.partIds.length}`),
        fact('Lines through', `${station.lineIndexes.length}`),
      ),
      tags,
      el('h3', { text: 'Machines named here' }),
      namesOf(station.machineIds, names.machines, 'Machine'),
      el('h3', { text: 'Dies named here' }),
      namesOf(station.dieIds, names.dies, 'Die'),
      el('h3', { text: partsText(routes.length) }),
      list,
    ];
  }

  function drawPanel(): void {
    if (!network) return panel.replaceChildren();
    const station =
      selection.stage == null ? null : stationOf(network, selection.stage);
    const line = selection.line == null ? null : network.lines[selection.line];
    const order =
      selection.order == null
        ? null
        : network.orders.find((each) => each.id === selection.order) ?? null;
    panel.replaceChildren(
      ...(order
        ? orderPanel(network, order)
        : station?.zone
        ? zonePanel(station)
        : station
        ? stationPanel(network, station)
        : line
          ? linePanel(network, line)
          : overview(network)),
    );
  }

  function draw(): void {
    if (!network) return;
    if (network.stations.length === 0) {
      mapHost.replaceChildren(
        el(
          'div',
          { class: 'notice' },
          el('h2', { text: 'No process stages yet' }),
          el('p', {
            text: 'Stages are added where a route is authored: the Routing section of a part on the item sheet.',
          }),
        ),
      );
    } else {
      drawing().render(network, selection);
    }
    drawPanel();
  }

  let tick = 0;
  let reading = false;
  /** Reads the factory and draws it. A quiet read is one the page does on
   * its own to keep up; it does not blank the status or the button. */
  async function load(quiet = false): Promise<void> {
    if (reading) return;
    reading = true;
    if (!quiet) {
      refresh.disabled = true;
      refresh.textContent = 'Reading…';
      status.className = 'status';
      status.textContent = '';
    }
    try {
      let data: FactoryData;
      if (sample) {
        data = sampleFactory(tick);
      } else {
        const token = savedToken();
        if (!token) return showSignIn();
        data = await loadFactory(token);
      }
      names = data.names;
      network = buildNetwork(data.stages, data.routes, data.zones, data.orders);
      // A picked line or station that is no longer there is let go.
      if (selection.line != null && selection.line >= network.routeLines.length) {
        selection.line = null;
      }
      if (selection.stage != null && !stationOf(network, selection.stage)) {
        selection.stage = null;
      }
      if (
        selection.order != null &&
        !network.orders.some((each) => each.id === selection.order)
      ) {
        selection.order = null;
      }
      draw();
      if (sample) {
        status.textContent =
          'Sample data — not your factory. Its orders move on by themselves so the movement can be seen.';
        status.className = 'status sample';
      } else if (network.stations.length > 0 && network.lines.length === 0) {
        status.textContent =
          'No part has a route yet, so there are no lines to draw. Author one in a part’s Routing section on the item sheet.';
        status.className = 'status warn';
      }
    } catch (problem) {
      if (problem instanceof ApiError && problem.status === 401) {
        forgetToken();
        return showSignIn('Your session ended. Sign in again.');
      }
      const said = problem instanceof Error ? problem.message : `${problem}`;
      status.textContent = network
        ? `Could not refresh — showing the last read. ${said}`
        : said;
      status.className = 'status error';
    } finally {
      reading = false;
      refresh.disabled = false;
      refresh.textContent = 'Refresh';
    }
  }
  refresh.addEventListener('click', () => void load());

  // The page keeps up by itself: orders move when Paper says they have.
  // The sample plays itself forward instead. Stops once the page is left.
  const keepUp = window.setInterval(
    () => {
      if (!status.isConnected) return window.clearInterval(keepUp);
      if (document.hidden) return;
      tick += 1;
      void load(true);
    },
    sample ? 3500 : 20000,
  );

  // The layout depends on the width there is, so it follows the window.
  let lastSize = '';
  new ResizeObserver(() => {
    const size = `${mapHost.clientWidth}x${mapHost.clientHeight}`;
    if (size === lastSize || !network || network.stations.length === 0) return;
    lastSize = size;
    // The 3D scene only needs its camera refitted; the others lay out again.
    if (view === '3d') scene.resize();
    else drawing().render(network, selection);
  }).observe(mapHost);

  app.replaceChildren(
    el(
      'div',
      { class: 'page' },
      el(
        'header',
        {},
        el(
          'div',
          {},
          el('h1', { text: 'Factory Map' }),
          el('p', {
            class: 'lede',
            text: 'Orders in, material in, through every process stage, and out to the client. A coloured line is a route, shared by every part made the same way.',
          }),
        ),
        el('div', { class: 'actions' }, switcher, refresh, leave),
      ),
      status,
      el('div', { class: 'body' }, el('section', { class: 'card map-card' }, mapHost), panel),
    ),
  );
  void load();
}

// `?sample` opens the made-up factory directly, with no server and no sign-in.
if (new URLSearchParams(location.search).has('sample')) showMap({ sample: true });
else if (savedToken()) showMap({ sample: false });
else showSignIn();
