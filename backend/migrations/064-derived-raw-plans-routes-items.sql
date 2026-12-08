-- A part's raw plans and routes are part of its full record
-- (Docs/architecture/18-local-first-writes.md): GET /api/items/:id carries
-- `dieRawPlans` and `routes`, so a computer opens a part from its own copy.
-- A plan or route saved is then a change to the part, and is said so — same
-- family as 041 and 060, restored by restoreChangelogTriggers.

-- The table is the items module's (modules/items/schema.js), created by initDb
-- AFTER the migrations run. On a new database it is not there yet, so it is
-- made here too, the same statement; kept in step with schema.js by hand.
CREATE TABLE IF NOT EXISTS item_die_raw_plans (
  item_id INTEGER NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  die_id INTEGER NOT NULL,
  baseline_json TEXT NOT NULL,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  PRIMARY KEY (item_id, die_id)
);

CREATE TRIGGER IF NOT EXISTS trg_derived_item_die_raw_plans_items_ai
  AFTER INSERT ON item_die_raw_plans
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('items', NEW.item_id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_item_die_raw_plans_items_au
  AFTER UPDATE ON item_die_raw_plans
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('items', NEW.item_id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_item_die_raw_plans_items_ad
  AFTER DELETE ON item_die_raw_plans
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  SELECT 'items', OLD.item_id, 'UPDATE', datetime('now')
   WHERE EXISTS (SELECT 1 FROM items WHERE id = OLD.item_id);
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_process_routes_items_ai
  AFTER INSERT ON process_routes
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('items', NEW.part_id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_process_routes_items_au
  AFTER UPDATE ON process_routes
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('items', NEW.part_id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_process_routes_items_ad
  AFTER DELETE ON process_routes
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  SELECT 'items', OLD.part_id, 'UPDATE', datetime('now')
   WHERE EXISTS (SELECT 1 FROM items WHERE id = OLD.part_id);
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_process_route_steps_items_ai
  AFTER INSERT ON process_route_steps
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  SELECT 'items', part_id, 'UPDATE', datetime('now')
    FROM process_routes WHERE id = NEW.route_id;
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_process_route_steps_items_au
  AFTER UPDATE ON process_route_steps
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  SELECT 'items', part_id, 'UPDATE', datetime('now')
    FROM process_routes WHERE id = NEW.route_id;
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_process_route_steps_items_ad
  AFTER DELETE ON process_route_steps
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  SELECT 'items', part_id, 'UPDATE', datetime('now')
    FROM process_routes WHERE id = OLD.route_id;
END;
