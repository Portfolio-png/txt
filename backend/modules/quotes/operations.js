'use strict';

const F = require('../../kernel/fields');
const { refusing } = require('../../kernel/desk-kit');

// ---------------------------------------------------------------------------
// Quotes module — operations published at the kernel desk.
// ---------------------------------------------------------------------------

const object = { type: 'object' };
const lineInput = {
  type: 'object',
  fields: {
    title: F.text,
    cadFileKey: F.text,
    cadFileName: F.text,
    cadFormat: F.text,
    cadBounds: { ...object, nullable: true },
    materialName: F.text,
    machineId: F.int,
    machineName: F.text,
    routeSteps: { type: 'array', nullable: true },
    estimatedMinutes: F.num,
    quantity: F.int,
    unitPrice: F.num,
    setupFee: F.num,
    itemId: F.int,
    notes: F.text,
  },
};

module.exports = function quoteOperations({ service }) {
  return {
    'quotes.list': {
      permission: 'quotes.read',
      summary: 'All quotes, with their CAD lines.',
      input: { fields: { status: F.text, clientId: F.int, search: F.text } },
      run: async (input) => ({
        ok: true,
        quotes: await service.listQuotes(input),
      }),
    },

    'quotes.get': {
      permission: 'quotes.read',
      summary: 'One quote with its CAD lines.',
      input: { fields: { id: F.id } },
      run: async (input) => {
        const quote = await service.getQuote(input.id);
        if (!quote) return { ok: false, status: 404, code: 'quote_not_found', error: 'Quote not found.' };
        return { ok: true, quote };
      },
    },

    'quotes.create': {
      permission: 'quotes.create',
      summary: 'Create a quote from dropped 3D/CAD parts.',
      input: {
        fields: {
          quoteNo: F.text,
          clientId: F.int,
          status: F.text,
          validUntil: F.text,
          currency: F.text,
          notes: F.text,
          lines: { type: 'array', items: lineInput },
        },
      },
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          quote: await service.saveQuote(input, { userId: ctx.actor?.user?.id || null }),
        })),
    },

    'quotes.update': {
      permission: 'quotes.update',
      summary: 'Update an open quote and replace its lines.',
      input: {
        fields: {
          id: F.id,
          quoteNo: F.text,
          clientId: F.int,
          status: F.text,
          validUntil: F.text,
          currency: F.text,
          notes: F.text,
          lines: { type: 'array', items: lineInput },
        },
      },
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          quote: await service.saveQuote(input, {
            id: input.id,
            userId: ctx.actor?.user?.id || null,
          }),
        })),
    },

    'quotes.setStatus': {
      permission: 'quotes.update',
      summary: 'Transition a quote between draft, sent, approved, or cancelled.',
      input: { fields: { id: F.id, status: { type: 'string', required: true, nonEmpty: true } } },
      run: (input) =>
        refusing(async () => ({
          ok: true,
          quote: await service.setStatus(input.id, input.status),
        })),
    },

    'quotes.convertToOrder': {
      permission: 'quotes.update',
      summary: 'Idempotently create flat CAD parts, canonical order lines, and CNC routes for a quote.',
      input: { fields: { id: F.id, orderNo: F.text, poNumber: F.text } },
      run: (input, ctx) =>
        refusing(async () => ({
          ok: true,
          ...(await service.convertToOrder(input.id, {
            orderNo: input.orderNo,
            poNumber: input.poNumber,
            userId: ctx.actor?.user?.id || null,
          })),
        })),
    },

    'quotes.delete': {
      permission: 'quotes.delete',
      summary: 'Delete an unconverted quote.',
      input: { fields: { id: F.id } },
      run: (input) =>
        refusing(async () => ({
          ok: true,
          deleted: await service.deleteQuote(input.id),
        })),
    },
  };
};
