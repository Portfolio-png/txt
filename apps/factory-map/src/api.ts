import type { OrderToken, PartRoute, RouteStep, Stage, Zone } from './network';

// The Paper backend, reached through the dev server's /api proxy.

/** What the map calls the records its routes point at. */
export interface Names {
  parts: Map<number, string>;
  machines: Map<number, string>;
  dies: Map<number, string>;
}

export interface FactoryData {
  stages: Stage[];
  routes: PartRoute[];
  names: Names;
  zones: Zone[];
  orders: OrderToken[];
}

export class ApiError extends Error {
  constructor(
    message: string,
    readonly status: number,
  ) {
    super(message);
  }
}

const TOKEN_KEY = 'paper.factory-map.token';

export const savedToken = () => sessionStorage.getItem(TOKEN_KEY);
export const forgetToken = () => sessionStorage.removeItem(TOKEN_KEY);

type Json = Record<string, unknown>;

async function request(path: string, init: RequestInit = {}): Promise<Json> {
  let response: Response;
  try {
    response = await fetch(path, init);
  } catch {
    throw new ApiError(
      'Could not reach the Paper server. Is the backend running?',
      0,
    );
  }
  let body: Json = {};
  try {
    body = (await response.json()) as Json;
  } catch {
    // No readable body: handled as a plain failure below.
  }
  if (!response.ok || body.success === false) {
    const said = typeof body.error === 'string' ? body.error.trim() : '';
    throw new ApiError(
      said || `The server refused that (${response.status}).`,
      response.status,
    );
  }
  return body;
}

export async function signIn(email: string, password: string): Promise<string> {
  const body = await request('/api/auth/login', {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      // Its own kind of device, so this does not end the desktop session.
      'X-Client-Platform': 'web',
    },
    body: JSON.stringify({ email, password }),
  });
  const token = typeof body.token === 'string' ? body.token : '';
  if (!token) throw new ApiError('The server did not send a session.', 500);
  sessionStorage.setItem(TOKEN_KEY, token);
  return token;
}

const num = (value: unknown): number | null => {
  const n = typeof value === 'number' ? value : Number.parseInt(`${value}`, 10);
  return Number.isFinite(n) ? n : null;
};
const text = (...values: unknown[]): string => {
  for (const value of values) {
    if (typeof value === 'string' && value.trim()) return value.trim();
  }
  return '';
};
const rows = (value: unknown): Json[] =>
  Array.isArray(value)
    ? value.filter((row): row is Json => typeof row === 'object' && row !== null)
    : [];

function readStage(row: Json): Stage | null {
  const id = num(row.id);
  if (id == null) return null;
  return {
    id,
    code: text(row.code),
    name: text(row.name) || `Stage ${id}`,
    position: num(row.position) ?? 0,
  };
}

function readRoute(row: Json): PartRoute | null {
  const id = num(row.id);
  const partId = num(row.part_id ?? row.partId);
  if (id == null || partId == null) return null;
  const status = text(row.status);
  const steps: RouteStep[] = [];
  for (const step of rows(row.steps)) {
    const stageId = num(step.stage_id ?? step.stageId);
    if (stageId == null) continue;
    steps.push({
      stageId,
      seq: num(step.seq) ?? steps.length + 1,
      stageName: text(step.stage_name, step.stageName),
      machineId: num(step.machine_id ?? step.machineId),
      dieId: num(step.die_id ?? step.dieId),
    });
  }
  return {
    id,
    partId,
    version: num(row.version) ?? 1,
    status: status === 'active' || status === 'retired' ? status : 'draft',
    steps,
  };
}

/** The names are a courtesy: a list that cannot be read leaves ids showing. */
async function nameList(
  token: string,
  path: string,
  key: string,
  label: (row: Json) => string,
): Promise<Map<number, string>> {
  const names = new Map<number, string>();
  try {
    const body = await request(path, {
      headers: { Authorization: `Bearer ${token}` },
    });
    for (const row of rows(body[key])) {
      const id = num(row.id);
      const name = label(row);
      if (id != null && name) names.set(id, name);
    }
  } catch {
    // Left empty on purpose.
  }
  return names;
}

/** "notStarted" and "in_progress" as a person would write them. */
const plain = (value: string) => {
  const words = value
    .replace(/([a-z])([A-Z])/g, '$1 $2')
    .replace(/[_-]+/g, ' ')
    .trim()
    .toLowerCase();
  return words ? words[0]!.toUpperCase() + words.slice(1) : 'Not set';
};

/** How many rows carry each value of a field, most common first. */
function tally(list: Json[], field: string): Array<[string, string]> {
  const counts = new Map<string, number>();
  for (const row of list) {
    const key = plain(text(row[field]));
    counts.set(key, (counts.get(key) ?? 0) + 1);
  }
  return [...counts.entries()]
    .sort((a, b) => b[1] - a[1])
    .map(([label, count]) => [label, `${count}`]);
}

const joined = (...values: unknown[]) =>
  values
    .map((value) => (typeof value === 'number' ? `${value}` : text(value)))
    .filter(Boolean)
    .join(' · ');

interface ZoneSpec {
  key: string;
  name: string;
  side: Zone['side'];
  noun: string;
  path: string;
  /** The key the list arrives under. */
  list: string[];
  row: (row: Json) => string;
  facts?: (list: Json[], body: Json) => Zone['facts'];
}

// The rest of the business, in the order a job meets it. Each zone is one
// existing list read and only COUNTS records: quantities are in different
// units from one record to the next and are never added up here.
const ZONES: ZoneSpec[] = [
  {
    key: 'orders',
    name: 'Orders',
    side: 'before',
    noun: 'order lines',
    path: '/api/orders',
    list: ['orders'],
    row: (r) => joined(r.orderNo, r.clientName, r.itemName, plain(text(r.status))),
    facts: (list) => tally(list, 'status'),
  },
  {
    key: 'vendors',
    name: 'Vendors',
    side: 'before',
    noun: 'vendors',
    path: '/api/vendors',
    list: ['vendors'],
    row: (r) => joined(r.name, r.alias),
  },
  {
    key: 'reception',
    name: 'Reception',
    side: 'before',
    noun: 'reception challans',
    path: '/api/challans',
    list: ['data', 'challans'],
    row: (r) =>
      joined(r.challanNo, r.challan_no, r.vendorName, r.supplierName, r.date, plain(text(r.status))),
    facts: (list) => tally(list, 'status'),
  },
  {
    key: 'store',
    name: 'Raw store',
    side: 'before',
    noun: 'materials',
    path: '/api/inventory/overview',
    list: ['materials'],
    row: (r) => joined(r.name, r.grade, r.thickness, r.barcode),
    facts: (list, body) => {
      const health = (body.health ?? {}) as Json;
      return [
        ...tally(list, 'inventoryState'),
        ['Low stock', `${num(health.lowStockCount) ?? 0}`],
        ['Waiting to be reconciled', `${num(health.pendingReconciliationCount) ?? 0}`],
      ];
    },
  },
  {
    key: 'finished',
    name: 'Finished goods',
    side: 'after',
    noun: 'completed runs',
    path: '/api/production-runs/completed',
    list: ['productionRuns', 'data'],
    row: (r) => joined(r.runCode, r.itemName, r.variationPathLabel),
  },
  {
    key: 'dispatch',
    name: 'Dispatch',
    side: 'after',
    noun: 'delivery challans',
    path: '/api/delivery-challans',
    list: ['data', 'challans'],
    row: (r) =>
      joined(r.challanNo, r.challan_no, r.clientName, r.date, plain(text(r.status))),
    facts: (list) => tally(list, 'status'),
  },
  {
    key: 'clients',
    name: 'Clients',
    side: 'after',
    noun: 'clients',
    path: '/api/clients',
    list: ['clients'],
    row: (r) => joined(r.name, r.alias),
  },
];

/** One zone from its list read. A read that is refused still gives a zone:
 * it stands on the map and says it could not be read. */
async function readZone(token: string, spec: ZoneSpec): Promise<Zone> {
  const base = { key: spec.key, name: spec.name, side: spec.side, noun: spec.noun };
  try {
    const body = await request(spec.path, {
      headers: { Authorization: `Bearer ${token}` },
    });
    const key = spec.list.find((each) => Array.isArray(body[each]));
    const list = rows(key ? body[key] : []);
    return {
      ...base,
      count: list.length,
      facts: spec.facts ? spec.facts(list, body) : [],
      rows: list.map(spec.row).filter(Boolean),
    };
  } catch (problem) {
    return {
      ...base,
      count: null,
      facts: [
        [
          'Could not be read',
          problem instanceof ApiError && problem.status === 403
            ? 'This account may not see it'
            : problem instanceof Error
              ? problem.message
              : 'Unknown reason',
        ],
      ],
      rows: [],
    };
  }
}

const DONE = new Set(['completed', 'done', 'skipped']);
const DOING = new Set(['in_progress', 'inprogress', 'active', 'running']);

/** Where each order line is, from what the orders and their runs record.
 *
 * Paper knows an order's place only this finely: no run yet, a run planned,
 * a run under way (and how many of its steps are done), made, part delivered,
 * delivered. A line whose facts cannot be read stays in the order book. */
async function readOrders(token: string): Promise<OrderToken[]> {
  const auth = { headers: { Authorization: `Bearer ${token}` } };
  let orders: Json[];
  try {
    orders = rows((await request('/api/orders', auth)).orders);
  } catch {
    return [];
  }
  const progress = new Map<number, Json>();
  try {
    const body = await request('/api/orders/fulfilment', auth);
    for (const row of rows(body.fulfilment)) {
      const id = num(row.orderItemId);
      if (id != null) progress.set(id, row);
    }
  } catch {
    // Without it every line is shown in the order book, which is true.
  }
  // The runs of the orders that are in production, asked once per order.
  const runsOf = new Map<string, Promise<Json[]>>();
  const runs = (orderNo: string) => {
    let pending = runsOf.get(orderNo);
    if (!pending) {
      pending = request(
        `/api/orders/${encodeURIComponent(orderNo)}/pipeline-runs`,
        auth,
      ).then(
        (body) => rows(body.runs),
        () => [],
      );
      runsOf.set(orderNo, pending);
    }
    return pending;
  };

  return Promise.all(
    orders.map(async (order): Promise<OrderToken | null> => {
      const id = num(order.id);
      if (id == null) return null;
      const orderNo = text(order.orderNo) || `${id}`;
      const base = {
        id,
        orderNo,
        client: text(order.clientName),
        item: joined(order.itemName, order.variationPathLabel),
        status: plain(text(order.status)),
      };
      const zone = (key: string, where: string, facts: OrderToken['facts'] = []) => ({
        ...base,
        place: { kind: 'zone' as const, key },
        where,
        facts,
      });
      const made = progress.get(id);
      if (!made) return zone('orders', 'In the order book');
      const ordered = num(made.orderedQty) ?? 0;
      const delivered = num(made.deliveredQty) ?? 0;
      const unit = text(made.orderedUnit);
      // Both numbers are the server's, in the order line's own unit.
      const deliveredFact: OrderToken['facts'] = [
        ['Delivered', `${delivered} of ${ordered} ${unit}`.trim()],
      ];
      if (ordered > 0 && delivered >= ordered) {
        return zone('clients', 'Delivered in full', deliveredFact);
      }
      if (delivered > 0) return zone('dispatch', 'Part delivered', deliveredFact);
      switch (text(made.runStatus)) {
        case 'completed':
          return zone('finished', 'Made, waiting for dispatch');
        case 'notStarted':
          return zone('store', 'Run planned, not started');
        case 'inProgress': {
          const mine = (await runs(orderNo)).filter(
            (run) => num(run.orderItemId) === id,
          );
          const run =
            mine.find((each) => text(each.status) !== 'completed') ?? mine[0];
          const steps = Object.entries(
            (run?.nodeStatuses ?? {}) as Record<string, unknown>,
          );
          const done = steps.filter(([, state]) => DONE.has(text(state))).length;
          const at =
            steps.find(([, state]) => DOING.has(text(state).toLowerCase())) ??
            steps.find(([, state]) => !DONE.has(text(state)));
          const step = at ? plain(at[0]) : '';
          return {
            ...base,
            place: {
              kind: 'production',
              fraction: steps.length ? done / steps.length : 0,
              step,
            },
            where: steps.length
              ? `In production: ${done} of ${steps.length} steps done${step ? `, at ${step}` : ''}`
              : 'In production',
            facts: [
              ['Run', text(run?.name) || 'Unnamed'],
              ['Steps done', `${done} of ${steps.length}`],
            ],
          };
        }
        default:
          return zone('orders', 'No production run yet');
      }
    }),
  ).then((list) => list.filter((each): each is OrderToken => each !== null));
}

export async function loadFactory(token: string): Promise<FactoryData> {
  const zonesRead = Promise.all(ZONES.map((spec) => readZone(token, spec)));
  const ordersRead = readOrders(token);
  const [network, parts, machines, dies] = await Promise.all([
    request('/api/process-stages/network', {
      headers: { Authorization: `Bearer ${token}` },
    }),
    nameList(token, '/api/items', 'items', (row) =>
      [
        text(row.displayName, row.display_name, row.name),
        text(row.partCode, row.part_code),
      ]
        .filter(Boolean)
        .join(' · '),
    ),
    nameList(token, '/api/machines', 'machines', (row) =>
      text(row.name, row.assetId, row.asset_id),
    ),
    nameList(token, '/api/dies', 'dies', (row) =>
      text(row.toolCode, row.tool_code, row.name),
    ),
  ]);
  return {
    stages: rows(network.stages)
      .map(readStage)
      .filter((stage): stage is Stage => stage !== null),
    routes: rows(network.routes)
      .map(readRoute)
      .filter((route): route is PartRoute => route !== null),
    names: { parts, machines, dies },
    zones: await zonesRead,
    orders: await ordersRead,
  };
}
