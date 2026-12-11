-- Changelog triggers for the Quotes module (Doc 19 Milestone 2).
-- Emits changes on `quotes` whenever a quote header or its lines change so
-- opt-in CNC replicas catch up and live-sync without touching Manufacturing.

CREATE TRIGGER IF NOT EXISTS trg_changelog_quotes_ai
  AFTER INSERT ON quotes
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('quotes', NEW.id, 'INSERT', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_quotes_au
  AFTER UPDATE ON quotes
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('quotes', NEW.id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_quotes_ad
  AFTER DELETE ON quotes
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('quotes', OLD.id, 'DELETE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_quote_lines_ai
  AFTER INSERT ON quote_lines
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('quotes', NEW.quote_id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_quote_lines_au
  AFTER UPDATE ON quote_lines
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('quotes', NEW.quote_id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_quote_lines_ad
  AFTER DELETE ON quote_lines
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('quotes', OLD.quote_id, 'UPDATE', datetime('now'));
END;
