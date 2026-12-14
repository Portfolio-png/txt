'use strict';

const { deskRoutes } = require('../../kernel/desk-kit');

// ---------------------------------------------------------------------------
// HTTP routes for CNC Work Orders (Doc 19 Milestone 3).
// ---------------------------------------------------------------------------

function registerWorkOrdersRoutes({
  app,
  desk,
  requirePermission,
  trackCreate,
  trackUpdate,
  trackDelete,
}) {
  const send = deskRoutes(desk, {
    create: trackCreate,
    update: trackUpdate,
    delete: trackDelete,
  });

  app.get(
    '/api/work-orders',
    requirePermission('orders.read'),
    send('work_orders.list', (req) => ({
      status: req.query.status,
      machineId: req.query.machineId,
      orderNo: req.query.orderNo,
      search: req.query.search,
    })),
  );

  app.get(
    '/api/work-orders/:id',
    requirePermission('orders.read'),
    send('work_orders.get', (req) => ({ id: req.params.id })),
  );

  app.post(
    '/api/work-orders',
    requirePermission('orders.create'),
    send('work_orders.create', (req) => ({ data: req.body || {} }), { status: 201 }),
  );

  app.post(
    '/api/work-orders/from-order',
    requirePermission('orders.create'),
    send(
      'work_orders.createFromOrder',
      (req) => ({
        orderItemId: req.body?.orderItemId,
        quoteId: req.body?.quoteId,
        quoteLineId: req.body?.quoteLineId,
      }),
      { status: 201 },
    ),
  );

  app.post(
    '/api/work-orders/intake',
    requirePermission('orders.create'),
    send('work_orders.intake', (req) => ({ data: req.body || {} }), { status: 201 }),
  );

  app.patch(
    '/api/work-orders/:id/details',
    requirePermission('orders.update'),
    send('work_orders.updateDetails', (req) => ({ id: req.params.id, data: req.body || {} })),
  );

  app.patch(
    '/api/work-orders/:id/machine',
    requirePermission('orders.update'),
    send('work_orders.assignMachine', (req) => ({
      id: req.params.id,
      machineId: req.body?.machineId,
      machineName: req.body?.machineName,
    })),
  );

  app.put(
    '/api/work-orders/:id/machines/:machineId',
    requirePermission('orders.update'),
    send('work_orders.setMachinePieces', (req) => ({
      id: req.params.id,
      machineId: req.params.machineId,
      quantity: req.body?.quantity,
    })),
  );

  app.put(
    '/api/work-orders/:id/stage',
    requirePermission('orders.update'),
    send('work_orders.moveToStage', (req) => ({ id: req.params.id, seq: req.body?.seq })),
  );

  app.put(
    '/api/work-orders/:id/pipeline',
    requirePermission('orders.update'),
    send('work_orders.setPipeline', (req) => ({ id: req.params.id, pipelineId: req.body?.pipelineId })),
  );

  app.put(
    '/api/work-orders/:id/skipped-stages',
    requirePermission('orders.update'),
    send('work_orders.skipStages', (req) => ({ id: req.params.id, stageIds: req.body?.stageIds })),
  );

  app.post(
    '/api/work-orders/:id/save-as-item',
    requirePermission('items.create'),
    send('work_orders.saveAsItem', (req) => ({ id: req.params.id, name: req.body?.name })),
  );

  app.patch(
    '/api/work-orders/:id/progress',
    requirePermission('orders.update'),
    send('work_orders.progress', (req) => ({
      id: req.params.id,
      completedDelta: req.body?.completedDelta,
      scrapDelta: req.body?.scrapDelta,
      completedQty: req.body?.completedQty,
      scrapQty: req.body?.scrapQty,
      status: req.body?.status,
      note: req.body?.note,
      machineId: req.body?.machineId,
    })),
  );

  app.post(
    '/api/work-orders/:id/dispatch',
    requirePermission('challans.create'),
    send('work_orders.dispatch', (req) => ({
      id: req.params.id,
      quantity: req.body?.quantity,
      notes: req.body?.notes,
    })),
  );

  app.delete(
    '/api/work-orders/:id',
    requirePermission('orders.delete'),
    send('work_orders.delete', (req) => ({ id: req.params.id })),
  );
}

module.exports = { registerWorkOrdersRoutes };
