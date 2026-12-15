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
  })),
  pipelineId: F.int,
  pipelineName: F.text,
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
      summary: 'Set how many pieces of a job a machine holds; 0 takes back what it has not made.',
      input: { fields: { id: F.id, machineId: F.id, quantity: F.int } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => {
          const workOrder = await service.setMachinePieces(
            input.id,
            { machineId: input.machineId, quantity: input.quantity },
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
