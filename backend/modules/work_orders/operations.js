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
            actorUserId: ctx?.user?.id,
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
            actorUserId: ctx?.user?.id,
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
            actorUserId: ctx?.user?.id,
          });
          // workOrder: the first part's, as the one-part form of this call answered.
          return { ok: true, status: 201, workOrder: workOrders[0], workOrders };
        }),
    },

    'work_orders.updateDetails': {
      permission: 'orders.update',
      summary: 'Attach or replace the CNC program, or correct the PO, on a work order.',
      input: { fields: { id: F.id, data: F.none } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => {
          const workOrder = await service.updateDetails(input.id, input.data || {}, {
            actorUserId: ctx?.user?.id,
          });
          return { ok: true, workOrder };
        }),
    },

    'work_orders.assignMachine': {
      permission: 'orders.update',
      summary: 'Assign or reassign a work order to a CNC machine.',
      input: { fields: { id: F.id, machineId: F.int, machineName: F.text } },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => {
          const workOrder = await service.assignMachine(
            input.id,
            { machineId: input.machineId, machineName: input.machineName },
            { actorUserId: ctx?.user?.id },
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
        },
      },
      output: F.obj({ workOrder: workOrderStepShape }),
      run: (input, ctx) =>
        refusing(async () => {
          const workOrder = await service.recordProgress(input.id, input, {
            actorUserId: ctx?.user?.id,
          });
          return { ok: true, workOrder };
        }),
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
            { actorUserId: ctx?.user?.id },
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
