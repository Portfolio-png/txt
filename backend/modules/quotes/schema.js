'use strict';

// ---------------------------------------------------------------------------
// Quotes module tables (Doc 19 Milestone 2 — CNC job shop & Paper quoting).
//
// Strictly additive: existing Manufacturing databases neither lose data nor
// change their existing schema stamps.
// ---------------------------------------------------------------------------

async function createSchema({ run }) {
  await run(`
    CREATE TABLE IF NOT EXISTS quotes (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      quote_no TEXT NOT NULL UNIQUE,
      client_id INTEGER NOT NULL REFERENCES clients(id),
      client_name TEXT NOT NULL DEFAULT '',
      status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'sent', 'approved', 'converted', 'cancelled')),
      valid_until TEXT,
      currency TEXT NOT NULL DEFAULT 'INR',
      notes TEXT NOT NULL DEFAULT '',
      converted_order_no TEXT,
      converted_at TEXT,
      created_by INTEGER,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
  `);
  await run('CREATE INDEX IF NOT EXISTS idx_quotes_client ON quotes(client_id)');
  await run('CREATE INDEX IF NOT EXISTS idx_quotes_status ON quotes(status)');
  await run('CREATE INDEX IF NOT EXISTS idx_quotes_created ON quotes(created_at)');

  await run(`
    CREATE TABLE IF NOT EXISTS quote_lines (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      quote_id INTEGER NOT NULL REFERENCES quotes(id) ON DELETE CASCADE,
      seq INTEGER NOT NULL,
      title TEXT NOT NULL DEFAULT '',
      cad_file_key TEXT DEFAULT NULL,
      cad_file_name TEXT NOT NULL DEFAULT '',
      cad_format TEXT NOT NULL DEFAULT '',
      cad_bounds_json TEXT NOT NULL DEFAULT '{}',
      material_name TEXT NOT NULL DEFAULT '',
      machine_id INTEGER REFERENCES machines(id),
      machine_name TEXT NOT NULL DEFAULT '',
      route_steps_json TEXT NOT NULL DEFAULT '[]',
      estimated_minutes REAL NOT NULL DEFAULT 0,
      quantity INTEGER NOT NULL DEFAULT 1,
      unit_price REAL NOT NULL DEFAULT 0,
      setup_fee REAL NOT NULL DEFAULT 0,
      line_total REAL NOT NULL DEFAULT 0,
      item_id INTEGER REFERENCES items(id),
      order_item_id INTEGER REFERENCES order_items(id),
      notes TEXT NOT NULL DEFAULT ''
    )
  `);
  await run('CREATE INDEX IF NOT EXISTS idx_quote_lines_quote ON quote_lines(quote_id)');
}

module.exports = { createSchema };
