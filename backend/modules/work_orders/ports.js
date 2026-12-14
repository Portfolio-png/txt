'use strict';

/// SQL for "what do this order line's CNC jobs say its status is": completed
/// when every job has gone out or finished its pipeline (with no pipeline:
/// when its pieces are made), in progress once one's pipeline or work has
/// started, and NULL otherwise — an order nobody has started keeps the status
/// it was given (a draft stays a draft). Handed out as text for the reason production's
/// orderItemRunStatusSql is: the order list filters and counts on it.
function orderItemJobStatusSql(orderItemIdSql) {
  return `(SELECT
            CASE
              WHEN COUNT(wo.id) = 0 THEN NULL
              WHEN SUM(CASE WHEN wo.status = 'dispatched'
                              OR wo.pipeline_completed_at IS NOT NULL
                              OR (wo.pipeline_id IS NULL AND wo.status = 'done')
                            THEN 1 ELSE 0 END) = COUNT(wo.id) THEN 'completed'
              WHEN SUM(CASE WHEN wo.started_at IS NOT NULL OR wo.pipeline_started_at IS NOT NULL
                            THEN 1 ELSE 0 END) > 0 THEN 'inProgress'
              ELSE NULL
            END
           FROM work_orders wo
           WHERE wo.order_item_id = ${orderItemIdSql} AND wo.status <> 'cancelled'
          )`;
}

module.exports = { orderItemJobStatusSql };
