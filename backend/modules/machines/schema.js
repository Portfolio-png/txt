'use strict';

// ---------------------------------------------------------------------------
// The machines module's tables, as initDb in server.js created them until
// 2026-11-19: the same statements, in the same order, moved here whole.
// `ensureColumnExists` adds a column an older file lacks.
// ---------------------------------------------------------------------------

const { ensureColumnExists: ensureColumn } = require('../../kernel/schema-kit');

async function createSchema({ run, all, get }) {
  const ensureColumnExists = (table, column, definition) => ensureColumn({ run, all }, table, column, definition);

  // --- Tables whose shape an older file may need rebuilt (moved 2026-11-19,
  // B37). Their rebuild, CREATE, columns and indexes run here in the order
  // they stood in initDb; triggers, data backfills and seeds stay there.
  await run(`
    CREATE TABLE IF NOT EXISTS machines (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL,
      asset_id TEXT NOT NULL UNIQUE,
      barcode TEXT NOT NULL DEFAULT '',
      primary_photo_url TEXT,
      group_id INTEGER REFERENCES groups(id),
      make_model TEXT,
      serial_number TEXT,
      location TEXT,
      installation_date TEXT,
      status TEXT NOT NULL,
      report_output_per_hour REAL,
      setup_minutes REAL,
      labor_count REAL,
      power_kw REAL,
      report_notes TEXT NOT NULL DEFAULT '',
      custom_properties TEXT NOT NULL DEFAULT '[]',
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
  `);
  // Machine barcode: unique system-generated scan code (defaults to asset_id
  // when unset, minted on create/update below).
  await ensureColumnExists('machines', 'barcode', "TEXT NOT NULL DEFAULT ''");
  // D.O.M. as a date, picked on a calendar (2026-11-24): 'YYYY-MM-DD'. Its
  // year is kept in manufactured_year too, which everything older reads.
  await ensureColumnExists('machines', 'manufactured_on', 'TEXT');
  // The motor's own date of manufacture (owner, 2026-12-01), the same shape.
  await ensureColumnExists('machines', 'motor_made_on', 'TEXT');
  // A feeder's capacity is the size of strip it takes, not a force (owner,
  // 2026-12-02): a length and a breadth, each from a minimum to a maximum.
  // Lengths: whole nanometres, with the unit they were typed in (units
  // contract).
  for (const column of FEEDER_SIZE_COLUMNS) {
    await ensureColumnExists('machines', column, 'INTEGER');
  }
  await ensureColumnExists('machines', 'feed_unit', "TEXT NOT NULL DEFAULT 'mm'");

  await ensureColumnExists('machines', 'report_output_per_hour', 'REAL');
  await ensureColumnExists('machines', 'setup_minutes', 'REAL');
  await ensureColumnExists('machines', 'labor_count', 'REAL');
  await ensureColumnExists('machines', 'power_kw', 'REAL');
  await ensureColumnExists('machines', 'report_notes', "TEXT NOT NULL DEFAULT ''");

  // The Create Machine dialog's weight and motor (owner, 2026-11-30): each a
  // dropdown of what was typed before, kept as typed — "1500", "7.5", "3
  // phase" — the way a gauge is, not parsed into a quantity.
  for (const column of MACHINE_TEXT_FIELDS.map(([, col]) => col)) {
    await ensureColumnExists('machines', column, "TEXT NOT NULL DEFAULT ''");
  }
  // The contact's address in its parts (2026-12-01).
  await require('../../kernel/address-parts').ensureAddressColumns({ run, all }, 'machines', {
    prefix: 'machine_contact_address_',
  });
  // A contact has several numbers, emails and addresses (owner, 2026-12-02).
  // Each a JSON array; the single columns above keep mirroring the FIRST, so
  // everything that reads them (the card, reports, older apps) is unchanged.
  for (const column of MACHINE_CONTACT_LIST_COLUMNS) {
    await ensureColumnExists('machines', column, "TEXT NOT NULL DEFAULT '[]'");
  }
}

/// [wire name, column] of a feeder's size: length and breadth, min and max.
const FEEDER_SIZE = [
  ['feedLengthMinNm', 'feed_length_min_nm'],
  ['feedLengthMaxNm', 'feed_length_max_nm'],
  ['feedBreadthMinNm', 'feed_breadth_min_nm'],
  ['feedBreadthMaxNm', 'feed_breadth_max_nm'],
];
const FEEDER_SIZE_COLUMNS = FEEDER_SIZE.map(([, column]) => column);

const MACHINE_CONTACT_LIST_COLUMNS = [
  'machine_contact_phones_json',
  'machine_contact_emails_json',
  'machine_contact_addresses_json',
];

/// [wire name, column, longest (60 unless said)]: the machine's free-text
/// fields added with the dialog's cards.
const MACHINE_TEXT_FIELDS = [
  ['machineWeight', 'machine_weight'],
  // Who to call about it (owner, 2026-12-01): the name, then the number,
  // email and address filled in the contact's drop-down. An address may run
  // longer than a field; an email is checked for its shape (service.js).
  ['machineContact', 'machine_contact'],
  ['machineContactPhone', 'machine_contact_phone'],
  ['machineContactEmail', 'machine_contact_email', 120],
  ['machineContactAddress', 'machine_contact_address', 300],
  // The machine's own RPM, under Properties — not the motor's (owner,
  // 2026-11-30).
  ['machineRpm', 'machine_rpm'],
  ['motorHp', 'motor_hp'],
  ['motorMake', 'motor_make'],
  ['motorPhase', 'motor_phase'],
  ['motorRpm', 'motor_rpm'],
  ['pulleySize', 'pulley_size'],
  // A compressor's spec sheet (owner, 2026-12-02: "fetch from online stores
  // details added for compressors"): the columns makers' catalogues list —
  // type, stages, lubrication, drive, working and maximum pressure (bar),
  // free air delivery (CFM), tank (litres), noise (dB). Kept as typed, like
  // the motor's figures above; each field's label carries its unit.
  ['compressorType', 'compressor_type'],
  ['compressorStages', 'compressor_stages'],
  ['compressorLubrication', 'compressor_lubrication'],
  ['compressorDrive', 'compressor_drive'],
  ['workingPressure', 'working_pressure'],
  ['maxPressure', 'max_pressure'],
  ['airDelivery', 'air_delivery'],
  ['tankCapacity', 'tank_capacity'],
  ['noiseLevel', 'noise_level'],
];

module.exports = { createSchema, MACHINE_TEXT_FIELDS, MACHINE_CONTACT_LIST_COLUMNS, FEEDER_SIZE };
