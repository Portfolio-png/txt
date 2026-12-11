-- CNC Work Orders changelog triggers (Doc 19 Milestone 3).

CREATE TRIGGER IF NOT EXISTS trg_changelog_work_orders_ai
  AFTER INSERT ON work_orders
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('work_orders', NEW.id, 'INSERT', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_work_orders_au
  AFTER UPDATE ON work_orders
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('work_orders', NEW.id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_changelog_work_orders_ad
  AFTER DELETE ON work_orders
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('work_orders', OLD.id, 'DELETE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_work_order_logs_insert
  AFTER INSERT ON work_order_logs
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('work_orders', NEW.work_order_id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_work_order_logs_delete
  AFTER DELETE ON work_order_logs
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('work_orders', OLD.work_order_id, 'UPDATE', datetime('now'));
END;
