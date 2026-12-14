'use strict';

const {
  PRICE_BASES,
  badRequest,
  parseMillimetres,
  parseLength,
  parsePrice,
  formatPrice,
  lengthDto,
  cleanNameFormat,
  buildName,
  createRawFormWork,
  registerRawFormRoutes,
} = require('./raw-forms');

// ---------------------------------------------------------------------------
// Rivets — the first raw-material form (Docs/architecture/13-raw-material-forms.md).
//
// A rivet is an ordinary item filed under the default Rivets group
// (system_key raw_materials.rivets), so stock, challans, BOM lines and orders
// treat it like any other item. What makes it a rivet is its spec, one row in
// raw_material_specs, and its name is BUILT from that spec here — never typed.
// The blocks are arranged by the user (owner, 2026-12-07: "rearrange name …
// like we have in springs"); until then, the name every rivet always had:
//
//   Bimetal Rivet 3.5 X 1.3 / 2.0 X 2.0 Flat (0.25)
//   {type}  Rivet {Head Outer Dia} X {Head Inner Dia} / {Shank Dia} X {Shank Length} {Head} ({Silver Layer})
//
// A flat head also has a Head Length — how tall the head is (owner,
// 2026-12-07). Optional (rivets saved before it have none), never on a round
// head, and in the name only when the user puts it there.
//
// The same spec twice is the same rivet: refused with 409 and the one that
// exists. Vendors quote a price for a rivet (item_vendor_prices), per piece,
// per 100, per 1000 or per kg.
//
//   GET  /api/raw-materials/rivets          all rivets, with their vendors
//   GET  /api/raw-materials/rivets/:id      one (id = the item's id)
//   POST /api/raw-materials/rivets          make one
//   PUT  /api/raw-materials/rivets/:id      change its spec, code or vendors
//
// Its own path segment, gated as `items` by the central CRUD map (server.js)
// and declared in kernel/registry.js. Under /api/items/ it would be swallowed
// by /api/items/:id.
//
// Numbers: lengths are integer nanometres (the units contract's base for a
// length) with the text as typed kept beside them, so 2.0 shows as 2.0 again.
// Prices are integer micro-rupees, so ₹0.035 a piece is exact. No floats.
// ---------------------------------------------------------------------------

const FORM_KEY = 'raw_materials.rivets';

const HEAD_TYPES = { F: 'Flat', R: 'Round' };

/// The three kinds of rivet the shop uses (owner, 2026-11-25: "that's all").
/// Matched ignoring case; "Aluminum" is taken as Aluminium. Only a bimetal
/// rivet has a silver layer — it is the silver on the copper — so there it is
/// required, and on the other two it must be blank.
const RIVET_TYPES = ['Bimetal', 'Copper', 'Aluminium'];
const RIVET_TYPE_ALIASES = { aluminum: 'Aluminium' };
const hasSilverLayer = (rivetType) => rivetType === 'Bimetal';

/// The dimensions, in the order the name prints them. Silver Layer is only
/// for a bimetal rivet (see RIVET_TYPES); without one it is left out of the name.
const DIMENSIONS = [
  { key: 'headOd', label: 'Head Outer Diameter', required: true },
  { key: 'headDia', label: 'Head Inner Diameter', required: true },
  { key: 'headLength', label: 'Head Length', required: false },
  { key: 'shankDia', label: 'Shank Diameter', required: true },
  { key: 'shankLength', label: 'Shank Length', required: true },
  { key: 'silverLayer', label: 'Silver Layer', required: false },
];

function cleanSpec(body) {
  const typed = String(body.rivetType ?? '').trim().replace(/\s+/g, ' ');
  if (!typed) throw badRequest('Rivet Type is needed.', 'missing_type');
  const rivetType =
    RIVET_TYPES.find((t) => t.toLowerCase() === typed.toLowerCase()) ||
    RIVET_TYPE_ALIASES[typed.toLowerCase()];
  if (!rivetType) {
    throw badRequest(`Rivet Type is ${RIVET_TYPES.join(', ')}.`, 'bad_type');
  }
  const headType = String(body.headType ?? '').trim().toUpperCase();
  if (!HEAD_TYPES[headType]) throw badRequest('Head Type is F (flat) or R (round).', 'bad_head_type');
  const spec = { rivetType, headType };
  for (const dim of DIMENSIONS) {
    if (dim.key === 'silverLayer' || dim.key === 'headLength') continue;
    spec[dim.key] = parseLength(body[dim.key], dim.label, dim.required);
  }
  if (headType === 'F') {
    spec.headLength = parseLength(body.headLength, 'Head Length', false);
  } else {
    if (String(body.headLength?.text ?? body.headLength ?? '').trim()) {
      throw badRequest('Head Length is for a flat head; leave it blank on a round one.', 'no_head_length');
    }
    spec.headLength = null;
  }
  if (hasSilverLayer(rivetType)) {
    spec.silverLayer = parseLength(body.silverLayer, 'Silver Layer', true);
  } else {
    if (String(body.silverLayer?.text ?? body.silverLayer ?? '').trim()) {
      throw badRequest(`A ${rivetType.toLowerCase()} rivet has no silver layer; leave it blank.`, 'no_silver_layer');
    }
    spec.silverLayer = null;
  }
  spec.nameFormat = cleanNameFormat(body.nameFormat, NAME_BLOCKS, DEFAULT_FORMAT, 'a rivet');
  return spec;
}

/// The blocks a rivet's name can be made of.
const NAME_BLOCKS = [
  'rivetType',
  'rivet',
  'headOd',
  'headDia',
  'headLength',
  'shankDia',
  'shankLength',
  'headType',
  'silverLayer',
];

/// The name every rivet had before names could be arranged.
const DEFAULT_FORMAT = [
  { block: 'rivetType', sep: ' ' },
  { block: 'rivet', sep: ' ' },
  { block: 'headOd', sep: ' ' },
  { block: 'headDia', sep: 'x' },
  { block: 'shankDia', sep: '/' },
  { block: 'shankLength', sep: 'x' },
  { block: 'headType', sep: ' ' },
  { block: 'silverLayer', sep: ' ' },
];

/// A block's words in the name, or '' when the rivet has none.
function blockText(spec, block) {
  if (block === 'rivetType') return spec.rivetType;
  if (block === 'rivet') return 'Rivet';
  if (block === 'headType') return HEAD_TYPES[spec.headType] || '';
  const dim = spec[block];
  const raw = dim?.text || '';
  if (!raw) return '';
  const unit = dim.unit && dim.unit !== 'mm' ? ` ${dim.unit}` : '';
  const text = `${raw}${unit}`;
  // The silver layer reads in brackets: "Flat (0.25)" or "Flat (10 thou)".
  return block === 'silverLayer' ? `(${text})` : text;
}

/// The rivet's name, from its spec and its naming format. The one place it
/// is built.
function rivetName(spec) {
  return buildName(spec.nameFormat || DEFAULT_FORMAT, (block) => blockText(spec, block)) || `${spec.rivetType} Rivet`;
}

/// Two rivets with this key are the same rivet. Built from the nanometres,
/// so "2" and "2.0" are one size.
function specKey(spec) {
  const nm = (key) => (spec[key] ? spec[key].nm : '');
  const parts = [
    spec.rivetType.toLowerCase(),
    spec.headType,
    ...['headOd', 'headDia', 'shankDia', 'shankLength', 'silverLayer'].map(nm),
  ];
  // Added last, and only when given, so a rivet saved before Head Length
  // keeps the key it was stored under.
  if (spec.headLength) parts.push(`hl${spec.headLength.nm}`);
  return parts.join('|');
}

/// The rivet form, as the raw-form engine (raw-forms.js) takes it.
const RIVET_FORM = {
  key: FORM_KEY,
  noun: 'rivet',
  plural: 'rivets',
  group: 'Rivets',
  clean: cleanSpec,
  name: rivetName,
  specKey,
  // Allow saving whenever any spec field differs, even if the built name matches.
  uniqueNames: false,
  fields: (values) => ({
    rivetType: values.rivetType || '',
    headType: values.headType || '',
    headTypeLabel: HEAD_TYPES[values.headType] || '',
    ...Object.fromEntries(DIMENSIONS.map((d) => [d.key, lengthDto(values[d.key])])),
    nameFormat: values.nameFormat || DEFAULT_FORMAT,
  }),
};

/// The handlers, under the names operations.js asks for.
function createRivetWork(deps) {
  const work = createRawFormWork(deps, RIVET_FORM);
  return {
    listRivets: work.list,
    getRivet: work.get,
    createRivet: work.create,
    updateRivet: work.update,
  };
}

function registerRivetRoutes(ctx) {
  registerRawFormRoutes(ctx, 'rivets');
}

module.exports = {
  FORM_KEY,
  HEAD_TYPES,
  RIVET_TYPES,
  DIMENSIONS,
  DEFAULT_FORMAT,
  NAME_BLOCKS,
  PRICE_BASES,
  RIVET_FORM,
  createRivetWork,
  registerRivetRoutes,
  rivetName,
  specKey,
  parseMillimetres,
  parsePrice,
  formatPrice,
};
