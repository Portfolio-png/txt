-- CNC jobs on the shop floor (doc 19).
--
-- An order line shows how far its CNC jobs have got, so a job that starts,
-- finishes or goes, or whose pipeline does, is a change to that order line too
-- (the pattern of 041 for pipeline runs).

CREATE TRIGGER IF NOT EXISTS trg_derived_work_orders_order_items_au
  AFTER UPDATE ON work_orders
  WHEN NEW.status IS NOT OLD.status OR NEW.started_at IS NOT OLD.started_at
    OR NEW.pipeline_started_at IS NOT OLD.pipeline_started_at
    OR NEW.pipeline_completed_at IS NOT OLD.pipeline_completed_at
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('order_items', NEW.order_item_id, 'UPDATE', datetime('now'));
END;

CREATE TRIGGER IF NOT EXISTS trg_derived_work_orders_order_items_ad
  AFTER DELETE ON work_orders
BEGIN
  INSERT INTO changelog (table_name, record_id, event_type, timestamp)
  VALUES ('order_items', OLD.order_item_id, 'UPDATE', datetime('now'));
END;

-- The part records orders made for themselves before items.order_only existed:
-- named "<part> (<order no>)" by the order form and "<part> (<quote no>#<n>)"
-- by a converted quote. A database with no CNC jobs has none.
UPDATE items SET order_only = 1
 WHERE EXISTS (
   SELECT 1 FROM work_orders w
    LEFT JOIN quotes q ON q.id = w.quote_id
    WHERE w.item_id = items.id
      AND (items.name = w.item_name || ' (' || w.order_no || ')'
           OR (q.quote_no IS NOT NULL AND items.name LIKE '% (' || q.quote_no || '#%)'))
 );
