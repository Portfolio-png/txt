'use strict';

// ---------------------------------------------------------------------------
// Desk contract for the Work Orders module (Doc 19 Milestone 3).
// ---------------------------------------------------------------------------

const F = require('../../kernel/fields');
const { refusing } = require('../../kernel/desk-kit');
const { createWorkOrdersService } = require('./service');

const workOrderStepShape = F.obj({
  id: F.int,
  woNo: F.text,
  orderItemId: F.int,
  orderNo: F.text,
  quoteId: F.int,
  quoteLineId: F.int,
  itemId: F.int,
  itemName: F.text,
  cadFileKey: F.text,
  cadFileName: F.text,
  clientId: F.int,
  clientName: F.text,
  machineId: F.int,
  machineName: F.text,
  machines: F.list(F.obj({
    machineId: F.int,
    machineName: F.text,
    quantity: F.int,
    completedQty: F.int,
    scrapQty: F.int,
    status: F.text,
    startedAt: F.text,
    completedAt: F.text,
    nodeKey: F.text,
    pass: F.int,
  })),
  pipelineId: F.int,
  pipelineName: F.text,
  // Where the pieces are on a pipeline that splits or decides on the floor
  // (doc 21 P4): pieces per node, scrapped per node, the latest moves.
  lots: {
    ...F.obj({
      entered: F.int,
      places: F.list(F.obj({ nodeKey: F.text, pass: F.int, pieces: F.int, onMachines: F.int })),
      scrapped: F.list(F.obj({ nodeKey: F.text, pass: F.int, pieces: F.int })),
      visits: F.list(F.obj({ nodeKey: F.text, pass: F.int, came: F.int, left: F.int, scrapped: F.int, waiting: F.int })),
      finished: F.list(F.obj({ nodeKey: F.text, pass: F.int, pieces: F.int, occurredAt: F.text, by: F.text })),
      moves: F.list(F.obj({
        id: F.int,
        kind: F.text,
        from: { ...F.text, nullable: true },
        to: { ...F.text, nullable: true },
        fromPass: F.int,
        toPass: F.int,
        pieces: F.int,
        standing: F.int,
        machineId: { ...F.int, nullable: true },
        actionId: F.int,
        cancelsId: { ...F.int, nullable: true },
        occurredAt: F.text,
      })),
    }),
    nullable: true,
  },
  stages: F.list(F.obj({
    seq: F.int,
    stageId: F.int,
    code: F.text,
    name: F.text,
    status: F.text,
    startedAt: F.text,
    completedAt: F.text,
    machineId: F.int,
    machineName: F.text,
    benchId: F.int,
    benchName: F.text,
  })),
  // Weights are whole milligrams.
  scrap: F.list(F.obj({
    id: F.int,
    stageId: F.int,
    stageName: F.text,
    machineId: F.int,
    machineName: F.text,
    weightMg: F.int,
    occurredAt: F.text,
  })),
  stepSeq: F.int,
  stageName: F.text,
  status: F.text,
  targetQty: F.int,
  completedQty: F.int,
  scrapQty: F.int,
  dispatchedQty: F.int,
  priority: F.int,
  challanId: F.int,
  challanNo: F.text,
  notes: F.text,
  programFileKey: F.text,
  programFileName: F.text,
  poNumber: F.text,
  poDate: F.text,
  createdAt: F.text,
  updatedAt: F.text,
});

const fileSectionShape = F.obj({ id: F.int, name: F.text });
const benchShape = F.obj({ id: F.int, name: F.text });

function workOrdersOperations({ get, all, run, desk }) {
  const service = createWorkOrdersService({ get, all, run, desk });

  return {
    'work_orders.list': {
      permission: 'orders.read',
      summary: 'List CNC work orders for the shop machine queue.',
      input: {
        fields: {
          status: F.text,
          machineId: F.int,
          orderNo: F.text,
          search: F.text,
        },
      },
      output: F.obj({ workOrders: F.list(workOrderStepShape) }),
      run: async (input) => ({
        ok: true,
        workOrders: await service.listWorkOrders(input),
      }),
    },

    'work_orders.get': {
      permission: 'orders.read',
      summary: 'Fetch one CNC work order with its progress log.',
      input: { fields: { id: F.id } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: async (input) => {
        const workOrder = await service.getWorkOrder(input.id);
        if (!workOrder) return { ok: false, status: 404, error: 'Work order not found.' };
        return { ok: true, workOrder };
      },
    },

    'work_orders.create': {
      permission: 'orders.create',
      summary: 'Queue a CNC work order step for an order item.',
      input: { fields: { data: F.none } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => {
          const workOrder = await service.createWorkOrder(input.data || {}, {
            actorUserId: ctx?.actor?.user?.id,
          });
          return { ok: true, status: 201, workOrder };
        }),
    },

    'work_orders.createFromOrder': {
      permission: 'orders.create',
      summary: 'Create queued work order steps from an order item and its CNC route.',
      input: { fields: { orderItemId: F.id, quoteId: F.int, quoteLineId: F.int } },
      output: F.obj({ workOrders: F.list(workOrderStepShape) }),
      run: (input, ctx) =>
        refusing(async () => {
          const workOrders = await service.createFromOrder(input, {
            actorUserId: ctx?.actor?.user?.id,
          });
          return { ok: true, status: 201, workOrders };
        }),
    },

    'work_orders.intake': {
      permission: 'orders.create',
      summary: 'Take in an order straight from a customer\'s files: for each part its record, order line and job.',
      input: { fields: { data: F.none } },
      output: F.obj({ workOrder: workOrderStepShape, workOrders: F.list(workOrderStepShape) }),
      run: (input, ctx) =>
        refusing(async () => {
          const workOrders = await service.intakeOrder(input.data || {}, {
            actorUserId: ctx?.actor?.user?.id,
          });
          // workOrder: the first part's, as the one-part form of this call answered.
          return { ok: true, status: 201, workOrder: workOrders[0], workOrders };
        }),
    },

    'work_orders.fileSections.list': {
      permission: 'orders.read',
      summary: 'The sections an order\'s files are kept in.',
      input: { fields: {} },
      output: F.obj({ sections: F.list(fileSectionShape) }),
      run: async () => ({ ok: true, sections: await service.orderFiles.listSections() }),
    },

    'work_orders.fileSections.create': {
      permission: 'orders.create',
      summary: 'Add a section for orders\' files. Names are unique, ignoring case.',
      input: { fields: { name: F.text } },
      output: F.obj({ section: fileSectionShape }),
      run: (input) =>
        refusing(async () => ({ ok: true, section: await service.orderFiles.createSection(input.name) })),
    },

    'work_orders.fileSections.rename': {
      permission: 'orders.create',
      summary: 'Rename a section, for every order with files in it.',
      input: { fields: { id: F.id, name: F.text } },
      output: F.obj({ section: fileSectionShape }),
      run: (input) =>
        refusing(async () => ({ ok: true, section: await service.orderFiles.renameSection(input.id, input.name) })),
    },

    'work_orders.fileSections.delete': {
      permission: 'orders.create',
      summary: 'Delete a section. Orders with files in it keep them, under its name.',
      input: { fields: { id: F.id } },
      output: F.obj({ section: fileSectionShape }),
      run: (input) =>
        refusing(async () => ({ ok: true, section: await service.orderFiles.deleteSection(input.id) })),
    },

    'work_orders.files.list': {
      permission: 'orders.read',
      summary: 'The customer\'s files on an order, by section.',
      input: { fields: { orderNo: F.text } },
      output: F.obj({
        files: F.list(F.obj({
          id: F.int,
          sectionId: F.int,
          sectionName: F.text,
          fileKey: F.text,
          fileName: F.text,
          sizeBytes: F.int,
          createdAt: F.text,
        })),
      }),
      run: async (input) => ({ ok: true, files: await service.orderFiles.filesOf(input.orderNo) }),
    },

    'work_orders.files.add': {
      permission: 'orders.update',
      summary: 'Add more of the customer\'s files to an order already taken, into its folders.',
      input: {
        fields: {
          orderNo: F.text,
          files: F.list(F.obj({ sectionId: F.int, fileKey: F.text, fileName: F.text, sizeBytes: F.int })),
        },
      },
      output: F.obj({
        files: F.list(F.obj({
          id: F.int,
          sectionId: F.int,
          sectionName: F.text,
          fileKey: F.text,
          fileName: F.text,
          sizeBytes: F.int,
          createdAt: F.text,
        })),
      }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          files: await service.orderFiles.addTo(input.orderNo, input.files, { actorUserId: ctx?.actor?.user?.id }),
        })),
    },

    'work_orders.files.rename': {
      permission: 'orders.update',
      summary: 'Rename a file of an order. It keeps its extension.',
      input: { fields: { id: F.id, name: F.text } },
      output: F.obj({ orderFile: F.obj({ id: F.int, fileName: F.text }) }),
      run: (input) =>
        refusing(async () => ({ ok: true, orderFile: await service.orderFiles.renameFile(input.id, input.name) })),
    },

    'work_orders.benches.list': {
      permission: 'orders.read',
      summary: 'The benches a stage can be done at.',
      input: { fields: {} },
      output: F.obj({ benches: F.list(benchShape) }),
      run: async () => ({ ok: true, benches: await service.benches.list() }),
    },

    'work_orders.benches.create': {
      permission: 'orders.create',
      summary: 'Add a bench. Names are unique, ignoring case.',
      input: { fields: { name: F.text } },
      output: F.obj({ bench: benchShape }),
      run: (input) => refusing(async () => ({ ok: true, bench: await service.benches.create(input.name) })),
    },

    'work_orders.benches.delete': {
      permission: 'orders.create',
      summary: 'Delete a bench. Jobs already at it keep its name.',
      input: { fields: { id: F.id } },
      output: F.obj({ bench: benchShape }),
      run: (input) => refusing(async () => ({ ok: true, bench: await service.benches.remove(input.id) })),
    },

    'work_orders.files.forget': {
      internal: true,
      joinsCallerTransaction: true,
      summary: 'The last line of an order was deleted: its files go with it.',
      input: { fields: { orderNo: F.text } },
      output: F.obj({}),
      run: async (input) => {
        await service.orderFiles.forget(input.orderNo);
        return { ok: true };
      },
    },

    'work_orders.updateDetails': {
      permission: 'orders.update',
      summary: 'Attach or replace the CNC program or the part\'s 3D file, or correct the PO, on a work order.',
      input: { fields: { id: F.id, data: F.none } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => {
          const workOrder = await service.updateDetails(input.id, input.data || {}, {
            actorUserId: ctx?.actor?.user?.id,
          });
          return { ok: true, workOrder };
        }),
    },

    'work_orders.setMachinePieces': {
      permission: 'orders.update',
      summary: 'Set how many pieces of a job a machine holds (at a stage, for a job divided on the floor); 0 takes back what it has not made.',
      input: { fields: { id: F.id, machineId: F.id, quantity: F.int, nodeKey: F.text, pass: F.int } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => {
          const workOrder = await service.setMachinePieces(
            input.id,
            { machineId: input.machineId, quantity: input.quantity, nodeKey: input.nodeKey, pass: input.pass },
            { actorUserId: ctx?.actor?.user?.id },
          );
          return { ok: true, workOrder };
        }),
    },

    'work_orders.moveToStage': {
      permission: 'orders.update',
      summary: 'Put a job at a stage of its pipeline, by number; one past the last finishes it.',
      input: { fields: { id: F.id, seq: F.int } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          workOrder: await service.moveToStage(input.id, { seq: input.seq }, { actorUserId: ctx?.actor?.user?.id }),
        })),
    },

    'work_orders.setPipeline': {
      permission: 'orders.update',
      summary: 'Give a job a pipeline, or another one while it is still at the first stage.',
      input: { fields: { id: F.id, pipelineId: F.int } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          workOrder: await service.setPipeline(
            input.id,
            { pipelineId: input.pipelineId },
            { actorUserId: ctx?.actor?.user?.id },
          ),
        })),
    },

    'work_orders.skipStages': {
      permission: 'orders.update',
      summary: 'Say which stages of its pipeline a job does without, by stage id; the others it goes through.',
      input: { fields: { id: F.id, stageIds: F.list(F.int) } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          workOrder: await service.skipStages(
            input.id,
            { stageIds: input.stageIds },
            { actorUserId: ctx?.actor?.user?.id },
          ),
        })),
    },

    'work_orders.pipelines.start': {
      internal: true,
      summary: 'A draft order line was taken on: its jobs start their pipelines.',
      input: { fields: { orderItemId: F.id, actorUserId: F.int } },
      output: F.obj({ started: F.int }),
      run: async (input) => ({
        ok: true,
        started: await service.startPipelines(Number(input.orderItemId), { actorUserId: input.actorUserId }),
      }),
    },

    'work_orders.saveAsItem': {
      permission: 'items.create',
      summary: 'Save the part an order was made for as an item in the Items master.',
      input: { fields: { id: F.id, name: F.text } },
      output: F.obj({ workOrder: workOrderStepShape, itemId: F.int, itemName: F.text, alreadySaved: F.flag }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          ...(await service.saveAsItem(input.id, { name: input.name }, { actorUserId: ctx?.actor?.user?.id })),
        })),
    },

    'work_orders.assignMachine': {
      permission: 'orders.update',
      summary: 'Put every piece not made yet on one machine, or take them all back.',
      input: { fields: { id: F.id, machineId: F.int, machineName: F.text } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => {
          const workOrder = await service.assignMachine(
            input.id,
            { machineId: input.machineId, machineName: input.machineName },
            { actorUserId: ctx?.actor?.user?.id },
          );
          return { ok: true, workOrder };
        }),
    },

    'work_orders.progress': {
      permission: 'orders.update',
      summary: 'Record completed/scrap piece counts or status change on a work order.',
      input: {
        fields: {
          id: F.id,
          completedDelta: F.int,
          scrapDelta: F.int,
          completedQty: F.int,
          scrapQty: F.int,
          status: F.text,
          note: F.text,
          machineId: F.int,
          nodeKey: F.text,
          pass: F.int,
        },
      },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => {
          const workOrder = await service.recordProgress(input.id, input, {
            actorUserId: ctx?.actor?.user?.id,
          });
          return { ok: true, workOrder };
        }),
    },

    'work_orders.lots.finish': {
      permission: 'orders.update',
      summary: 'Pieces done at a stage of a job divided on the floor move on to the next node.',
      input: { fields: { id: F.id, nodeKey: F.key, pass: F.int, pieces: F.int, machineId: F.int, occurredAt: F.text } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          workOrder: await service.finishPieces(input.id, input, { actorUserId: ctx?.actor?.user?.id }),
        })),
    },

    'work_orders.lots.report': {
      permission: 'orders.update',
      summary: 'A report on a stage of a job divided on the floor: still working or done, pieces, weight in milligrams, a note and photos (photoKeys, in order; photoKey alone still works). Done moves those pieces on.',
      input: {
        fields: {
          id: F.id, nodeKey: F.key, pass: F.int, state: F.text, pieces: F.int, weightMg: F.int,
          note: F.text, photoKey: F.text, photoKeys: F.list(F.text), source: F.text, requestKey: F.text,
          occurredAt: F.text,
        },
      },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          workOrder: await service.reportNode(input.id, input, { actorUserId: ctx?.actor?.user?.id }),
        })),
    },

    'work_orders.notes.add': {
      permission: 'orders.update',
      summary: "The owner's note on a stage of an order: text only, never pieces or weight. Shown in What happened and on the manager's phone.",
      input: { fields: { id: F.id, nodeKey: F.key, pass: F.int, text: F.text, requestKey: F.text, occurredAt: F.text } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          workOrder: await service.noteNode(input.id, input, { actorUserId: ctx?.actor?.user?.id }),
        })),
    },

    'work_orders.week': {
      permission: 'orders.read',
      summary: "The owner's week: where orders waited longest by stage, time-ups by stage and machine, and what got done since Monday.",
      input: { fields: {} },
      output: F.obj({
        weekStart: F.text,
        waits: F.list(F.obj({ name: F.text, averageS: F.int, pieces: F.int, ordersNow: F.int })),
        timeUps: F.list(F.obj({ stepName: F.text, machineNames: F.text, times: F.int })),
        done: F.obj({ orders: F.int, nodes: F.int, notes: F.int }),
        latest: F.list(F.obj({
          id: F.int,
          workOrderId: F.int,
          orderNo: F.text,
          itemName: F.text,
          eventType: F.text,
          note: F.text,
          payload: F.none,
          actorName: F.text,
          createdAt: F.text,
        })),
      }),
      run: () => refusing(async () => ({ ok: true, ...(await service.weekSummary()) })),
    },

    'work_orders.lots.take': {
      permission: 'orders.update',
      summary: 'The manager takes pieces waiting before a stage of a job divided on the floor; what he does not take keeps waiting.',
      input: { fields: { id: F.id, nodeKey: F.key, pass: F.int, pieces: F.int, requestKey: F.text, occurredAt: F.text } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          workOrder: await service.takePieces(input.id, input, { actorUserId: ctx?.actor?.user?.id }),
        })),
    },

    'work_orders.lots.scrap': {
      permission: 'orders.update',
      summary: 'Pieces that came out bad leave a job divided on the floor at the node they are at.',
      input: { fields: { id: F.id, nodeKey: F.key, pass: F.int, pieces: F.int, machineId: F.int, occurredAt: F.text } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          workOrder: await service.scrapPieces(input.id, input, { actorUserId: ctx?.actor?.user?.id }),
        })),
    },

    'work_orders.lots.divide': {
      permission: 'orders.update',
      summary: 'Every piece waiting at a split or a floor decision goes down its ways; the amounts must add up to them.',
      input: { fields: { id: F.id, nodeKey: F.key, pass: F.int, ways: F.list(F.int), occurredAt: F.text } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          workOrder: await service.dividePieces(input.id, input, { actorUserId: ctx?.actor?.user?.id }),
        })),
    },

    'work_orders.lots.takeBack': {
      permission: 'orders.update',
      summary: 'Take back one move (a finish, a scrap, every way of a split) made by mistake; both are kept.',
      input: { fields: { id: F.id, moveId: F.id } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          workOrder: await service.takeBackMove(input.id, input.moveId, { actorUserId: ctx?.actor?.user?.id }),
        })),
    },

    'work_orders.pipelineTracking': {
      permission: 'orders.read',
      summary: 'Pieces waiting at each node of a pipeline version, time a piece spends there, scrap there, and how pieces and orders went each way.',
      input: { fields: { versionId: F.id } },
      output: F.obj({
        tracking: F.obj({
          versionId: F.int,
          orders: F.int,
          open: F.int,
          pieces: F.int,
          made: F.int,
          scrapped: F.int,
          leadS: F.int,
          leadOrders: F.int,
          nodes: F.list(F.obj({
            nodeKey: F.text,
            waiting: F.int,
            orders: F.int,
            oldestS: F.int,
            averageS: F.int,
            timedPieces: F.int,
            left: F.int,
            scrapped: F.int,
            cameBack: F.int,
            passes: F.int,
          })),
          ways: F.list(F.obj({ from: F.text, to: F.text, pieces: F.int, orders: F.int })),
        }),
      }),
      run: (input) =>
        refusing(async () => ({ ok: true, tracking: await service.pipelineTracking(input.versionId) })),
    },

    // Pieces waiting at a step past its notify time (doc 22 S3): for super
    // admins only.
    'work_orders.alerts.list': {
      permission: 'orders.read',
      roles: ['super_admin'],
      summary: 'The open alerts: pieces waiting at a step nearly or past the time set on it.',
      input: { fields: {} },
      output: F.obj({
        alerts: F.list(F.obj({
          id: F.int,
          workOrderId: F.int,
          woNo: F.text,
          orderNo: F.text,
          itemName: F.text,
          nodeKey: F.text,
          pass: F.int,
          kind: F.text,
          waitingSince: F.text,
          dueAt: F.text,
          raisedAt: F.text,
          pieces: F.int,
          stepName: F.text,
          machineNames: F.text,
          nextSteps: F.text,
          message: F.text,
        })),
      }),
      // Looked at again first, so the bell is right when it is opened.
      run: () =>
        refusing(async () => {
          await service.alerts.check();
          return { ok: true, alerts: await service.alerts.list() };
        }),
    },

    'work_orders.alerts.check': {
      permission: 'orders.read',
      roles: ['super_admin'],
      summary: 'Raise the alerts due at a time (now when not given) and clear those whose pieces have left.',
      input: { fields: { at: F.text } },
      output: F.obj({ raised: F.list(F.int), cleared: F.int }),
      run: (input) => refusing(async () => ({ ok: true, ...(await service.alerts.check({ at: input.at })) })),
    },

    'work_orders.alerts.dismiss': {
      permission: 'orders.read',
      roles: ['super_admin'],
      summary: 'An alert seen: it leaves the bell.',
      input: { fields: { id: F.id } },
      output: F.obj({ dismissed: F.flag }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          ...(await service.alerts.dismiss(input.id, { actorUserId: ctx?.actor?.user?.id })),
        })),
    },

    'work_orders.alerts.devices.add': {
      permission: 'orders.read',
      roles: ['super_admin'],
      summary: 'A key for this person\'s phone to read the open alerts in the background. Shown once; a new one ends the last.',
      input: { fields: { label: F.text } },
      output: F.obj({ deviceId: F.int, key: F.text }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          ...(await service.alerts.addDevice({ userId: ctx?.actor?.user?.id, label: input.label })),
        })),
    },

    'work_orders.alerts.devices.revoke': {
      permission: 'orders.read',
      roles: ['super_admin'],
      summary: 'End a phone\'s alerts key (one of the asker\'s own).',
      input: { fields: { id: F.id } },
      output: F.obj({ revoked: F.flag }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          ...(await service.alerts.revokeDevice(input.id, { userId: ctx?.actor?.user?.id })),
        })),
    },

    'work_orders.alerts.feed': {
      internal: true,
      summary: 'The open alerts for a phone\'s key, or a refusal when the key is unknown, ended, or no longer a super admin\'s.',
      input: { fields: { key: F.text } },
      run: (input) =>
        refusing(async () => {
          const alerts = await service.alerts.feed(input.key);
          if (!alerts) {
            return {
              ok: false,
              status: 401,
              code: 'alerts_key_invalid',
              error: 'This phone is no longer set up for alerts. Sign in again.',
            };
          }
          return { ok: true, alerts };
        }),
    },

    'work_orders.addScrap': {
      permission: 'orders.update',
      summary: 'Record the scrap weighed for a job, in milligrams, at a stage and on a machine.',
      input: { fields: { id: F.id, weightMg: F.int, stageId: F.int, machineId: F.int, occurredAt: F.text } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          workOrder: await service.addScrap(input.id, input, { actorUserId: ctx?.actor?.user?.id }),
        })),
    },

    'work_orders.takeBackScrap': {
      permission: 'orders.update',
      summary: 'Take back scrap recorded by mistake; the entry and its taking back are both kept.',
      input: { fields: { id: F.id, scrapId: F.id } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          workOrder: await service.takeBackScrap(input.id, input.scrapId, { actorUserId: ctx?.actor?.user?.id }),
        })),
    },

    'work_orders.dispatch': {
      permission: 'challans.create',
      summary: 'Idempotently create a delivery challan and mark work order dispatched.',
      input: { fields: { id: F.id, quantity: F.int, notes: F.text } },
      output: F.obj({
        workOrder: workOrderStepShape,
        challanId: F.int,
        challanNo: F.text,
        alreadyDispatched: F.flag,
      }),
      run: (input, ctx) =>
        refusing(async () => {
          const out = await service.dispatchWorkOrder(
            input.id,
            { quantity: input.quantity, notes: input.notes },
            { actorUserId: ctx?.actor?.user?.id },
          );
          return { ok: true, ...out };
        }),
    },

    'work_orders.delete': {
      permission: 'orders.delete',
      summary: 'Delete an un-dispatched work order.',
      input: { fields: { id: F.id } },
      output: F.obj({ deleted: F.flag }),
      run: (input) =>
        refusing(async () => ({
          ok: true,
          ...(await service.deleteWorkOrder(input.id)),
        })),
    },
  };
}

module.exports = workOrdersOperations;
