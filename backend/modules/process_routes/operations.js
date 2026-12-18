'use strict';

const F = require('../../kernel/fields');

// ---------------------------------------------------------------------------
// Process routing module — what it offers at the kernel desk.
//
// This file is the module at FUNCTION level: everything it can do, callable
// by name from its own HTTP routes or by another module, with no request
// object in sight. Whatever a route handler used to do that any other caller
// also needs — checking the part exists, defaulting the status, trimming the
// note — lives here, so two callers cannot disagree.
//
// Input contracts are deliberately loose where the service already reads what
// it is given (a step list in three spellings, a stage id as text): the
// service's own refusals are more specific than a type error, and tightening
// here would change answers the app already depends on.
// ---------------------------------------------------------------------------

module.exports = function processRouteOperations({ service }) {
  /// The part must exist before it can be routed. Checked explicitly so the
  /// answer is about the part rather than a foreign-key error about a table
  /// the caller has never heard of.
  async function withPart(input, then) {
    const id = Number(input.partId);
    if (!Number.isInteger(id) || id <= 0) {
      return { ok: false, status: 400, error: 'Invalid part id.' };
    }
    if (!(await service.partExists(id))) {
      return { ok: false, status: 404, error: 'That part no longer exists.' };
    }
    return then(id);
  }

  /// A signed-in caller is the author; a module or the system names one, or
  /// leaves it empty.
  function authorOf(input, ctx) {
    if (ctx.actor?.kind === 'user') return ctx.actor.user?.id || null;
    const id = Number(input.userId);
    return Number.isInteger(id) && id > 0 ? id : null;
  }

  /// What a saved route is called in Track, and the part's routes as they now
  /// stand — both callers of a save want them, so they travel with the result.
  async function withRoutes(partId, result) {
    if (!result.ok) return result;
    return {
      ...result,
      routes: await service.routesFor(partId),
      pipelineName: await service.pipelineNameFor(partId),
    };
  }

  const pipelineShape = F.obj({
    id: F.int,
    name: F.text,
    isDefault: F.flag,
    stages: F.list(
      F.obj({
        seq: F.int,
        stageId: F.int,
        code: F.text,
        name: F.text,
        // What it is done with: a machine, a bench or anything else.
        uses: F.list(F.obj({ kind: F.text, id: { ...F.int, nullable: true }, name: F.text, gone: F.flag })),
      }),
    ),
  });
  // Stages by name, in order.
  // A stage is its name, or { name, uses: [{ kind, id, name }] }.
  const pipelineFields = { name: F.text, stages: F.list(), isDefault: F.flag };

  const partId = F.id;
  // Steps are a list of stage ids or of objects with stageId (or stage_id),
  // seq, notes, machineId and dieId. The validator takes both and answers a
  // malformed list with its own code, route_steps_malformed, so the contract
  // says nothing here that would speak before it.
  const steps = { type: 'any' };
  const note = F.text;
  const userId = F.int;

  return {
    'process_routes.stages.list': {
      permission: 'items.read',
      summary: 'The factory’s stage master, in order.',
      input: { fields: { includeInactive: { type: 'boolean' } } },
      run: async (input) => ({
        ok: true,
        stages: await service.listStages({
          includeInactive: input.includeInactive === true || input.includeInactive === 'true',
        }),
      }),
    },

    'process_routes.stages.create': {
      permission: 'items.create',
      summary: 'Add a stage by name. A name already in the master answers with that stage.',
      input: { fields: { name: F.text } },
      run: (input) => service.createStage({ name: input.name }),
    },

    'process_routes.stages.retire': {
      permission: 'items.delete',
      summary: 'Retire a stage no draft or active route stands on.',
      input: { fields: { id: F.id } },
      run: (input) => service.retireStage(input.id),
    },

    'process_routes.pipelines.list': {
      permission: 'items.read',
      summary: 'The pipelines an order can go through, the default first. The standard one is made if there is none.',
      input: { fields: {} },
      output: F.obj({ pipelines: F.list(pipelineShape) }),
      run: async () => ({ ok: true, pipelines: await service.pipelines.list() }),
    },

    'process_routes.pipelines.create': {
      permission: 'items.create',
      summary: 'Make a pipeline from stage names, in order. A name the stage master lacks is added to it.',
      input: { fields: pipelineFields },
      output: F.obj({ pipeline: pipelineShape, created: F.flag }),
      run: (input, ctx) => service.pipelines.save(null, input, { userId: authorOf(input, ctx) }),
    },

    'process_routes.pipelines.update': {
      permission: 'items.update',
      summary: 'Rename a pipeline or change its stages. Orders already running keep the stages they were given.',
      input: { fields: { id: F.id, ...pipelineFields } },
      // `before`: how it stood, for Track.
      output: F.obj({ pipeline: pipelineShape, created: F.flag, before: pipelineShape }),
      run: (input, ctx) =>
        service.pipelines.save(Number(input.id), input, { userId: authorOf(input, ctx) }),
    },

    'process_routes.pipelines.makeDefault': {
      permission: 'items.update',
      summary: 'Make a pipeline the one new orders use. The one that was the default stops being it.',
      input: { fields: { id: F.id } },
      // `before`: how it stood, for Track.
      output: F.obj({ pipeline: pipelineShape, before: pipelineShape }),
      run: (input) => service.pipelines.makeDefault(Number(input.id)),
    },

    'process_routes.pipelines.retire': {
      permission: 'items.delete',
      summary: 'Take a pipeline off the list. The default one is refused.',
      input: { fields: { id: F.id } },
      output: F.obj({ pipeline: pipelineShape }),
      run: (input) => service.pipelines.retire(Number(input.id)),
    },

    'process_routes.pipelines.forOrder': {
      internal: true,
      summary: 'The pipeline an order asked for, or the default when it asked for none; null for one that is gone.',
      input: { fields: { pipelineId: F.int } },
      output: F.obj({ pipeline: { ...pipelineShape, nullable: true } }),
      run: async (input) => ({ ok: true, pipeline: await service.pipelines.forOrder(Number(input.pipelineId) || null) }),
    },

    'process_routes.routes.list': {
      permission: 'items.read',
      summary: 'Every version of a part’s route, active first.',
      input: { fields: { partId } },
      run: (input) =>
        withPart(input, async (id) => ({ ok: true, routes: await service.routesFor(id) })),
    },

    'process_routes.network': {
      permission: 'items.read',
      summary: 'The stage master and every part’s standing route, for a map of the floor.',
      input: { fields: {} },
      run: async () => ({
        ok: true,
        stages: await service.listStages(),
        routes: await service.standingRoutes(),
      }),
    },

    'process_routes.routes.save': {
      permission: 'items.update',
      summary: 'Save a part’s route as a draft or as the active one.',
      input: { fields: { partId, steps, status: F.text, note, userId } },
      run: (input, ctx) =>
        withPart(input, async (id) =>
          withRoutes(
            id,
            await service.saveRoute(id, input.steps, {
              status: String(input.status || 'active'),
              note: String(input.note || '').trim(),
              userId: authorOf(input, ctx),
            }),
          ),
        ),
    },

    'process_routes.routes.version': {
      permission: 'items.update',
      summary: 'Declare a new version of the active route; the old one is retired.',
      input: { fields: { partId, steps, note, userId } },
      run: (input, ctx) =>
        withPart(input, async (id) =>
          withRoutes(
            id,
            await service.declareVersion(id, input.steps, {
              note: String(input.note || '').trim(),
              userId: authorOf(input, ctx),
            }),
          ),
        ),
    },
  };
};
