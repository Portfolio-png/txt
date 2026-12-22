'use strict';

// ---------------------------------------------------------------------------
// Process routing module — HTTP.
//
//   GET  /api/process-stages                   the factory's stage master
//   POST /api/process-stages                   add a stage — a name is all it takes
//   DELETE /api/process-stages/:id             retire one no route stands on
//   GET  /api/process-stages/network           the stages and every part's standing route
//   GET  /api/process-stages/pipelines         the pipelines an order can go through
//   POST /api/process-stages/pipelines         make one from stage names
//   PUT  /api/process-stages/pipelines/:id     rename it, change its stages, make it the default
//   PUT  /api/process-stages/pipelines/:id/default   make it the one new orders use, nothing else
//   DELETE /api/process-stages/pipelines/:id   take it off the list
//   PUT  /api/process-stages/pipelines/:id/name      rename it, nothing else
//   POST /api/process-stages/pipelines/drawn         make one to be drawn (doc 21)
//   GET  /api/process-stages/pipelines/:id/graph     a version as a graph (?version=draft|published|N)
//   GET  /api/process-stages/pipelines/:id/versions  every version, newest first
//   POST /api/process-stages/pipelines/:id/draft     the draft to change (made from the published one)
//   PUT  /api/process-stages/pipelines/:id/draft     replace the draft's nodes and lines
//   DELETE /api/process-stages/pipelines/:id/draft   throw the draft away
//   POST /api/process-stages/pipelines/:id/publish   publish the draft, every rule checked
//   GET  /api/items/:id/routes                 every version, active first
//   POST /api/items/:id/routes                 save a route (draft or active)
//   POST /api/items/:id/routes/versions        declare a new version
//
// PATHS. The doc calls the owner a "part"; this schema calls it an item and
// every existing endpoint is /api/items. `/api/parts/...` would have been both
// a second name for one thing AND an ungated one: moduleOpForRequest maps the
// FIRST path segment to a module, and an unmapped segment returns null, which
// means no per-module CRUD check at all (the hole pattern that let payroll
// reads through). Nesting under /api/items inherits items.read / items.create
// and, because recordIdForRequest reads the segment after the module, the
// per-record grants as well. `process-stages` is a new segment, so it is
// declared in that map — one line, in the ['items', 'groups'] list.
//
// Every save goes through one endpoint and one validator, whichever screen sent
// it: the Classic dropdown view and the List drag view both POST the same
// ordered list of stage ids.
// ---------------------------------------------------------------------------

module.exports = function registerProcessRoutesModule(ctx) {
  const { app, desk, requirePermission, trackCreate, trackUpdate, trackDelete } = ctx;

  // The module's work is its operations (./operations.js), asked for at the
  // kernel desk. A handler here only translates: request in, result out, and
  // the Track entry, which needs the request for its actor and sitting.
  const ask = (req, name, input) => desk.call(name, input, { actor: desk.actorFromRequest(req) });

  /// A refusal as the app has always received it: the error, its code, and
  /// whatever the operation attached so the caller has somewhere to go (the
  /// stage that already has the name, the route to version, the use count).
  function refuse(res, result) {
    const { ok, status, ...detail } = result;
    res.status(status || 400).json({ success: false, ...detail });
  }

  app.get('/api/process-stages', requirePermission('items.read'), async (req, res) => {
    try {
      const result = await ask(req, 'process_routes.stages.list', {
        includeInactive: String(req.query.includeInactive || '') === 'true',
      });
      if (!result.ok) return refuse(res, result);
      res.json({ success: true, stages: result.stages });
    } catch (error) {
      console.error('[Routes] stage master failed:', error);
      res.status(500).json({ success: false, error: 'Could not read the stage master.' });
    }
  });

  // The floor as a network: stations are the stages, lines are the parts'
  // routes. Under process-stages because that segment is already gated as
  // items (see PATHS above); a new first segment would be an ungated one.
  app.get('/api/process-stages/network', requirePermission('items.read'), async (req, res) => {
    try {
      const result = await ask(req, 'process_routes.network', {});
      if (!result.ok) return refuse(res, result);
      res.json({ success: true, stages: result.stages, routes: result.routes });
    } catch (error) {
      console.error('[Routes] network read failed:', error);
      res.status(500).json({ success: false, error: 'Could not read the factory network.' });
    }
  });

  // The pipelines of stages an order is given. Under process-stages for the
  // same reason as the network.
  const pipelineRoute = (name, read, { status = 200, track } = {}) => async (req, res) => {
    try {
      const result = await ask(req, name, read(req));
      if (!result.ok) return refuse(res, result);
      const { ok, before, ...body } = result;
      if (track) track(body.pipeline, req, before);
      res.status(status).json({ success: true, ...body });
    } catch (error) {
      console.error(`[Routes] ${name} failed:`, error);
      res.status(500).json({ success: false, error: 'Could not reach the pipelines.' });
    }
  };
  const pipelineBody = (req) => ({
    name: req.body?.name,
    stages: req.body?.stages,
    isDefault: req.body?.isDefault,
  });
  // What Track shows of a pipeline: its name and its stages in words, each
  // with what it is done with: "Turning (VMC 1, Deburr bench) > Milling".
  const tracked = (pipeline) => ({
    id: pipeline.id,
    name: pipeline.name,
    stages: pipeline.stages
      .map((stage) =>
        stage.uses?.length ? `${stage.name} (${stage.uses.map((use) => use.name).join(', ')})` : stage.name,
      )
      .join(' > '),
    isDefault: pipeline.isDefault,
    version: pipeline.version ?? null,
  });

  app.get(
    '/api/process-stages/pipelines',
    requirePermission('items.read'),
    pipelineRoute('process_routes.pipelines.list', () => ({})),
  );
  app.post(
    '/api/process-stages/pipelines',
    requirePermission('items.create'),
    pipelineRoute('process_routes.pipelines.create', pipelineBody, {
      status: 201,
      track: (pipeline, req) => trackCreate('stage_pipelines', pipeline.id, tracked(pipeline), req),
    }),
  );
  app.put(
    '/api/process-stages/pipelines/:id',
    requirePermission('items.update'),
    pipelineRoute(
      'process_routes.pipelines.update',
      (req) => ({ id: req.params.id, ...pipelineBody(req) }),
      {
        track: (pipeline, req, before) =>
          trackUpdate('stage_pipelines', pipeline.id, tracked(before), tracked(pipeline), req),
      },
    ),
  );
  app.put(
    '/api/process-stages/pipelines/:id/default',
    requirePermission('items.update'),
    pipelineRoute('process_routes.pipelines.makeDefault', (req) => ({ id: req.params.id }), {
      track: (pipeline, req, before) =>
        trackUpdate('stage_pipelines', pipeline.id, tracked(before), tracked(pipeline), req),
    }),
  );
  app.delete(
    '/api/process-stages/pipelines/:id',
    requirePermission('items.delete'),
    pipelineRoute('process_routes.pipelines.retire', (req) => ({ id: req.params.id }), {
      track: (pipeline, req) => trackDelete('stage_pipelines', pipeline.id, tracked(pipeline), req),
    }),
  );

  // A pipeline drawn as a graph (doc 21): versions, drafts and publishing.
  const updated = (pipeline, req, before) =>
    trackUpdate('stage_pipelines', pipeline.id, tracked(before), tracked(pipeline), req);
  const drawnBody = (req) => ({
    id: req.params.id,
    nodes: req.body?.nodes,
    lines: req.body?.lines,
    expectedRevision: req.body?.expectedRevision,
  });
  app.post(
    '/api/process-stages/pipelines/drawn',
    requirePermission('items.create'),
    pipelineRoute(
      'process_routes.pipelines.createDrawn',
      (req) => ({ name: req.body?.name, nodes: req.body?.nodes, lines: req.body?.lines }),
      {
        status: 201,
        track: (pipeline, req) => trackCreate('stage_pipelines', pipeline.id, tracked(pipeline), req),
      },
    ),
  );
  app.put(
    '/api/process-stages/pipelines/:id/name',
    requirePermission('items.update'),
    pipelineRoute('process_routes.pipelines.rename', (req) => ({ id: req.params.id, name: req.body?.name }), {
      track: updated,
    }),
  );
  app.get(
    '/api/process-stages/pipelines/:id/graph',
    requirePermission('items.read'),
    pipelineRoute('process_routes.pipelines.graph', (req) => ({
      id: req.params.id,
      version: req.query.version ? String(req.query.version) : undefined,
    })),
  );
  app.get(
    '/api/process-stages/pipelines/:id/versions',
    requirePermission('items.read'),
    pipelineRoute('process_routes.pipelines.versions', (req) => ({ id: req.params.id })),
  );
  app.post(
    '/api/process-stages/pipelines/:id/draft',
    requirePermission('items.update'),
    pipelineRoute('process_routes.pipelines.startDraft', (req) => ({ id: req.params.id })),
  );
  app.put(
    '/api/process-stages/pipelines/:id/draft',
    requirePermission('items.update'),
    pipelineRoute('process_routes.pipelines.saveDraft', drawnBody),
  );
  app.delete(
    '/api/process-stages/pipelines/:id/draft',
    requirePermission('items.update'),
    pipelineRoute('process_routes.pipelines.discardDraft', (req) => ({ id: req.params.id })),
  );
  app.post(
    '/api/process-stages/pipelines/:id/publish',
    requirePermission('items.update'),
    pipelineRoute(
      'process_routes.pipelines.publish',
      (req) => ({ id: req.params.id, expectedRevision: req.body?.expectedRevision }),
      { track: updated },
    ),
  );

  app.post('/api/process-stages', requirePermission('items.create'), async (req, res) => {
    try {
      const result = await ask(req, 'process_routes.stages.create', { name: req.body?.name });
      // The 409 carries the stage that already has this name, so the caller
      // can simply use it.
      if (!result.ok) return refuse(res, result);
      if (trackCreate) trackCreate('process_stages', result.stage.id, result.stage, req);
      res.status(201).json({ success: true, stage: result.stage });
    } catch (error) {
      console.error('[Routes] stage create failed:', error);
      res.status(500).json({ success: false, error: 'Could not add the stage.' });
    }
  });

  app.delete('/api/process-stages/:id', requirePermission('items.delete'), async (req, res) => {
    try {
      const result = await ask(req, 'process_routes.stages.retire', { id: req.params.id });
      if (!result.ok) return refuse(res, result);
      if (trackUpdate) {
        trackUpdate('process_stages', result.stage.id, { ...result.stage, active: 1 }, result.stage, req);
      }
      res.json({ success: true, stage: result.stage });
    } catch (error) {
      console.error('[Routes] stage delete failed:', error);
      res.status(500).json({ success: false, error: 'Could not delete the stage.' });
    }
  });

  app.get('/api/items/:id/routes', requirePermission('items.read'), async (req, res) => {
    try {
      const result = await ask(req, 'process_routes.routes.list', { partId: req.params.id });
      if (!result.ok) return refuse(res, result);
      res.json({ success: true, routes: result.routes });
    } catch (error) {
      console.error('[Routes] read failed:', error);
      res.status(500).json({ success: false, error: 'Could not read this part’s routes.' });
    }
  });

  app.post('/api/items/:id/routes', requirePermission('items.update'), async (req, res) => {
    try {
      const partId = Number(req.params.id);
      const result = await ask(req, 'process_routes.routes.save', {
        partId: req.params.id,
        steps: req.body?.steps,
        status: req.body?.status,
        note: req.body?.note,
      });
      if (!result.ok) return refuse(res, result);
      // A route is a part attribute with its own lifecycle, so it is logged
      // against the PART — that is the record somebody opens the Track tab on.
      // `route_created` / `route_versioned` in the doc's metric map are entity
      // lifecycle, which entity_activity_log already carries (and with them a
      // sitting, free, via logEntityActivity). The floor transitions
      // stage_entered / stage_exited belong to Stage tracking and are not this.
      const { pipelineName, ...saved } = result;
      const label = { name: `${pipelineName} v${saved.version}` };
      if (saved.created) trackCreate('items', partId, label, req);
      else trackUpdate('items', partId, { name: 'route' }, label, req);
      res.json({ success: true, ...saved });
    } catch (error) {
      console.error('[Routes] save failed:', error);
      res.status(500).json({ success: false, error: 'Could not save the route.' });
    }
  });

  app.post('/api/items/:id/routes/versions', requirePermission('items.update'), async (req, res) => {
    try {
      const partId = Number(req.params.id);
      const result = await ask(req, 'process_routes.routes.version', {
        partId: req.params.id,
        steps: req.body?.steps,
        note: req.body?.note,
      });
      if (!result.ok) return refuse(res, result);
      const { pipelineName, ...saved } = result;
      trackUpdate(
        'items',
        partId,
        { name: `${pipelineName} v${saved.previousVersion}` },
        { name: `${pipelineName} v${saved.version}` },
        req,
      );
      res.json({ success: true, ...saved });
    } catch (error) {
      console.error('[Routes] version failed:', error);
      res.status(500).json({ success: false, error: 'Could not declare a new version.' });
    }
  });
};
