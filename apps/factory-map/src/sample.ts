import type { FactoryData } from './api';
import type { OrderPlace, OrderToken, PartRoute, Stage } from './network';

// A made-up factory, for looking at the map with no server running. Marked
// as sample data wherever it is shown.

const STAGE_NAMES = [
  'Die',
  'Shearing',
  'Cutting',
  'Riveting',
  'Assembly',
  'Packing',
  'Barcode',
  'Billing',
  'Delivery',
];

const PART_NAMES = [
  'Dolly Plate',
  'Clamp Strip',
  'Terminal Lug',
  'Bus Bar Link',
  'Contact Finger',
  'Earth Tag',
  'Spring Clip',
  'Cover Plate',
];

/** The stops a sample order makes, in order. */
const JOURNEY: Array<[OrderPlace, string]> = [
  [{ kind: 'zone', key: 'orders' }, 'No production run yet'],
  [{ kind: 'zone', key: 'store' }, 'Run planned, not started'],
  [{ kind: 'production', fraction: 0.1, step: 'Cut' }, 'In production: 0 of 5 steps done, at Cut'],
  [{ kind: 'production', fraction: 0.3, step: 'Drill' }, 'In production: 1 of 5 steps done, at Drill'],
  [{ kind: 'production', fraction: 0.5, step: 'Rivet' }, 'In production: 2 of 5 steps done, at Rivet'],
  [{ kind: 'production', fraction: 0.7, step: 'Polish' }, 'In production: 3 of 5 steps done, at Polish'],
  [{ kind: 'production', fraction: 0.9, step: 'Pack' }, 'In production: 4 of 5 steps done, at Pack'],
  [{ kind: 'zone', key: 'finished' }, 'Made, waiting for dispatch'],
  [{ kind: 'zone', key: 'dispatch' }, 'Part delivered'],
  [{ kind: 'zone', key: 'clients' }, 'Delivered in full'],
];

const SAMPLE_ORDERS: Array<[orderNo: string, client: string, item: string, start: number, pace: number]> = [
  ['1001', 'Volt Switchgear', 'Dolly Plate', 4, 2],
  ['1002', 'Volt Switchgear', 'Terminal Lug', 1, 3],
  ['1003', 'Apex Panels', 'Bus Bar Link', 2, 4],
  ['1004', 'Apex Panels', 'Earth Tag', 8, 5],
  ['1005', 'Kiran Electricals', 'Clamp Strip', 5, 2],
  ['1006', 'Sunrise Controls', 'Contact Finger', 0, 3],
  ['1007', 'Kiran Electricals', 'Spring Clip', 6, 4],
  ['1008', 'Sunrise Controls', 'Cover Plate', 0, 6],
];

/** The made-up factory. [tick] moves its orders along: the sample plays
 * itself so the movement can be seen with no server. */
export function sampleFactory(tick = 0): FactoryData {
  const orders: OrderToken[] = SAMPLE_ORDERS.map(
    ([orderNo, client, item, start, pace], i) => {
      const stop = (start + Math.floor(tick / pace)) % JOURNEY.length;
      const [place, where] = JOURNEY[stop]!;
      return {
        id: i + 1,
        orderNo,
        client,
        item,
        status: stop === JOURNEY.length - 1 ? 'Completed' : stop === 0 ? 'Not started' : 'In progress',
        place,
        where,
        facts: [],
      };
    },
  );
  const stages: Stage[] = STAGE_NAMES.map((name, i) => ({
    id: i + 1,
    code: name.toLowerCase(),
    name,
    position: i + 1,
  }));
  const routes: PartRoute[] = [];
  const parts = new Map<number, string>();
  const add = (
    count: number,
    stageIds: number[],
    machineAtFirst: number | null = null,
    drafts = 0,
  ) => {
    for (let n = 0; n < count; n += 1) {
      const partId = routes.length + 1;
      parts.set(
        partId,
        `${PART_NAMES[partId % PART_NAMES.length]} · SA${String(partId).padStart(3, '0')}`,
      );
      routes.push({
        id: partId,
        partId,
        version: 1,
        status: n < drafts ? 'draft' : 'active',
        steps: stageIds.map((stageId, i) => ({
          stageId,
          seq: i + 1,
          stageName: STAGE_NAMES[stageId - 1] ?? '',
          machineId: i === 0 ? machineAtFirst : null,
          dieId: stageId === 1 ? 100 + (partId % 3) : null,
        })),
      });
    }
  };
  add(12, [1, 2, 3, 6, 9], 1);
  add(7, [1, 2, 3, 4, 5, 6, 9], 2);
  add(4, [2, 3, 6, 7, 9], 3);
  add(2, [1, 3, 5, 6, 9], 1, 1);
  add(1, [2, 6, 9], 3);
  const zone = (
    key: string,
    name: string,
    side: 'before' | 'after',
    noun: string,
    rows: string[],
    facts: Array<[string, string]> = [],
  ) => ({ key, name, side, noun, count: rows.length, rows, facts });
  const zones = [
    zone(
      'orders',
      'Orders',
      'before',
      'order lines',
      [
        '1001 · Volt Switchgear · Dolly Plate · In progress',
        '1002 · Volt Switchgear · Terminal Lug · Not started',
        '1003 · Apex Panels · Bus Bar Link · Delayed',
        '1004 · Apex Panels · Earth Tag · Completed',
        '1005 · Kiran Electricals · Clamp Strip · In progress',
      ],
      [
        ['In progress', '2'],
        ['Not started', '1'],
        ['Delayed', '1'],
        ['Completed', '1'],
      ],
    ),
    zone('vendors', 'Vendors', 'before', 'vendors', [
      'Metro Metals',
      'Shree Coils',
      'National Rivets',
    ]),
    zone(
      'reception',
      'Reception',
      'before',
      'reception challans',
      ['RC-00012 · Metro Metals · Received', 'RC-00013 · Shree Coils · Received'],
      [['Received', '2']],
    ),
    zone(
      'store',
      'Raw store',
      'before',
      'materials',
      [
        'CR Sheet · D grade · 1.2 mm',
        'CR Sheet · DD grade · 0.8 mm',
        'Brass Strip · 0.6 mm',
        'Copper Coil · 1.0 mm',
        'Rivet 3 × 6',
        'Spring S-14',
      ],
      [
        ['Available', '5'],
        ['Reserved', '1'],
        ['Low stock', '1'],
      ],
    ),
    zone('finished', 'Finished goods', 'after', 'completed runs', [
      'RUN-0001 · Dolly Plate',
      'RUN-0002 · Terminal Lug',
      'RUN-0003 · Earth Tag',
    ]),
    zone(
      'dispatch',
      'Dispatch',
      'after',
      'delivery challans',
      ['DC-00007 · Apex Panels · Delivered', 'DC-00008 · Volt Switchgear · Delivered'],
      [['Delivered', '2']],
    ),
    zone('clients', 'Clients', 'after', 'clients', [
      'Volt Switchgear',
      'Apex Panels',
      'Kiran Electricals',
      'Sunrise Controls',
    ]),
  ];
  return {
    stages,
    routes,
    zones,
    orders,
    names: {
      parts,
      machines: new Map([
        [1, 'Press 20T'],
        [2, 'Press 40T'],
        [3, 'Shear 1'],
      ]),
      dies: new Map([
        [100, 'D-100'],
        [101, 'D-101'],
        [102, 'D-102'],
      ]),
    },
  };
}
