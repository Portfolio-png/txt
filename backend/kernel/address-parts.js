'use strict';

// ---------------------------------------------------------------------------
// An address the way a form asks for it (owner, 2026-12-01: "give a format
// like usually forms has"): house and building, street and area, city,
// district, state, and the six-digit PIN code. A record keeps the parts in
// columns `address_<part>` and its one-line `address` is written from them,
// so everything that already reads `address` goes on reading it.
// ---------------------------------------------------------------------------

/// [wire name, column, longest], in the order a form asks and a letter prints.
const ADDRESS_PARTS = [
  ['line1', 'address_line1', 160],
  ['line2', 'address_line2', 160],
  ['city', 'address_city', 80],
  ['district', 'address_district', 80],
  ['state', 'address_state', 80],
  ['pincode', 'address_pincode', 6],
];

/// The parts a body sends, cleaned — or a refusal. Absent = { parts: null }
/// (keep what is there).
function readAddressParts(raw) {
  if (raw === undefined) return { parts: null };
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
    return { refusal: 'The address must be its parts: line1, line2, city, district, state, pincode.' };
  }
  const parts = {};
  for (const [wire, , longest] of ADDRESS_PARTS) {
    const text = raw[wire] == null ? '' : String(raw[wire]).trim().replace(/\s+/g, ' ');
    if (text.length > longest) {
      return { refusal: `The address ${wire} is too long (${longest} characters at most).` };
    }
    parts[wire] = text;
  }
  if (parts.pincode && !/^\d{6}$/.test(parts.pincode)) {
    return { refusal: 'The PIN code is six digits.' };
  }
  return { parts };
}

/// "12 Shanti Niwas, MG Road, Pune, Pune, Maharashtra - 411001". Empty parts
/// are left out.
function addressLine(parts) {
  const head = [parts.line1, parts.line2, parts.city, parts.district, parts.state]
    .filter(Boolean)
    .join(', ');
  if (!parts.pincode) return head;
  return head ? `${head} - ${parts.pincode}` : parts.pincode;
}

/// Where a record keeps its parts: `address_line1`… beside a one-line
/// `address`, unless it says otherwise (a machine's contact keeps
/// `machine_contact_address_line1`… beside `machine_contact_address`).
function columnsFor({ prefix = 'address_' } = {}) {
  return ADDRESS_PARTS.map(([wire, column, longest]) => [wire, prefix + column.slice('address_'.length), longest]);
}

/// A row's parts, for its DTO. A column not there yet reads as empty.
function addressPartsOf(row, options = {}) {
  return Object.fromEntries(columnsFor(options).map(([wire, column]) => [wire, (row && row[column]) || '']));
}

/// Adds the part columns a table lacks. A table not created yet is left
/// alone; the write below adds them when it first needs them.
async function ensureAddressColumns({ run, all }, table, options = {}) {
  const have = new Set((await all(`PRAGMA table_info(${table})`)).map((column) => column.name));
  if (!have.size) return;
  for (const [, column] of columnsFor(options)) {
    if (!have.has(column)) {
      console.log(`Migrating ${table}: adding ${column}`);
      await run(`ALTER TABLE ${table} ADD COLUMN ${column} TEXT NOT NULL DEFAULT ''`);
    }
  }
}

/// Writes [parts] and the one-line address from them onto [table] row [id].
/// [table] and the columns are the caller's own, never a request's.
async function writeAddressParts({ run, all }, table, id, parts, options = {}) {
  const { lineColumn = 'address' } = options;
  await ensureAddressColumns({ run, all }, table, options);
  const columns = columnsFor(options);
  await run(
    `UPDATE ${table} SET ${columns.map(([, column]) => `${column} = ?`).join(', ')}, ${lineColumn} = ? WHERE id = ?`,
    [...columns.map(([wire]) => parts[wire]), addressLine(parts), id],
  );
}

module.exports = {
  ADDRESS_PARTS,
  readAddressParts,
  addressLine,
  addressPartsOf,
  ensureAddressColumns,
  writeAddressParts,
};
