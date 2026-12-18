'use strict';

// ---------------------------------------------------------------------------
// Die identity — the code a die is known by on the floor.
//
// "The cutting die for the forty-eighth Dolly patti in Switch Action" is
// CDSADP48: the type's initials, then D for die, then the part's own code.
//
// This module is authoritative. The Flutter side mirrors buildDieCode so the
// field can fill in as someone picks a type (packages/core_erp/lib/features/
// dies/domain/die_code.dart), but anything that reaches the database comes
// through here.
//
// initialsOf is REUSED from the part's rule rather than rewritten. It already
// carries the decisions that matter — a word must start with an ASCII letter,
// and the character is tested before it is upper-cased because Node's
// toUpperCase is locale-sensitive and Dart's is not — and a die code that
// disagreed with its part code about what counts as a letter would be worse
// than either rule alone.
// ---------------------------------------------------------------------------

const { initialsOf } = require('../items/part-identity');

// The kinds the floor makes today.
//
// A third is a ROW here, not a branch anywhere else: the code rule reads the
// label, so adding { slug: 'deepdraw', label: 'Deep Drawing' } yields
// DDD<part code> with no other change, and the Dart enum beside it is the only
// other place that has to learn the word.
const DIE_TYPES = [
  { slug: 'cutting', label: 'Cutting' },
  { slug: 'bending', label: 'Bending' },
  // The factory sheet lists three dies against a part — cutting, riveting and
  // assembly — and the sheet was inventing codes for the last two because
  // neither was a type here. They yield RD<part code> and AD<part code>, NOT
  // R<part code> and A<part code>: the D is what stops a die code colliding
  // with the part code it is derived from when somebody scans one.
  { slug: 'riveting', label: 'Riveting' },
  { slug: 'assembly', label: 'Assembly' },
];

const DIE_TYPE_SLUGS = DIE_TYPES.map((type) => type.slug);

/** The label for a slug, or '' when it is not one we know. */
function dieTypeLabel(slug, customLabel = '') {
  const found = DIE_TYPES.find((type) => type.slug === String(slug || '').trim());
  if (found) return found.label;
  // A type the shop typed. Its label is the only place the words survive —
  // there is no row to look them up in — and the code is built from the
  // label's initials, so without this a typed type derives '' and the die
  // comes back with no code at all.
  return String(customLabel || '').trim();
}

// The slug for a label the shop typed: lower case, non-alphanumerics to '-'.
//
// Deliberately NOT unique-checked and NOT stored in a table. A die type is a
// word on a tool, not a master somebody maintains — the four built-ins exist
// because the code rule needs their labels, and a typed one carries its own
// label beside it for the same reason.
function slugifyDieType(label) {
  return String(label || '')
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '');
}

/// Whether this (slug, label) pair can name a die type.
///
/// A built-in slug needs no label. Anything else needs one, because the label
/// is what the code is built from — accepting a bare unknown slug would store
/// a die whose code can never be re-derived.
function isUsableDieType(slug, customLabel = '') {
  const trimmed = String(slug || '').trim();
  if (!trimmed) return true; // no type at all is allowed; no code is derived
  if (DIE_TYPE_SLUGS.includes(trimmed)) return true;
  return String(customLabel || '').trim().length > 0;
}

// The code for a die, or '' when there is nothing to build one from.
//
// Both halves are required. A die code of just "D" names nothing, and one that
// was only the part's code would collide with the part itself the moment
// either is scanned.
function buildDieCode({ dieType, partCode, dieTypeLabel: customLabel } = {}) {
  const letters = initialsOf(dieTypeLabel(dieType, customLabel));
  const code = String(partCode || '').trim().toUpperCase();
  if (!letters || !code) return '';
  return `${letters}D${code}`;
}

// The first free code in the CDSADP48, CDSADP48-2, CDSADP48-3 … series.
//
// Needed because dies.tool_code is unique ACROSS THE FACTORY while
// items.part_code is unique only within its group (see migration 045's index):
// two groups may each hold an SADP48, and their cutting dies both derive
// CDSADP48. That is not a mistake anyone made, so the answer is a suffix to
// choose from — never a silent overwrite, and never a retry of the write that
// was refused.
async function nextFreeDieCode(base, { get, excludeId = null } = {}) {
  const root = String(base || '').trim().toUpperCase();
  if (!root) return '';
  for (let suffix = 0; suffix < 50; suffix += 1) {
    const candidate = suffix === 0 ? root : `${root}-${suffix + 1}`;
    const taken = await get(
      'SELECT id FROM dies WHERE UPPER(tool_code) = ? AND (? IS NULL OR id <> ?)',
      [candidate, excludeId, excludeId],
    );
    if (!taken) return candidate;
  }
  // Fifty dies on one part code is not a naming collision any more, so stop
  // guessing and let the caller say so.
  return '';
}

// ---------------------------------------------------------------------------
// The code a die is known by (owner, 2026-12-18; Docs/architecture/
// 20-part-and-die-codes.md): its part's letters, -D, and the die's own number
// — the row's id, never reused. SADP-D48. CDSADP48 and CDSADP48-2 were built
// from the part's code and clashed whenever it did; a die shared by two parts
// was named after one of them only.
//
// The part's letters WITHOUT its properties, so the brass and the steel part
// punched on one tool name the same die. With no part: DIE-48.
// ---------------------------------------------------------------------------

/// SADP + 48 → SADP-D48; no letters → DIE-48; '' until the die has its number.
function dieCodeFor(letters, id) {
  const number = Number(id);
  if (!Number.isInteger(number) || number <= 0) return '';
  const text = String(letters || '').toUpperCase().replace(/[^A-Z0-9]+/g, '');
  return text ? `${text}-D${number}` : `DIE-${number}`;
}

/// What a die shows before the server has given its number: SADP-D….
function dieCodePreview(letters) {
  const text = String(letters || '').toUpperCase().replace(/[^A-Z0-9]+/g, '');
  return text ? `${text}-D…` : 'DIE-…';
}

/// Whether [code] is something nobody chose: blank, a preview, a die code
/// built the old way — the type's initials, D, and one of [partCodes] (with
/// or without -2) — or DIE- and a time, which is what a die with no part got.
/// A Mac still on the old app builds those by itself.
function isAutomaticDieCode(code, { dieType, dieTypeLabel: customLabel, partCodes = [] } = {}) {
  const text = String(code ?? '').trim().toUpperCase();
  if (!text) return true;
  if (text.endsWith('…') || text.endsWith('...')) return true;
  if (/^DIE-\d{10,}$/.test(text)) return true;
  const letters = initialsOf(dieTypeLabel(dieType, customLabel));
  if (!letters) return false;
  return partCodes.some((partCode) => {
    const part = String(partCode || '').trim().toUpperCase();
    if (!part) return false;
    const base = `${letters}D${part}`;
    return text === base || (text.startsWith(`${base}-`) && /^\d+$/.test(text.slice(base.length + 1)));
  });
}

/// The part codes an old automatic die code may have been built from, for a
/// die linked to no part: CDSADP48 → ['SADP48'], CDSADP48-2 → ['SADP48-2',
/// 'SADP48'], CDSADP-12 → ['SADP-12', 'SADP']. [] when it does not start with
/// the type's initials and D. The caller looks each up as a part code.
function partCodesInOldDieCode(code, { dieType, dieTypeLabel: customLabel } = {}) {
  const text = String(code ?? '').trim().toUpperCase();
  const letters = initialsOf(dieTypeLabel(dieType, customLabel));
  if (!letters || !text.startsWith(`${letters}D`)) return [];
  const rest = text.slice(letters.length + 1);
  if (!rest) return [];
  const bare = rest.replace(/-\d+$/, '');
  return bare && bare !== rest ? [rest, bare] : [rest];
}

module.exports = {
  partCodesInOldDieCode,
  DIE_TYPES,
  DIE_TYPE_SLUGS,
  dieTypeLabel,
  slugifyDieType,
  isUsableDieType,
  buildDieCode,
  nextFreeDieCode,
  dieCodeFor,
  dieCodePreview,
  isAutomaticDieCode,
};
