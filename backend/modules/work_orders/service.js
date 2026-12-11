'use strict';

// ---------------------------------------------------------------------------
// CNC Work Orders domain logic (Doc 19 Milestone 3).
//
// Injected `{ get, all, run, desk, now }` so all database and cross-module
// interactions stay strictly inside module boundaries.
// ---------------------------------------------------------------------------

const WORK_ORDER_STATUSES = Object.freeze([
  'queued',
  'in_progress',
  'paused',
  'done',
  'dispatched',
  'cancelled',
]);

function refusal(statusCode, code, message, extra = {}) {
  const err = new Error(message);
  err.statusCode = statusCode;
  err.code = code;
  Object.assign(err, extra);
  return err;
}

function parseIntSafe(value, fallback = null) {
  if (value === null || value === undefined || value === '') return fallback;
  const n = Number.parseInt(String(value), 10);
  return Number.isFinite(n) ? n : fallback;
}

function rowToWorkOrderDto(row) {
  return {
    id: Number(row.id),
    woNo: row.wo_no,
    orderItemId: Number(row.order_item_id),
    orderNo: row.order_no || '',
    quoteId: row.quote_id != null ? Number(row.quote_id) : null,
    quoteLineId: row.quote_line_id != null ? Number(row.quote_line_id) : null,
    itemId: Number(row.item_id),
    itemName: row.item_name || '',
    cadFileKey: row.cad_file_key || '',
    cadFileName: row.cad_file_name || '',
    clientId: row.client_id != null ? Number(row.client_id) : null,
    clientName: row.client_name || '',
    machineId: row.machine_id != null ? Number(row.machine_id) : null,
    machineName: row.machine_name || '',
    stepSeq: Number(row.step_seq || 1),
    stageName: row.stage_name || 'CNC Machining',
    status: row.status || 'queued',
    targetQty: Number(row.target_qty || 1),
    completedQty: Number(row.completed_qty || 0),
    scrapQty: Number(row.scrap_qty || 0),
    dispatchedQty: Number(row.dispatched_qty || 0),
    priority: Number(row.priority || 0),
    scheduledStart: row.scheduled_start || null,
    startedAt: row.started_at || null,
    completedAt: row.completed_at || null,
    challanId: row.challan_id != null ? Number(row.challan_id) : null,
    challanNo: row.challan_no || '',
    notes: row.notes || '',
    programFileKey: row.program_file_key || '',
    programFileName: row.program_file_name || '',
    poNumber: row.po_number || '',
    poDate: row.po_date || null,
    createdBy: row.created_by != null ? Number(row.created_by) : null,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

/// A calendar date as the customer's PO carries it: YYYY-MM-DD, a real day.
/// Null for none; a refusal for anything else, so a typo is not stored.
function normalizePoDate(value) {
  if (value === null || value === undefined || String(value).trim() === '') return null;
  const text = String(value).trim().slice(0, 10);
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(text);
  const day = m ? new Date(Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]))) : null;
  if (!day || day.toISOString().slice(0, 10) !== text) {
    throw refusal(400, 'po_date_invalid', 'The PO date is not a date: give it as year-month-day.');
  }
  return text;
}

function rowToLogDto(row) {
  let payload = {};
  try {
    payload = row.payload_json ? JSON.parse(row.payload_json) : {};
  } catch (_) {}
  return {
    id: Number(row.id),
    workOrderId: Number(row.work_order_id),
    eventType: row.event_type,
    deltaCompleted: Number(row.delta_completed || 0),
    deltaScrap: Number(row.delta_scrap || 0),
    note: row.note || '',
    payload,
    actorUserId: row.actor_user_id != null ? Number(row.actor_user_id) : null,
    createdAt: row.created_at,
  };
}

function createWorkOrdersService({ get, all, run, desk, now = () => new Date().toISOString() }) {
  async function nextWoNo() {
    const year = now().slice(0, 4);
    const prefix = `WO-${year}-`;
    const row = await get(
      `SELECT wo_no FROM work_orders WHERE wo_no LIKE ? ORDER BY id DESC LIMIT 1`,
      [`${prefix}%`],
    );
    const tail = row?.wo_no ? parseInt(String(row.wo_no).slice(prefix.length), 10) : 0;
    const next = (Number.isFinite(tail) ? tail : 0) + 1;
    return `${prefix}${String(next).padStart(4, '0')}`;
  }

  async function appendLog(workOrderId, {
    eventType,
    deltaCompleted = 0,
    deltaScrap = 0,
    note = '',
    payload = {},
    actorUserId = null,
    stamp = now(),
  }) {
    await run(
      `INSERT INTO work_order_logs
       (work_order_id, event_type, delta_completed, delta_scrap, note, payload_json, actor_user_id, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
      [
        workOrderId,
        eventType,
        deltaCompleted,
        deltaScrap,
        String(note || ''),
        JSON.stringify(payload || {}),
        actorUserId ?? null,
        stamp,
      ],
    );
  }

  async function listWorkOrders({ status, machineId, orderNo, search } = {}) {
    const where = [];
    const params = [];
    if (status && WORK_ORDER_STATUSES.includes(String(status))) {
      where.push('status = ?');
      params.push(String(status));
    }
    if (machineId !== undefined && machineId !== null && machineId !== '') {
      const mId = parseIntSafe(machineId);
      if (mId != null) {
        where.push('machine_id = ?');
        params.push(mId);
      }
    }
    if (orderNo && String(orderNo).trim()) {
      where.push('order_no = ?');
      params.push(String(orderNo).trim());
    }
    if (search && String(search).trim()) {
      const q = `%${String(search).trim().toLowerCase()}%`;
      where.push(
        '(LOWER(wo_no) LIKE ? OR LOWER(order_no) LIKE ? OR LOWER(item_name) LIKE ? OR LOWER(client_name) LIKE ? OR LOWER(machine_name) LIKE ?)',
      );
      params.push(q, q, q, q, q);
    }
    const sqlWhere = where.length ? `WHERE ${where.join(' AND ')}` : '';
    const rows = await all(
      `SELECT * FROM work_orders ${sqlWhere}
       ORDER BY priority DESC, datetime(updated_at) DESC, id DESC`,
      params,
    );
    return rows.map(rowToWorkOrderDto);
  }

  async function getWorkOrder(id) {
    const woId = parseIntSafe(id);
    if (!woId || woId <= 0) return null;
    const row = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
    if (!row) return null;
    const logs = await all(
      'SELECT * FROM work_order_logs WHERE work_order_id = ? ORDER BY id DESC LIMIT 100',
      [woId],
    );
    return {
      ...rowToWorkOrderDto(row),
      logs: logs.map(rowToLogDto),
    };
  }

  async function createWorkOrder(body, { actorUserId = null } = {}) {
    const orderItemId = parseIntSafe(body.orderItemId);
    if (!orderItemId || orderItemId <= 0) {
      throw refusal(400, 'order_item_required', 'orderItemId is required.');
    }
    const itemId = parseIntSafe(body.itemId);
    if (!itemId || itemId <= 0) {
      throw refusal(400, 'item_required', 'itemId is required.');
    }
    const stepSeq = Math.max(1, parseIntSafe(body.stepSeq, 1));
    const existing = await get(
      'SELECT * FROM work_orders WHERE order_item_id = ? AND step_seq = ?',
      [orderItemId, stepSeq],
    );
    if (existing) {
      return rowToWorkOrderDto(existing);
    }

    const machineId = parseIntSafe(body.machineId);
    let machineName = String(body.machineName || '').trim();
    if (machineId && !machineName) {
      const mRes = await desk.ask('machines.get', { id: machineId });
      if (mRes?.ok && mRes.machine) machineName = String(mRes.machine.name || '');
    }

    const stamp = now();
    const woNo = await nextWoNo();
    const targetQty = Math.max(1, parseIntSafe(body.targetQty, 1));
    const insert = await run(
      `INSERT INTO work_orders (
        wo_no, order_item_id, order_no, quote_id, quote_line_id,
        item_id, item_name, cad_file_key, cad_file_name,
        client_id, client_name, machine_id, machine_name,
        step_seq, stage_name, status, target_qty, completed_qty, scrap_qty, dispatched_qty,
        priority, scheduled_start, notes,
        program_file_key, program_file_name, po_number, po_date,
        created_by, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'queued', ?, 0, 0, 0, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [
        woNo,
        orderItemId,
        String(body.orderNo || ''),
        parseIntSafe(body.quoteId),
        parseIntSafe(body.quoteLineId),
        itemId,
        String(body.itemName || ''),
        String(body.cadFileKey || ''),
        String(body.cadFileName || ''),
        parseIntSafe(body.clientId),
        String(body.clientName || ''),
        machineId,
        machineName,
        stepSeq,
        String(body.stageName || 'CNC Machining').trim() || 'CNC Machining',
        targetQty,
        parseIntSafe(body.priority, 0),
        body.scheduledStart || null,
        String(body.notes || ''),
        String(body.programFileKey || ''),
        String(body.programFileName || ''),
        String(body.poNumber || '').trim(),
        normalizePoDate(body.poDate),
        actorUserId ?? null,
        stamp,
        stamp,
      ],
    );
    const createdId = insert.lastID;
    await appendLog(createdId, {
      eventType: 'created',
      note: `Queued ${targetQty} pcs`,
      payload: { machineId, machineName, stageName: body.stageName || 'CNC Machining' },
      actorUserId,
      stamp,
    });
    return getWorkOrder(createdId);
  }

  /// An order taken in straight from a customer's file (owner, 2026-12-12:
  /// "for our orders we don't need an item ... we'll collect them as unique").
  ///
  /// Nobody makes a part first. The part record, the order line and the job
  /// are made here in one go, each order's part its own record — so the
  /// challan, the order book and every report read the same shapes they read
  /// for any other order, and the screen never shows an item master.
  /// One part of an order taken in from files, read and checked: its 3D
  /// file, its program, its name, its pieces and its machine.
  async function readIntakePart(raw, index, many) {
    const where = many ? `Part ${index + 1}: ` : '';
    const quantity = parseIntSafe(raw.quantity);
    if (!quantity || quantity < 1 || String(raw.quantity).trim() !== String(quantity)) {
      throw refusal(400, 'quantity_invalid', `${where}the number of pieces is a whole number, 1 or more.`);
    }
    const cadFileKey = String(raw.cadFileKey || '').trim();
    const cadFileName = String(raw.cadFileName || '').trim();
    const programFileKey = String(raw.programFileKey || '').trim();
    const programFileName = String(raw.programFileName || '').trim();
    const partName =
      String(raw.partName || '').trim() ||
      cadFileName.replace(/\.[^.]+$/, '').trim() ||
      programFileName.replace(/\.[^.]+$/, '').trim() ||
      'CNC part';
    const machineId = parseIntSafe(raw.machineId);
    let machineName = '';
    if (machineId) {
      // The desk throws for a machine that is not there; said as this
      // order's refusal, not as another module's 404.
      const mRes = await desk.ask('machines.get', { id: machineId }).catch(() => null);
      if (!mRes?.ok || !mRes.machine) {
        throw refusal(400, 'machine_invalid', `${where}that machine is not available.`);
      }
      machineName = String(mRes.machine.name || '');
    }
    return {
      quantity, cadFileKey, cadFileName, programFileKey, programFileName,
      partName, machineId, machineName,
    };
  }

  /// An order taken in straight from a customer's files (owner, 2026-12-12):
  /// one order, and for each part — each 3D file is its own part, with its
  /// own program, pieces and machine — its own part record, order line and
  /// job. Every part is checked before anything is made. A body with no
  /// `parts` is one part, from its top-level fields.
  async function intakeOrder(body, { actorUserId = null } = {}) {
    const clientId = parseIntSafe(body.clientId);
    if (!clientId || clientId <= 0) {
      throw refusal(400, 'client_required', 'Choose the client this order is for.');
    }
    const clientRes = await desk.ask('clients.rows.get', { id: clientId });
    const client = clientRes?.row;
    if (!client || client.is_archived) {
      throw refusal(400, 'client_invalid', 'That client is not available.');
    }
    const rawParts = Array.isArray(body.parts) && body.parts.length > 0 ? body.parts : [body];
    if (rawParts.length > 50) {
      throw refusal(400, 'too_many_parts', 'An order holds at most 50 parts.');
    }
    const parts = [];
    for (let i = 0; i < rawParts.length; i += 1) {
      parts.push(await readIntakePart(rawParts[i] || {}, i, rawParts.length > 1));
    }
    const poDate = normalizePoDate(body.poDate);
    const poNumber = String(body.poNumber || '').trim();
    const typedOrderNo = String(body.orderNo || '').trim();
    const status = body.status === 'draft' ? 'draft' : 'notStarted';
    const poDocumentIds = Array.isArray(body.poDocumentIds)
      ? body.poDocumentIds.map((id) => parseIntSafe(id)).filter((id) => id && id > 0)
      : [];

    const groupRes = await desk.ask('items.groups.ensureReconcilePrimary', {});
    const group = groupRes.value || groupRes.group;
    if (!group?.id || !group?.unit_id) {
      throw refusal(500, 'primary_group_missing', 'Could not find where to file the order\'s parts.');
    }

    let orderNo = typedOrderNo;
    const made = [];
    for (let i = 0; i < parts.length; i += 1) {
      const part = parts[i];
      if (!orderNo) orderNo = `ORD-${(await nextWoNo()).slice(3)}`;
      const recordName = `${part.partName} (${orderNo})`;
      const itemRes = await desk.ask('items.create', {
        query: {},
        data: {
          name: recordName,
          displayName: recordName,
          quantity: 0,
          groupId: group.id,
          unitId: group.unit_id,
          cadFileKey: part.cadFileKey,
          cadFileName: part.cadFileName,
        },
      });
      if (!itemRes.ok || !itemRes.item?.id) {
        throw refusal(itemRes.status || 400, 'order_part_failed', itemRes.error || 'Could not record the order\'s part.');
      }
      const orderRes = await desk.ask('orders.save', {
        orderNo,
        clientId,
        poNumber: poNumber || orderNo,
        itemId: itemRes.item.id,
        itemName: part.partName,
        quantity: part.quantity,
        unitId: group.unit_id,
        unitPrice: 0,
        status,
        startDate: body.startDate || null,
        endDate: body.endDate || null,
        // The PO documents belong to the order: linked once, with its first line.
        poDocumentIds: i === 0 ? poDocumentIds : [],
      });
      if (!orderRes.ok || !orderRes.order?.id) {
        throw refusal(orderRes.status || 400, 'order_create_failed', orderRes.error || 'Could not create the order.');
      }
      made.push(
        await createWorkOrder(
          {
            orderItemId: orderRes.order.id,
            orderNo,
            itemId: itemRes.item.id,
            itemName: part.partName,
            cadFileKey: part.cadFileKey,
            cadFileName: part.cadFileName,
            clientId,
            clientName: String(client.name || ''),
            machineId: part.machineId,
            machineName: part.machineName,
            targetQty: part.quantity,
            notes: body.notes,
            programFileKey: part.programFileKey,
            programFileName: part.programFileName,
            poNumber,
            poDate,
          },
          { actorUserId },
        ),
      );
    }
    return made;
  }

  /// The CNC program or the PO, added or put right after the order was
  /// taken in — the program is often written once the job is accepted.
  async function updateDetails(id, body, { actorUserId = null } = {}) {
    const woId = parseIntSafe(id);
    const row = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
    if (!row) throw refusal(404, 'work_order_not_found', 'Work order not found.');
    if (row.status === 'dispatched' || row.status === 'cancelled') {
      throw refusal(409, 'work_order_locked', `A ${row.status} work order cannot be changed.`);
    }
    const has = (key) => Object.prototype.hasOwnProperty.call(body || {}, key) && body[key] !== undefined;
    const next = {
      program_file_key: has('programFileKey') ? String(body.programFileKey || '').trim() : row.program_file_key,
      program_file_name: has('programFileName') ? String(body.programFileName || '').trim() : row.program_file_name,
      po_number: has('poNumber') ? String(body.poNumber || '').trim() : row.po_number,
      po_date: has('poDate') ? normalizePoDate(body.poDate) : row.po_date,
    };
    const stamp = now();
    await run(
      `UPDATE work_orders
       SET program_file_key = ?, program_file_name = ?, po_number = ?, po_date = ?, updated_at = ?
       WHERE id = ?`,
      [next.program_file_key, next.program_file_name, next.po_number, next.po_date, stamp, woId],
    );
    if (next.program_file_key !== (row.program_file_key || '')) {
      await appendLog(woId, {
        eventType: next.program_file_key ? 'program_attached' : 'program_removed',
        note: next.program_file_name,
        payload: { programFileName: next.program_file_name },
        actorUserId,
        stamp,
      });
    }
    return getWorkOrder(woId);
  }

  async function createFromOrder({ orderItemId, quoteId = null, quoteLineId = null }, { actorUserId = null } = {}) {
    const oId = parseIntSafe(orderItemId);
    if (!oId || oId <= 0) {
      throw refusal(400, 'order_item_required', 'orderItemId is required.');
    }
    const orderRes = await desk.ask('orders.get', { id: oId });
    if (!orderRes?.ok || !orderRes.order) {
      throw refusal(404, 'order_not_found', orderRes?.error || 'Order line not found.');
    }
    const order = orderRes.order;
    let cadFileKey = '';
    let cadFileName = '';
    let steps = [];
    if (order.itemId) {
      const itemRes = await desk.ask('items.get', { id: order.itemId });
      const item = itemRes?.ok ? (itemRes.item || itemRes.value) : null;
      if (item) {
        cadFileKey = String(item.cadFileKey || item.cad_file_key || '');
        cadFileName = String(item.cadFileName || item.cad_file_name || '');
      }
      const routeRes = await desk.ask('process_routes.routes.list', {
        partId: order.itemId,
      });
      const routes = routeRes?.ok ? (routeRes.routes || []) : [];
      const primary = routes.find((r) => r.is_default) || routes[0];
      if (primary && Array.isArray(primary.steps) && primary.steps.length) {
        steps = primary.steps;
      }
    }
    if (!steps.length) {
      steps = [{ seq: 1, stage_name: 'CNC Machining', machine_id: null }];
    }

    const created = [];
    for (let i = 0; i < steps.length; i += 1) {
      const s = steps[i];
      const wo = await createWorkOrder(
        {
          orderItemId: oId,
          orderNo: order.orderNo || '',
          quoteId,
          quoteLineId,
          itemId: order.itemId,
          itemName: order.itemName || '',
          cadFileKey,
          cadFileName,
          clientId: order.clientId,
          clientName: order.clientName || '',
          machineId: s.machine_id ?? s.machineId ?? null,
          machineName: s.machine_name ?? s.machineName ?? '',
          stepSeq: Number(s.seq || i + 1),
          stageName: s.stage_name ?? s.stageName ?? 'CNC Machining',
          targetQty: Math.max(1, parseIntSafe(order.quantity, 1)),
        },
        { actorUserId },
      );
      created.push(wo);
    }
    return created;
  }

  async function assignMachine(id, { machineId, machineName = '' }, { actorUserId = null } = {}) {
    const woId = parseIntSafe(id);
    const row = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
    if (!row) throw refusal(404, 'work_order_not_found', 'Work order not found.');
    if (row.status === 'dispatched' || row.status === 'cancelled') {
      throw refusal(409, 'work_order_locked', `Cannot reassign a ${row.status} work order.`);
    }
    const mId = parseIntSafe(machineId);
    let resolvedName = String(machineName || '').trim();
    if (mId && !resolvedName) {
      const mRes = await desk.ask('machines.get', { id: mId });
      if (mRes?.ok && mRes.machine) resolvedName = String(mRes.machine.name || '');
    }
    const stamp = now();
    await run(
      `UPDATE work_orders SET machine_id = ?, machine_name = ?, updated_at = ? WHERE id = ?`,
      [mId, resolvedName, stamp, woId],
    );
    await appendLog(woId, {
      eventType: 'machine_assigned',
      note: resolvedName ? `Assigned to ${resolvedName}` : 'Unassigned machine',
      payload: { machineId: mId, machineName: resolvedName },
      actorUserId,
      stamp,
    });
    return getWorkOrder(woId);
  }

  async function recordProgress(id, body, { actorUserId = null } = {}) {
    const woId = parseIntSafe(id);
    const row = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
    if (!row) throw refusal(404, 'work_order_not_found', 'Work order not found.');
    if (row.status === 'dispatched' || row.status === 'cancelled') {
      throw refusal(409, 'work_order_locked', `Cannot update progress on a ${row.status} work order.`);
    }

    const prevCompleted = Number(row.completed_qty || 0);
    const prevScrap = Number(row.scrap_qty || 0);
    let nextCompleted = prevCompleted;
    let nextScrap = prevScrap;

    if (body.completedQty !== undefined && body.completedQty !== null) {
      nextCompleted = Math.max(0, parseIntSafe(body.completedQty, prevCompleted));
    } else if (body.completedDelta !== undefined && body.completedDelta !== null) {
      nextCompleted = Math.max(0, prevCompleted + parseIntSafe(body.completedDelta, 0));
    }

    if (body.scrapQty !== undefined && body.scrapQty !== null) {
      nextScrap = Math.max(0, parseIntSafe(body.scrapQty, prevScrap));
    } else if (body.scrapDelta !== undefined && body.scrapDelta !== null) {
      nextScrap = Math.max(0, prevScrap + parseIntSafe(body.scrapDelta, 0));
    }

    const targetQty = Number(row.target_qty || 1);
    let nextStatus = body.status ? String(body.status).trim().toLowerCase() : null;
    if (nextStatus && !WORK_ORDER_STATUSES.includes(nextStatus)) {
      throw refusal(400, 'invalid_status', `Invalid work order status: ${nextStatus}`);
    }
    if (!nextStatus) {
      if (nextCompleted >= targetQty) {
        nextStatus = 'done';
      } else if (nextCompleted > 0 || nextScrap > 0) {
        nextStatus = 'in_progress';
      } else {
        nextStatus = row.status;
      }
    }

    const stamp = now();
    const startedAt =
      row.started_at ||
      (nextStatus === 'in_progress' || nextStatus === 'done' ? stamp : null);
    const completedAt =
      nextStatus === 'done' ? row.completed_at || stamp : row.completed_at;

    await run(
      `UPDATE work_orders
       SET completed_qty = ?, scrap_qty = ?, status = ?,
           started_at = ?, completed_at = ?, updated_at = ?
       WHERE id = ?`,
      [nextCompleted, nextScrap, nextStatus, startedAt, completedAt, stamp, woId],
    );

    const deltaCompleted = nextCompleted - prevCompleted;
    const deltaScrap = nextScrap - prevScrap;
    await appendLog(woId, {
      eventType: 'progress',
      deltaCompleted,
      deltaScrap,
      note: String(body.note || ''),
      payload: {
        status: nextStatus,
        completedQty: nextCompleted,
        scrapQty: nextScrap,
      },
      actorUserId,
      stamp,
    });
    return getWorkOrder(woId);
  }

  async function dispatchWorkOrder(id, { quantity, notes = '' } = {}, { actorUserId = null } = {}) {
    const woId = parseIntSafe(id);
    const row = await get('SELECT * FROM work_orders WHERE id = ?', [woId]);
    if (!row) throw refusal(404, 'work_order_not_found', 'Work order not found.');
    if (row.challan_id) {
      return {
        workOrder: await getWorkOrder(woId),
        challanId: Number(row.challan_id),
        challanNo: row.challan_no || '',
        alreadyDispatched: true,
      };
    }

    const qty = Math.max(
      1,
      parseIntSafe(
        quantity,
        Number(row.completed_qty || 0) > 0 ? Number(row.completed_qty) : Number(row.target_qty || 1),
      ),
    );
    const today = now().slice(0, 10);
    const challanRes = await desk.ask('challans.create', {
      query: {},
      data: {
        challanType: 'delivery',
        customerName: row.client_name || 'Customer',
        date: today,
        orderNo: row.order_no || '',
        orderId: row.order_item_id,
        notes: notes || `Dispatched from ${row.wo_no}`,
        items: [
          {
            itemId: Number(row.item_id),
            orderItemId: Number(row.order_item_id),
            particulars: row.item_name || `Item #${row.item_id}`,
            quantityPcs: qty,
          },
        ],
      },
    });
    if (!challanRes?.ok) {
      throw refusal(
        challanRes?.status || 422,
        challanRes?.code || 'challan_dispatch_failed',
        challanRes?.error || 'Could not create dispatch challan.',
      );
    }

    const challan =
      challanRes.data ||
      challanRes.body?.challan ||
      challanRes.challan ||
      challanRes.value ||
      challanRes.body ||
      {};
    const challanId = parseIntSafe(challan.id || challanRes.challanId);
    const challanNo = String(challan.challanNo || challan.challan_no || '');
    const stamp = now();
    await run(
      `UPDATE work_orders
       SET status = 'dispatched',
           dispatched_qty = ?,
           challan_id = ?,
           challan_no = ?,
           completed_qty = CASE WHEN completed_qty < ? THEN ? ELSE completed_qty END,
           completed_at = COALESCE(completed_at, ?),
           updated_at = ?
       WHERE id = ?`,
      [qty, challanId, challanNo, qty, qty, stamp, stamp, woId],
    );
    await appendLog(woId, {
      eventType: 'dispatched',
      note: `Dispatched ${qty} pcs via ${challanNo || `Challan #${challanId}`}`,
      payload: { challanId, challanNo, dispatchedQty: qty },
      actorUserId,
      stamp,
    });
    return {
      workOrder: await getWorkOrder(woId),
      challanId,
      challanNo,
      alreadyDispatched: false,
    };
  }

  async function deleteWorkOrder(id) {
    const woId = parseIntSafe(id);
    const row = await get('SELECT id, status FROM work_orders WHERE id = ?', [woId]);
    if (!row) throw refusal(404, 'work_order_not_found', 'Work order not found.');
    if (row.status === 'dispatched') {
      throw refusal(409, 'work_order_dispatched', 'Dispatched work orders cannot be deleted.');
    }
    await run('DELETE FROM work_orders WHERE id = ?', [woId]);
    return { deleted: true };
  }

  return {
    listWorkOrders,
    getWorkOrder,
    createWorkOrder,
    createFromOrder,
    intakeOrder,
    updateDetails,
    assignMachine,
    recordProgress,
    dispatchWorkOrder,
    deleteWorkOrder,
  };
}

module.exports = {
  WORK_ORDER_STATUSES,
  createWorkOrdersService,
};
