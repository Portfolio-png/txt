'use strict';

// ---------------------------------------------------------------------------
// Quotes domain logic (Doc 19 Milestone 2).
//
// Injected `{ get, all, run, desk, logChange }` so all database and cross-
// module interactions stay explicit and side-effect free of module globals.
// ---------------------------------------------------------------------------

const QUOTE_STATUSES = Object.freeze(['draft', 'sent', 'approved', 'converted', 'cancelled']);
const MUTABLE_TRANSITIONS = Object.freeze({
  draft: new Set(['draft', 'sent', 'approved', 'cancelled']),
  sent: new Set(['sent', 'draft', 'approved', 'cancelled']),
  approved: new Set(['approved', 'sent', 'cancelled']),
  converted: new Set(['converted']),
  cancelled: new Set(['cancelled', 'draft']),
});

function refusal(statusCode, code, message, extra = {}) {
  const err = new Error(message);
  err.statusCode = statusCode;
  err.code = code;
  Object.assign(err, extra);
  return err;
}

function round2(n) {
  return Math.round((Number(n) || 0) * 100) / 100;
}

function parseJsonSafe(raw, fallback) {
  try {
    return raw ? JSON.parse(raw) : fallback;
  } catch (_) {
    return fallback;
  }
}

function rowToQuoteLineDto(row) {
  return {
    id: row.id,
    quoteId: row.quote_id,
    seq: Number(row.seq || 1),
    title: row.title || '',
    cadFileKey: row.cad_file_key || '',
    cadFileName: row.cad_file_name || '',
    cadFormat: row.cad_format || '',
    cadBounds: parseJsonSafe(row.cad_bounds_json, {}),
    materialName: row.material_name || '',
    machineId: row.machine_id != null ? Number(row.machine_id) : null,
    machineName: row.machine_name || '',
    routeSteps: parseJsonSafe(row.route_steps_json, []),
    estimatedMinutes: Number(row.estimated_minutes || 0),
    quantity: Number(row.quantity || 1),
    unitPrice: Number(row.unit_price || 0),
    setupFee: Number(row.setup_fee || 0),
    lineTotal: Number(row.line_total || 0),
    itemId: row.item_id != null ? Number(row.item_id) : null,
    orderItemId: row.order_item_id != null ? Number(row.order_item_id) : null,
    notes: row.notes || '',
  };
}

function rowToQuoteDto(row, lines = []) {
  const totalAmount = round2(lines.reduce((sum, l) => sum + Number(l.lineTotal || 0), 0));
  return {
    id: row.id,
    quoteNo: row.quote_no,
    clientId: Number(row.client_id),
    clientName: row.client_name || '',
    status: row.status,
    validUntil: row.valid_until || null,
    currency: row.currency || 'INR',
    notes: row.notes || '',
    convertedOrderNo: row.converted_order_no || null,
    convertedAt: row.converted_at || null,
    totalAmount,
    lineCount: lines.length,
    lines,
    createdBy: row.created_by != null ? Number(row.created_by) : null,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

function createQuotesService({ get, all, run, desk, now = () => new Date().toISOString() }) {
  async function loadLinesForQuoteIds(ids) {
    if (!ids.length) return new Map();
    const placeholders = ids.map(() => '?').join(',');
    const rows = await all(
      `SELECT * FROM quote_lines WHERE quote_id IN (${placeholders}) ORDER BY quote_id ASC, seq ASC, id ASC`,
      ids,
    );
    const map = new Map();
    for (const row of rows) {
      const dto = rowToQuoteLineDto(row);
      const list = map.get(row.quote_id) || [];
      list.push(dto);
      map.set(row.quote_id, list);
    }
    return map;
  }

  async function listQuotes({ status = '', clientId = null, search = '' } = {}) {
    const clauses = [];
    const params = [];
    const trimmedStatus = String(status || '').trim();
    if (trimmedStatus) {
      clauses.push('status = ?');
      params.push(trimmedStatus);
    }
    if (clientId != null && Number(clientId) > 0) {
      clauses.push('client_id = ?');
      params.push(Number(clientId));
    }
    const q = String(search || '').trim().toLowerCase();
    if (q) {
      clauses.push('(LOWER(quote_no) LIKE ? OR LOWER(client_name) LIKE ? OR LOWER(notes) LIKE ?)');
      const like = `%${q}%`;
      params.push(like, like, like);
    }
    const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : '';
    const rows = await all(
      `SELECT * FROM quotes ${where} ORDER BY created_at DESC, id DESC`,
      params,
    );
    const linesByQuote = await loadLinesForQuoteIds(rows.map((r) => r.id));
    return rows.map((row) => rowToQuoteDto(row, linesByQuote.get(row.id) || []));
  }

  async function getQuote(id) {
    const numId = Number(id);
    if (!Number.isInteger(numId) || numId <= 0) return null;
    const row = await get('SELECT * FROM quotes WHERE id = ?', [numId]);
    if (!row) return null;
    const lines = await all(
      'SELECT * FROM quote_lines WHERE quote_id = ? ORDER BY seq ASC, id ASC',
      [numId],
    );
    return rowToQuoteDto(row, lines.map(rowToQuoteLineDto));
  }

  async function nextQuoteNo(atIso) {
    const stamp = atIso.slice(0, 10).replace(/-/g, '');
    const prefix = `Q-${stamp}-`;
    const rows = await all(
      'SELECT quote_no FROM quotes WHERE quote_no LIKE ? ORDER BY id DESC',
      [`${prefix}%`],
    );
    let maxSeq = 0;
    for (const r of rows) {
      const tail = String(r.quote_no || '').slice(prefix.length);
      const parsed = Number.parseInt(tail, 10);
      if (Number.isFinite(parsed) && parsed > maxSeq) maxSeq = parsed;
    }
    return `${prefix}${String(maxSeq + 1).padStart(3, '0')}`;
  }

  async function normalizeLines(rawLines) {
    if (!Array.isArray(rawLines) || rawLines.length === 0) {
      throw refusal(400, 'quote_lines_required', 'Add at least one part or CAD file to the quote.');
    }
    const out = [];
    for (let i = 0; i < rawLines.length; i += 1) {
      const raw = rawLines[i] || {};
      const cadFileName = String(raw.cadFileName || '').trim();
      const cadFileKey = String(raw.cadFileKey || '').trim();
      const title = String(raw.title || '').trim() || cadFileName.replace(/\.[^.]+$/, '') || `Part ${i + 1}`;
      const qty = Math.trunc(Number(raw.quantity ?? 1));
      if (!Number.isFinite(qty) || qty <= 0) {
        throw refusal(400, 'invalid_quantity', `Line ${i + 1}: quantity must be a whole number of at least 1.`);
      }
      const unitPrice = Number(raw.unitPrice ?? 0);
      const setupFee = Number(raw.setupFee ?? 0);
      const estimatedMinutes = Number(raw.estimatedMinutes ?? 0);
      if (!Number.isFinite(unitPrice) || unitPrice < 0 || !Number.isFinite(setupFee) || setupFee < 0) {
        throw refusal(400, 'invalid_price', `Line ${i + 1}: prices cannot be negative.`);
      }
      if (!Number.isFinite(estimatedMinutes) || estimatedMinutes < 0) {
        throw refusal(400, 'invalid_time', `Line ${i + 1}: estimated time cannot be negative.`);
      }

      let machineId = raw.machineId != null && raw.machineId !== '' ? Number(raw.machineId) : null;
      let machineName = String(raw.machineName || '').trim();
      if (machineId != null) {
        if (!Number.isInteger(machineId) || machineId <= 0) {
          throw refusal(400, 'invalid_machine', `Line ${i + 1}: invalid machine.`);
        }
        const mRes = await desk.ask('machines.get', { id: machineId });
        if (!mRes.ok || !mRes.machine) {
          throw refusal(400, 'invalid_machine', `Line ${i + 1}: selected machine was not found.`);
        }
        machineName = mRes.machine.name || machineName;
      }

      const routeSteps = Array.isArray(raw.routeSteps)
        ? raw.routeSteps
            .map((s) => (typeof s === 'string' ? s.trim() : String(s?.name || s?.stageName || '').trim()))
            .filter(Boolean)
        : [];

      const cadBounds = raw.cadBounds && typeof raw.cadBounds === 'object' ? raw.cadBounds : {};
      const lineTotal = round2(qty * unitPrice + setupFee);

      out.push({
        seq: i + 1,
        title,
        cadFileKey: cadFileKey || null,
        cadFileName,
        cadFormat: String(raw.cadFormat || '').trim().toUpperCase(),
        cadBoundsJson: JSON.stringify(cadBounds),
        materialName: String(raw.materialName || '').trim(),
        machineId,
        machineName,
        routeStepsJson: JSON.stringify(routeSteps),
        estimatedMinutes: round2(estimatedMinutes),
        quantity: qty,
        unitPrice: round2(unitPrice),
        setupFee: round2(setupFee),
        lineTotal,
        itemId: raw.itemId != null && Number(raw.itemId) > 0 ? Number(raw.itemId) : null,
        orderItemId: raw.orderItemId != null && Number(raw.orderItemId) > 0 ? Number(raw.orderItemId) : null,
        notes: String(raw.notes || '').trim(),
      });
    }
    return out;
  }

  async function saveQuote(input = {}, { id = null, userId = null } = {}) {
    const timestamp = now();
    const isUpdate = id != null;
    let existing = null;
    if (isUpdate) {
      existing = await get('SELECT * FROM quotes WHERE id = ?', [Number(id)]);
      if (!existing) throw refusal(404, 'quote_not_found', 'Quote not found.');
      if (existing.status === 'converted') {
        throw refusal(409, 'quote_converted', 'This quote is already converted into an order and cannot be edited.');
      }
    }

    const clientId = Number(input.clientId ?? existing?.client_id);
    if (!Number.isInteger(clientId) || clientId <= 0) {
      throw refusal(400, 'client_required', 'Select a client for this quote.');
    }
    const clientRes = await desk.ask('clients.rows.get', { id: clientId });
    const client = clientRes.row;
    if (!client || client.is_archived) {
      throw refusal(400, 'client_invalid', 'Selected client is not available.');
    }

    const requestedStatus = String(input.status || existing?.status || 'draft').trim();
    if (!QUOTE_STATUSES.includes(requestedStatus) || requestedStatus === 'converted') {
      throw refusal(400, 'invalid_status', 'Quote status must be draft, sent, approved, or cancelled.');
    }

    const lines = await normalizeLines(input.lines);
    const quoteNo = String(input.quoteNo || existing?.quote_no || '').trim() || (await nextQuoteNo(timestamp));
    const validUntil = input.validUntil !== undefined
      ? (input.validUntil ? String(input.validUntil).trim() : null)
      : (existing?.valid_until || null);
    const currency = String(input.currency || existing?.currency || 'INR').trim() || 'INR';
    const notes = String(input.notes ?? existing?.notes ?? '').trim();

    await run('BEGIN TRANSACTION');
    try {
      let quoteId;
      if (isUpdate) {
        quoteId = Number(id);
        await run(
          `UPDATE quotes
           SET quote_no = ?, client_id = ?, client_name = ?, status = ?, valid_until = ?,
               currency = ?, notes = ?, updated_at = ?
           WHERE id = ?`,
          [quoteNo, clientId, client.name || '', requestedStatus, validUntil, currency, notes, timestamp, quoteId],
        );
        await run('DELETE FROM quote_lines WHERE quote_id = ?', [quoteId]);
      } else {
        const res = await run(
          `INSERT INTO quotes (quote_no, client_id, client_name, status, valid_until, currency, notes, created_by, created_at, updated_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
          [quoteNo, clientId, client.name || '', requestedStatus, validUntil, currency, notes, userId, timestamp, timestamp],
        );
        quoteId = res.lastID;
      }

      for (const line of lines) {
        await run(
          `INSERT INTO quote_lines (
             quote_id, seq, title, cad_file_key, cad_file_name, cad_format, cad_bounds_json,
             material_name, machine_id, machine_name, route_steps_json, estimated_minutes,
             quantity, unit_price, setup_fee, line_total, item_id, order_item_id, notes
           ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
          [
            quoteId, line.seq, line.title, line.cadFileKey, line.cadFileName, line.cadFormat,
            line.cadBoundsJson, line.materialName, line.machineId, line.machineName,
            line.routeStepsJson, line.estimatedMinutes, line.quantity, line.unitPrice,
            line.setupFee, line.lineTotal, line.itemId, line.orderItemId, line.notes,
          ],
        );
      }

      await run('COMMIT');
      return getQuote(quoteId);
    } catch (error) {
      await run('ROLLBACK').catch(() => {});
      if (/UNIQUE constraint failed: quotes\.quote_no/i.test(error.message || '')) {
        throw refusal(409, 'duplicate_quote_no', `Quote number ${quoteNo} already exists.`);
      }
      throw error;
    }
  }

  async function setStatus(id, nextStatus) {
    const existing = await get('SELECT * FROM quotes WHERE id = ?', [Number(id)]);
    if (!existing) throw refusal(404, 'quote_not_found', 'Quote not found.');
    const target = String(nextStatus || '').trim();
    if (!QUOTE_STATUSES.includes(target) || target === 'converted') {
      throw refusal(400, 'invalid_status', 'Quote status must be draft, sent, approved, or cancelled.');
    }
    const allowed = MUTABLE_TRANSITIONS[existing.status] || new Set();
    if (!allowed.has(target)) {
      throw refusal(409, 'invalid_status_transition', `Cannot change quote from ${existing.status} to ${target}.`);
    }
    await run('UPDATE quotes SET status = ?, updated_at = ? WHERE id = ?', [target, now(), existing.id]);
    return getQuote(existing.id);
  }

  async function deleteQuote(id) {
    const existing = await getQuote(id);
    if (!existing) throw refusal(404, 'quote_not_found', 'Quote not found.');
    if (existing.status === 'converted') {
      throw refusal(409, 'quote_converted', 'Converted quotes cannot be deleted.');
    }
    await run('DELETE FROM quotes WHERE id = ?', [existing.id]);
    return existing;
  }

  async function ensureRouteForLine(itemId, line, userId) {
    const stepNames = line.routeSteps?.length
      ? line.routeSteps
      : (line.machineId ? ['CNC Machining'] : []);
    if (!stepNames.length) return;
    const steps = [];
    for (let i = 0; i < stepNames.length; i += 1) {
      const stageRes = await desk.ask('process_routes.stages.create', { name: stepNames[i] });
      if (!stageRes.ok || !stageRes.stage?.id) continue;
      steps.push({
        seq: i + 1,
        stageId: stageRes.stage.id,
        machineId: i === 0 ? line.machineId : null,
        notes: i === 0 && line.machineName ? `${line.machineName} · ${line.estimatedMinutes || 0} min` : '',
      });
    }
    if (!steps.length) return;
    await desk.ask('process_routes.routes.save', {
      partId: itemId,
      steps,
      status: 'active',
      note: 'Created from CNC quote',
      userId,
    });
  }

  async function convertToOrder(id, { orderNo = '', poNumber = '', userId = null } = {}) {
    const quote = await getQuote(id);
    if (!quote) throw refusal(404, 'quote_not_found', 'Quote not found.');
    if (quote.status === 'cancelled') {
      throw refusal(409, 'quote_cancelled', 'Cancelled quotes cannot be converted to an order.');
    }

    if (quote.status === 'converted') {
      const existingOrders = [];
      for (const line of quote.lines) {
        if (line.orderItemId) {
          const ord = await desk.ask('orders.get', { id: line.orderItemId });
          if (ord.ok && ord.order) existingOrders.push(ord.order);
        }
      }
      return { quote, orders: existingOrders, alreadyConverted: true };
    }

    const timestamp = now();
    const resolvedOrderNo = String(orderNo || '').trim() || quote.convertedOrderNo || `ORD-${quote.quoteNo}`;
    const primaryRes = await desk.ask('items.groups.ensureReconcilePrimary', {});
    const primaryGroup = primaryRes.value || primaryRes.group;
    if (!primaryGroup?.id || !primaryGroup?.unit_id) {
      throw refusal(500, 'primary_group_missing', 'Could not resolve Primary Group / Unit for quote conversion.');
    }

    const createdOrders = [];
    for (const line of quote.lines) {
      let itemId = line.itemId;
      if (!itemId) {
        const partName = `${line.title} (${quote.quoteNo}#${line.seq})`;
        const itemRes = await desk.ask('items.create', {
          query: {},
          data: {
            name: partName,
            displayName: partName,
            quantity: 0,
            groupId: primaryGroup.id,
            unitId: primaryGroup.unit_id,
            cadFileKey: line.cadFileKey || '',
            cadFileName: line.cadFileName || '',
            // Kept for its order only until someone saves it as an item.
            orderOnly: true,
          },
        });
        if (!itemRes.ok || !itemRes.item?.id) {
          throw refusal(itemRes.status || 400, 'quote_item_create_failed', itemRes.error || 'Could not create CAD part.');
        }
        itemId = itemRes.item.id;
        await run('UPDATE quote_lines SET item_id = ? WHERE id = ?', [itemId, line.id]);
        await ensureRouteForLine(itemId, line, userId);
      }

      let orderItemId = line.orderItemId;
      if (!orderItemId) {
        const effectiveUnitPrice = round2(line.lineTotal / line.quantity);
        const orderRes = await desk.ask('orders.save', {
          orderNo: resolvedOrderNo,
          clientId: quote.clientId,
          poNumber: String(poNumber || quote.quoteNo).trim(),
          itemId,
          itemName: line.title,
          quantity: line.quantity,
          unitId: primaryGroup.unit_id,
          unitPrice: effectiveUnitPrice,
          status: 'notStarted',
        });
        if (!orderRes.ok || !orderRes.order?.id) {
          throw refusal(orderRes.status || 400, 'quote_order_create_failed', orderRes.error || 'Could not create order line.');
        }
        orderItemId = orderRes.order.id;
        await run('UPDATE quote_lines SET order_item_id = ? WHERE id = ?', [orderItemId, line.id]);
        createdOrders.push(orderRes.order);
      } else {
        const existingOrd = await desk.ask('orders.get', { id: orderItemId });
        if (existingOrd.ok && existingOrd.order) createdOrders.push(existingOrd.order);
      }
      if (orderItemId) {
        try {
          const woRes = await desk.ask('work_orders.createFromOrder', {
            orderItemId,
            quoteId: quote.id,
            quoteLineId: line.id,
          });
          if (!woRes?.ok) {
            console.warn('[quotes] work_orders.createFromOrder failed:', woRes);
          }
        } catch (err) {
          console.warn('[quotes] work_orders.createFromOrder threw:', err);
        }
      }
    }

    await run(
      `UPDATE quotes
       SET status = 'converted', converted_order_no = ?, converted_at = ?, updated_at = ?
       WHERE id = ?`,
      [resolvedOrderNo, timestamp, timestamp, quote.id],
    );

    return {
      quote: await getQuote(quote.id),
      orders: createdOrders,
      alreadyConverted: false,
    };
  }

  return {
    QUOTE_STATUSES,
    listQuotes,
    getQuote,
    saveQuote,
    setStatus,
    deleteQuote,
    convertToOrder,
  };
}

module.exports = {
  QUOTE_STATUSES,
  createQuotesService,
};
