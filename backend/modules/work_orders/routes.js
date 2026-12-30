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

  // Before '/:id', which would answer for them.
  // The owner's week on his phone (skill cnc-owner-manager §0.5).
  app.get('/api/work-orders/week', requirePermission('orders.read'), send('work_orders.week', () => ({})));
  // The floor's numbers for one version of a pipeline (doc 21 P5).
  app.get(
    '/api/work-orders/pipeline-tracking',
    requirePermission('orders.read'),
    send('work_orders.pipelineTracking', (req) => ({ versionId: req.query.versionId })),
  );
  // Pieces waiting too long at a step (doc 22 S3); the desk lets super
  // admins only.
  app.get(
    '/api/work-orders/alerts',
    requirePermission('orders.read'),
    send('work_orders.alerts.list'),
  );
  app.post(
    '/api/work-orders/alerts/check',
    requirePermission('orders.read'),
    send('work_orders.alerts.check', (req) => ({ at: req.body?.at })),
  );
  app.post(
    '/api/work-orders/alerts/:alertId/dismiss',
    requirePermission('orders.read'),
    send('work_orders.alerts.dismiss', (req) => ({ id: req.params.alertId })),
  );
  app.get(
    '/api/work-orders/file-sections',
    requirePermission('orders.read'),
    send('work_orders.fileSections.list'),
  );
  app.post(
    '/api/work-orders/file-sections',
    requirePermission('orders.create'),
    send('work_orders.fileSections.create', (req) => ({ name: req.body?.name })),
  );
  app.patch(
    '/api/work-orders/file-sections/:id',
    requirePermission('orders.create'),
    send('work_orders.fileSections.rename', (req) => ({ id: req.params.id, name: req.body?.name })),
  );
  app.delete(
    '/api/work-orders/file-sections/:id',
    requirePermission('orders.create'),
    send('work_orders.fileSections.delete', (req) => ({ id: req.params.id })),
  );
  app.get(
    '/api/work-orders/files',
    requirePermission('orders.read'),
    send('work_orders.files.list', (req) => ({ orderNo: req.query.orderNo })),
  );

  app.post(
    '/api/work-orders/alerts/devices',
    requirePermission('orders.read'),
    send('work_orders.alerts.devices.add', (req) => ({ label: req.body?.label })),
  );

  app.post(
    '/api/work-orders/alerts/devices/:deviceId/revoke',
    requirePermission('orders.read'),
    send('work_orders.alerts.devices.revoke', (req) => ({ id: req.params.deviceId })),
  );

  app.post(
    '/api/work-orders/files',
    requirePermission('orders.update'),
    send('work_orders.files.add', (req) => ({ orderNo: req.body?.orderNo, files: req.body?.files })),
  );

  app.patch(
    '/api/work-orders/files/:id',
    requirePermission('orders.update'),
    send('work_orders.files.rename', (req) => ({ id: req.params.id, name: req.body?.name })),
  );

  app.get(
    '/api/work-orders/benches',
    requirePermission('orders.read'),
    send('work_orders.benches.list'),
  );
  app.post(
    '/api/work-orders/benches',
    requirePermission('orders.create'),
    send('work_orders.benches.create', (req) => ({ name: req.body?.name })),
  );
  app.delete(
    '/api/work-orders/benches/:id',
    requirePermission('orders.create'),
    send('work_orders.benches.delete', (req) => ({ id: req.params.id })),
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
      nodeKey: req.body?.nodeKey,
      pass: req.body?.pass,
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
      nodeKey: req.body?.nodeKey,
      pass: req.body?.pass,
    })),
  );

  // The floor of a job divided on the floor (doc 21 P4).
  for (const what of ['finish', 'scrap']) {
    app.post(
      `/api/work-orders/:id/lots/${what}`,
      requirePermission('orders.update'),
      send(`work_orders.lots.${what}`, (req) => ({
        id: req.params.id,
        nodeKey: req.body?.nodeKey,
        pass: req.body?.pass,
        pieces: req.body?.pieces,
        machineId: req.body?.machineId,
        occurredAt: req.body?.occurredAt,
      })),
    );
  }

  app.post(
    '/api/work-orders/:id/lots/report',
    requirePermission('orders.update'),
    send('work_orders.lots.report', (req) => ({
      id: req.params.id,
      nodeKey: req.body?.nodeKey,
      pass: req.body?.pass,
      state: req.body?.state,
      pieces: req.body?.pieces,
      weightMg: req.body?.weightMg,
      note: req.body?.note,
      photoKey: req.body?.photoKey,
      photoKeys: req.body?.photoKeys,
      source: req.body?.source,
      requestKey: req.body?.requestKey,
      occurredAt: req.body?.occurredAt,
    })),
  );

  // Pieces waiting before a stage, taken (owner, 2026-12-28).
  app.post(
    '/api/work-orders/:id/lots/take',
    requirePermission('orders.update'),
    send('work_orders.lots.take', (req) => ({
      id: req.params.id,
      nodeKey: req.body?.nodeKey,
      pass: req.body?.pass,
      pieces: req.body?.pieces,
      requestKey: req.body?.requestKey,
      occurredAt: req.body?.occurredAt,
    })),
  );

  // The owner's note on a stage (skill cnc-owner-manager §0.5).
  app.post(
    '/api/work-orders/:id/notes',
    requirePermission('orders.update'),
    send('work_orders.notes.add', (req) => ({
      id: req.params.id,
      nodeKey: req.body?.nodeKey,
      pass: req.body?.pass,
      text: req.body?.text,
      requestKey: req.body?.requestKey,
      occurredAt: req.body?.occurredAt,
    })),
  );

  app.post(
    '/api/work-orders/:id/lots/divide',
    requirePermission('orders.update'),
    send('work_orders.lots.divide', (req) => ({
      id: req.params.id,
      nodeKey: req.body?.nodeKey,
      pass: req.body?.pass,
      ways: req.body?.ways,
      occurredAt: req.body?.occurredAt,
    })),
  );

  app.delete(
    '/api/work-orders/:id/moves/:moveId',
    requirePermission('orders.update'),
    send('work_orders.lots.takeBack', (req) => ({ id: req.params.id, moveId: req.params.moveId })),
  );

  app.post(
    '/api/work-orders/:id/scrap',
    requirePermission('orders.update'),
    send('work_orders.addScrap', (req) => ({
      id: req.params.id,
      weightMg: req.body?.weightMg,
      stageId: req.body?.stageId,
      machineId: req.body?.machineId,
      occurredAt: req.body?.occurredAt,
    })),
  );

  app.delete(
    '/api/work-orders/:id/scrap/:scrapId',
    requirePermission('orders.update'),
    send('work_orders.takeBackScrap', (req) => ({ id: req.params.id, scrapId: req.params.scrapId })),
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

/// Before the sign-in check (doc 22 S4): a phone reads the open alerts with
/// its own key, sent as X-Alerts-Key, while its app is closed.
function registerWorkOrdersRoutesBeforeLogin(app, { desk }) {
  app.get('/api/work-orders/alerts/feed', async (req, res) => {
    res.setHeader('Cache-Control', 'no-store');
    try {
      const out = await desk
        .as('work_orders')
        .ask('work_orders.alerts.feed', { key: String(req.headers['x-alerts-key'] || '') });
      res.json({ success: true, alerts: out.alerts });
    } catch (error) {
      // A module asking itself is told a refusal as a thrown error.
      if (error.statusCode === 401) {
        res.status(401).json({
          success: false,
          code: error.code || 'alerts_key_invalid',
          error: 'This phone is no longer set up for alerts. Sign in again.',
        });
        return;
      }
      res.status(500).json({ success: false, error: error.message });
    }
  });
}

module.exports = { registerWorkOrdersRoutes, registerWorkOrdersRoutesBeforeLogin };
