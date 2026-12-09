-- Phase 4 (Docs/architecture/18-local-first-writes.md): inventory sets and
-- freelancer jobs/batches/tasks reach the changelog and local replica.
--
-- freelancer_job_* tables are created in modules/jobs/schema.js (initDb),
-- which runs AFTER migrations on a fresh database, so they are created here
-- too (matching schema.js), while inventory_sets has existed since 001-init.sql.

CREATE TABLE IF NOT EXISTS freelancer_job_batches (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  freelancer_id INTEGER REFERENCES employees(id),
  batch_number TEXT NOT NULL UNIQUE,
  status TEXT NOT NULL DEFAULT 'assigned',
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS freelancer_jobs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  batch_id INTEGER REFERENCES freelancer_job_batches(id) ON DELETE SET NULL,
  item_id INTEGER REFERENCES items(id),
  variation_leaf_node_id INTEGER NOT NULL DEFAULT 0,
  quantity INTEGER NOT NULL DEFAULT 1,
  status TEXT NOT NULL DEFAULT 'pending',
  payout_balance REAL NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  run_id TEXT REFERENCES pipeline_runs(id) ON DELETE CASCADE,
  node_id TEXT,
  rejected_quantity REAL NOT NULL DEFAULT 0,
  rejection_note TEXT NOT NULL DEFAULT ''
);

CREATE TABLE IF NOT EXISTS freelancer_job_tasks (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  job_id INTEGER NOT NULL REFERENCES freelancer_jobs(id) ON DELETE CASCADE,
  item_id INTEGER NOT NULL REFERENCES items(id),
  variation_leaf_node_id INTEGER NOT NULL DEFAULT 0,
  required_quantity REAL NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'pending',
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE TRIGGER IF NOT EXISTS trg_changelog_inventory_sets_ai
  AFTER INSERT ON inventory_sets
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('inventory_sets', NEW.id, 'INSERT', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_inventory_sets_au
  AFTER UPDATE ON inventory_sets
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('inventory_sets', NEW.id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_inventory_sets_ad
  AFTER DELETE ON inventory_sets
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('inventory_sets', OLD.id, 'DELETE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_set_lines_sets_ai
  AFTER INSERT ON inventory_set_lines
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('inventory_sets', NEW.set_id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_set_lines_sets_au
  AFTER UPDATE ON inventory_set_lines
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('inventory_sets', NEW.set_id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_set_lines_sets_ad
  AFTER DELETE ON inventory_set_lines
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('inventory_sets', OLD.set_id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_freelancer_job_batches_ai
  AFTER INSERT ON freelancer_job_batches
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('freelancer_job_batches', NEW.id, 'INSERT', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_freelancer_job_batches_au
  AFTER UPDATE ON freelancer_job_batches
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('freelancer_job_batches', NEW.id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_freelancer_job_batches_ad
  AFTER DELETE ON freelancer_job_batches
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('freelancer_job_batches', OLD.id, 'DELETE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_freelancer_jobs_ai
  AFTER INSERT ON freelancer_jobs
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('freelancer_jobs', NEW.id, 'INSERT', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_freelancer_jobs_au
  AFTER UPDATE ON freelancer_jobs
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('freelancer_jobs', NEW.id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_freelancer_jobs_ad
  AFTER DELETE ON freelancer_jobs
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('freelancer_jobs', OLD.id, 'DELETE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_freelancer_job_tasks_ai
  AFTER INSERT ON freelancer_job_tasks
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('freelancer_job_tasks', NEW.id, 'INSERT', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_freelancer_job_tasks_au
  AFTER UPDATE ON freelancer_job_tasks
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('freelancer_job_tasks', NEW.id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_freelancer_job_tasks_ad
  AFTER DELETE ON freelancer_job_tasks
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('freelancer_job_tasks', OLD.id, 'DELETE', datetime('now'));
END;

-- A run's attached stock lives in run_barcode_inputs, which the run's own
-- record carries (`attachedBarcodeInputs`): a change to it is a change to the
-- run. Without these, stock put on a run queued on the Mac vanished from the
-- run screen once sent, and never came back (doc 18, L30). Recreated at every
-- boot by restoreChangelogTriggers, so a database that ran 066 before gets
-- them too.
CREATE TRIGGER IF NOT EXISTS trg_derived_run_inputs_runs_ai
  AFTER INSERT ON run_barcode_inputs
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('pipeline_runs', NEW.run_id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_run_inputs_runs_au
  AFTER UPDATE ON run_barcode_inputs
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('pipeline_runs', NEW.run_id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_run_inputs_runs_ad
  AFTER DELETE ON run_barcode_inputs
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('pipeline_runs', OLD.run_id, 'UPDATE', datetime('now'));
END;
