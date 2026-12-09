-- Vendor groups and sub-contractors reach the changelog
-- (Docs/architecture/18-local-first-writes.md, Phase 2): both join the local
-- replica so Vendors and Clients/Item-sheet screens open and save offline.
--
-- vendor_groups is created in modules/vendors/schema.js (initDb), which runs
-- AFTER migrations on a fresh database, so it is created here too, kept in
-- step with schema.js by hand. sub_contractors has existed since 013.

CREATE TABLE IF NOT EXISTS vendor_groups (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_vendor_groups_name ON vendor_groups(name COLLATE NOCASE);

CREATE TRIGGER IF NOT EXISTS trg_changelog_vendor_groups_ai
  AFTER INSERT ON vendor_groups
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('vendor_groups', NEW.id, 'INSERT', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_vendor_groups_au
  AFTER UPDATE ON vendor_groups
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('vendor_groups', NEW.id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_vendor_groups_ad
  AFTER DELETE ON vendor_groups
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('vendor_groups', OLD.id, 'DELETE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_sub_contractors_ai
  AFTER INSERT ON sub_contractors
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('sub_contractors', NEW.id, 'INSERT', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_sub_contractors_au
  AFTER UPDATE ON sub_contractors
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('sub_contractors', NEW.id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_sub_contractors_ad
  AFTER DELETE ON sub_contractors
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('sub_contractors', OLD.id, 'DELETE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_clients_sub_contractors_au
  AFTER UPDATE OF name ON clients
  WHEN OLD.name != NEW.name
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  SELECT 'sub_contractors', id, 'UPDATE', datetime('now')
    FROM sub_contractors WHERE client_id = NEW.id;
END;
