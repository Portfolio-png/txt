'use strict';

const {
  badRequest,
  parseLength,
  lengthDto,
  cleanNameFormat,
  buildName,
  createRawFormWork,
  registerRawFormRoutes,
} = require('./raw-forms');

// ---------------------------------------------------------------------------
// Springs — the second raw-material form, on the same engine as Rivets
// (raw-forms.js; Docs/architecture/13-raw-material-forms.md).
//
// The owner, 2026-11-25:
//
//   Kind   Double Hook  an extension spring, a hook at each end (the first
//                       drawing): Coil Length, Coil Number, Coil OD, Coil ID,
//                       Wire Gauge
//          Conical      wound down from a large end to a small one (the
//                       second picture): Free Length, Total Coils, Small OD,
//                       Large OD, Wire Diameter
//          Iron Connector  the Double Hook's coil and sizes, no hooks
//          Other        any other spring, told by its PHOTO (owner,
//                       2026-12-07): no sizes — its Spring Type and Spring
//                       Code, both needed (the code is what tells two of them
//                       apart, and is in the name), and its Wire Thickness,
//                       optional, typed as the shop says it ("22 SWG",
//                       "0.8 mm")
//   Type   typed ("5 A Steel"), stored Title Case; the form offers the types
//          the springs already have, and a + to add another (2026-12-07)
//   Wire Grade on every kind but Other; the shop's Spring Code on all.
//
// What tells two springs apart is everything measured — "let [the wire
// gauge] be the differentiator". What the NAME says is the user's choice:
// each spring carries its naming format, an ordered list of blocks joined by
// a space, X, + or -, so "Double Hook Spring 114 X 6" can become
// "Double Hook Spring 114 X 6 - 22 SWG". Two springs may not share a name
// (the items list could not tell them apart): the engine refuses it and says
// to put the block that differs into the name.
// ---------------------------------------------------------------------------

const FORM_KEY = 'raw_materials.springs';

const MAX_TEXT = 40;

const KINDS = ['Double Hook', 'Conical', 'Iron Connector', 'Other'];

/// A spring known by its photo: no sizes; of its wire, only a thickness.
const isOther = (kind) => kind === 'Other';

/// The sizes of each kind: key → [label, 'mm' | 'count', required].
const EXTENSION = {
  coilLength: ['Coil Length', 'mm', true],
  coilNumber: ['Coil Number', 'count', true],
  coilOd: ['Coil OD', 'mm', false],
  coilId: ['Coil ID', 'mm', false],
};
const CONICAL = {
  freeLength: ['Free Length', 'mm', true],
  totalCoils: ['Total Coils', 'count', true],
  smallOd: ['Small OD', 'mm', false],
  largeOd: ['Large OD', 'mm', false],
  wireDiameter: ['Wire Diameter', 'mm', false],
};
const SIZES = { 'Double Hook': EXTENSION, Conical: CONICAL, 'Iron Connector': EXTENSION, Other: {} };

/// Text fields any kind may carry (Wire Gauge where the wire is gauged, not
/// measured: the extension kinds).
const TEXTS = {
  springType: 'Spring Type',
  wireGauge: 'Wire Gauge',
  wireGrade: 'Wire Grade',
};

/// The blocks a name can be made of, for a kind.
function blocksFor(kind) {
  if (isOther(kind)) return ['springType', 'spring', 'code', 'wireThickness'];
  return [
    'kind',
    'spring',
    'springType',
    ...Object.keys(SIZES[kind]),
    ...(kind === 'Conical' ? [] : ['wireGauge']),
    'wireGrade',
  ];
}

/// The name a spring gets until somebody arranges it otherwise:
/// "Double Hook Spring 114 X 6", "Conical Spring 20 X 5".
function defaultFormat(kind) {
  if (isOther(kind)) {
    // "5 A Steel Spring - SP12"
    return [
      { block: 'springType', sep: ' ' },
      { block: 'spring', sep: ' ' },
      { block: 'code', sep: '-' },
    ];
  }
  const [length, count] = kind === 'Conical' ? ['freeLength', 'totalCoils'] : ['coilLength', 'coilNumber'];
  return [
    { block: 'kind', sep: ' ' },
    { block: 'spring', sep: ' ' },
    { block: length, sep: ' ' },
    { block: count, sep: 'x' },
  ];
}

/// "double  hook" → "Double Hook".
function titleCase(text) {
  return text
    .toLowerCase()
    .split(' ')
    .map((word) => (word ? word[0].toUpperCase() + word.slice(1) : word))
    .join(' ');
}

function cleanText(raw, label) {
  const text = String(raw ?? '').trim().replace(/\s+/g, ' ');
  if (text.length > MAX_TEXT) throw badRequest(`Keep ${label} under ${MAX_TEXT} characters.`);
  return text;
}

function cleanCount(raw, label, required) {
  const text = String(raw ?? '').trim();
  if (!text) {
    if (required) throw badRequest(`${label} is needed.`, 'missing_field');
    return null;
  }
  if (!/^\d{1,4}(\.\d{1,4})?$/.test(text) || Number(text) <= 0) {
    throw badRequest(`${label} must be a number above 0, like 6 or 6.5.`, 'bad_coil_number');
  }
  return Number(text);
}

function cleanFormat(raw, kind) {
  return cleanNameFormat(raw, blocksFor(kind), defaultFormat(kind), `a ${kind} spring`);
}

function cleanSpec(body) {
  // Before kinds, the form sent the hook as coilHook: read as the kind.
  const typedKind = cleanText(body.kind ?? body.coilHook, 'Spring Kind');
  if (!typedKind) throw badRequest('Spring Kind is needed.', 'missing_field');
  const kind = KINDS.find((k) => k.toLowerCase() === typedKind.toLowerCase());
  if (!kind) throw badRequest(`Spring Kind is ${KINDS.join(', ')}.`, 'bad_kind');

  const spec = { kind };
  if (isOther(kind)) {
    // Known by its photo: its type and code are all there is to tell it by.
    const springType = cleanText(body.springType, 'Spring Type');
    if (!springType) throw badRequest('Spring Type is needed.', 'missing_field');
    const code = cleanText(body.code, 'Spring Code');
    if (!code) throw badRequest('Spring Code is needed: it tells this spring from others of its type.', 'missing_code');
    spec.springType = titleCase(springType);
    spec.code = code;
    spec.wireThickness = cleanText(body.wireThickness, 'Wire Thickness');
    spec.nameFormat = cleanFormat(body.nameFormat, kind);
    return spec;
  }
  for (const [key, [label, unit, required]] of Object.entries(SIZES[kind])) {
    spec[key] = unit === 'count' ? cleanCount(body[key], label, required) : parseLength(body[key], label, required);
  }
  const [inner, outer, innerLabel, outerLabel] =
    kind === 'Conical' ? ['smallOd', 'largeOd', 'Small OD', 'Large OD'] : ['coilId', 'coilOd', 'Coil ID', 'Coil OD'];
  if (spec[inner] && spec[outer] && spec[inner].nm >= spec[outer].nm) {
    throw badRequest(`${innerLabel} must be smaller than ${outerLabel}.`, 'id_not_under_od');
  }
  for (const [key, label] of Object.entries(TEXTS)) {
    if (key === 'wireGauge' && kind === 'Conical') continue;
    const text = cleanText(body[key], label);
    spec[key] = key === 'springType' ? (text ? titleCase(text) : '') : text;
  }
  spec.nameFormat = cleanFormat(body.nameFormat, kind);
  return spec;
}

/// A block's words in the name, or '' when the spring has none.
function blockText(spec, block) {
  if (block === 'kind') return spec.kind;
  if (block === 'spring') return 'Spring';
  const value = spec[block];
  if (value == null) return '';
  if (typeof value === 'object') {
    const text = value.text || '';
    if (!text) return '';
    return value.unit && value.unit !== 'mm' ? `${text} ${value.unit}` : text;
  }
  return String(value);
}

/// The spring's name, from its spec and its naming format. The one place it
/// is built. A block with nothing in it is left out with its separator.
function springName(spec) {
  const format = spec.nameFormat || defaultFormat(spec.kind || 'Double Hook');
  return buildName(format, (block) => blockText(spec, block)) || `${spec.kind} Spring`;
}

/// Two springs with this key are the same spring: everything measured, the
/// wire included. Lengths in nanometres, so "114" and "114.0" are one.
function specKey(spec) {
  const parts = [spec.kind.toLowerCase(), (spec.springType || '').toLowerCase()];
  for (const key of Object.keys(SIZES[spec.kind])) {
    const value = spec[key];
    parts.push(value == null ? '' : typeof value === 'object' ? value.nm : value);
  }
  parts.push((spec.wireGauge || '').toLowerCase(), (spec.wireGrade || '').toLowerCase());
  // A photo spring is told by its code — and by its wire's thickness, added
  // only when given so a spring saved before it keeps its key.
  if (isOther(spec.kind)) {
    parts.push((spec.code || '').toLowerCase());
    if (spec.wireThickness) parts.push(`wt${spec.wireThickness.toLowerCase()}`);
  }
  return parts.join('|');
}

/// Older springs were stored before kinds: coilHook was the kind.
function kindOf(values) {
  return values.kind || values.coilHook || 'Double Hook';
}

const SPRING_FORM = {
  key: FORM_KEY,
  noun: 'spring',
  plural: 'springs',
  group: 'Springs',
  clean: cleanSpec,
  name: springName,
  specKey,
  // Allow saving whenever any spec field differs, even if the built name matches.
  uniqueNames: false,
  fields: (values) => {
    const kind = kindOf(values);
    const sizes = SIZES[kind] || EXTENSION;
    return {
      kind,
      springType: values.springType || '',
      ...Object.fromEntries(
        Object.entries(sizes).map(([key, [, unit]]) => [
          key,
          unit === 'count'
            ? values[key] == null ? null : Number(values[key])
            : lengthDto(values[key]),
        ]),
      ),
      wireGauge: values.wireGauge || '',
      wireGrade: values.wireGrade || '',
      wireThickness: values.wireThickness || '',
      nameFormat: values.nameFormat || defaultFormat(kind),
    };
  },
};

function createSpringWork(deps) {
  const work = createRawFormWork(deps, SPRING_FORM);
  return {
    listSprings: work.list,
    getSpring: work.get,
    createSpring: work.create,
    updateSpring: work.update,
  };
}

function registerSpringRoutes(ctx) {
  registerRawFormRoutes(ctx, 'springs');
}

module.exports = {
  FORM_KEY,
  KINDS,
  SPRING_FORM,
  createSpringWork,
  registerSpringRoutes,
  springName,
  specKey,
  defaultFormat,
  blocksFor,
};
