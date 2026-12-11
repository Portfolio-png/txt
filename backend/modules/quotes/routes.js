'use strict';

const { deskRoutes } = require('../../kernel/desk-kit');

// ---------------------------------------------------------------------------
// Quotes over HTTP.
//
//   GET    /api/quotes
//   GET    /api/quotes/:id
//   POST   /api/quotes
//   PUT    /api/quotes/:id
//   PATCH  /api/quotes/:id/status
//   POST   /api/quotes/:id/convert-to-order
//   DELETE /api/quotes/:id
// ---------------------------------------------------------------------------

module.exports = function registerQuoteRoutes(ctx) {
  const {
    app,
    desk,
    requirePermission,
    trackCreate,
    trackUpdate,
    trackDelete,
  } = ctx;
  const send = deskRoutes(desk, { create: trackCreate, update: trackUpdate, delete: trackDelete });

  app.get('/api/quotes', requirePermission('config.read'),
    send('quotes.list', (req) => ({
      status: req.query.status,
      clientId: req.query.clientId || req.query.client_id,
      search: req.query.search,
    })));

  app.get('/api/quotes/:id', requirePermission('config.read'),
    send('quotes.get', (req) => ({ id: req.params.id })));

  app.post('/api/quotes', requirePermission('config.write'), async (req, res) => {
    try {
      const result = await desk.call('quotes.create', req.body || {}, { actor: desk.actorFromRequest(req) });
      if (!result.ok) {
        res.status(result.status || 400).json({ success: false, quote: null, code: result.code || null, error: result.error });
        return;
      }
      if (trackCreate && result.quote?.id) trackCreate('quotes', result.quote.id, result.quote, req);
      res.status(201).json({ success: true, quote: result.quote, error: null });
    } catch (error) {
      res.status(500).json({ success: false, quote: null, error: error.message });
    }
  });

  app.put('/api/quotes/:id', requirePermission('config.write'), async (req, res) => {
    try {
      const before = await desk.call('quotes.get', { id: req.params.id }, { actor: desk.actorFromRequest(req) });
      const result = await desk.call('quotes.update', { ...(req.body || {}), id: req.params.id }, { actor: desk.actorFromRequest(req) });
      if (!result.ok) {
        res.status(result.status || 400).json({ success: false, quote: null, code: result.code || null, error: result.error });
        return;
      }
      if (trackUpdate && result.quote?.id) trackUpdate('quotes', result.quote.id, before.quote || null, result.quote, req);
      res.json({ success: true, quote: result.quote, error: null });
    } catch (error) {
      res.status(500).json({ success: false, quote: null, error: error.message });
    }
  });

  app.patch('/api/quotes/:id/status', requirePermission('config.write'), async (req, res) => {
    try {
      const result = await desk.call('quotes.setStatus', { id: req.params.id, status: req.body?.status }, { actor: desk.actorFromRequest(req) });
      if (!result.ok) {
        res.status(result.status || 400).json({ success: false, quote: null, code: result.code || null, error: result.error });
        return;
      }
      res.json({ success: true, quote: result.quote, error: null });
    } catch (error) {
      res.status(500).json({ success: false, quote: null, error: error.message });
    }
  });

  app.post('/api/quotes/:id/convert-to-order', requirePermission('config.write'), async (req, res) => {
    try {
      const result = await desk.call(
        'quotes.convertToOrder',
        { id: req.params.id, orderNo: req.body?.orderNo, poNumber: req.body?.poNumber },
        { actor: desk.actorFromRequest(req) },
      );
      if (!result.ok) {
        res.status(result.status || 400).json({ success: false, quote: null, orders: [], code: result.code || null, error: result.error });
        return;
      }
      res.status(result.alreadyConverted ? 200 : 201).json({
        success: true,
        quote: result.quote,
        orders: result.orders,
        alreadyConverted: result.alreadyConverted,
        error: null,
      });
    } catch (error) {
      res.status(500).json({ success: false, quote: null, orders: [], error: error.message });
    }
  });

  app.delete('/api/quotes/:id', requirePermission('config.write'), async (req, res) => {
    try {
      const result = await desk.call('quotes.delete', { id: req.params.id }, { actor: desk.actorFromRequest(req) });
      if (!result.ok) {
        res.status(result.status || 400).json({ success: false, code: result.code || null, error: result.error });
        return;
      }
      if (trackDelete && result.deleted?.id) trackDelete('quotes', result.deleted.id, result.deleted, req);
      res.json({ success: true, error: null });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  });
};
