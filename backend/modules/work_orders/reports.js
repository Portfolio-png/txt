'use strict';

// ---------------------------------------------------------------------------
// Reports on a stage of a job (owner, 2026-12-23; skill cnc-owner-manager):
// how the stage stands (still working, or done), its pieces and its weight,
// a note and a photo. The manager sends them from the phone; the owner may
// send the same from the desktop when the manager is away. Both are kept
// alike, with who sent them and from where.
//
// Pieces and weight are independent: one ton of raw material may be one
// piece. Pieces are whole pieces, weight whole milligrams (.claude/skills/
// units). Rows are only added. occurred_at is when it was so on the floor,
// recorded_at when the server heard of it.
// ---------------------------------------------------------------------------

const REPORT_STATES = Object.freeze(['working', 'done']);
const REPORT_SOURCES = Object.freeze(['desktop', 'phone']);
const NOTE_MAX = 2000;

function rowToReportDto(row) {
  return {
    id: Number(row.id),
    nodeKey: row.node_key,
    pass: Number(row.pass || 0),
    state: row.state,
    pieces: Number(row.pieces),
    weightMg: row.weight_mg != null ? Number(row.weight_mg) : null,
    note: row.note || '',
    photoKey: row.photo_key || '',
    source: row.source,
    occurredAt: row.occurred_at,
  };
}

function createNodeReports({ get, all, run, refusal }) {
  const reportsOf = (woId) =>
    all('SELECT * FROM work_order_node_reports WHERE work_order_id = ? ORDER BY id', [woId]);

  /// What a report says, checked. Refuses anything the floor cannot mean.
  function read(input) {
    const state = String(input.state || '').trim().toLowerCase();
    if (!REPORT_STATES.includes(state)) {
      throw refusal(400, 'report_state_invalid', 'Say whether the stage is still working or done.');
    }
    const pieces = Number(input.pieces ?? 0);
    if (!Number.isSafeInteger(pieces) || pieces < 0) {
      throw refusal(400, 'quantity_invalid', 'Pieces is a whole number, 0 or more.');
    }
    if (state === 'done' && pieces < 1) {
      throw refusal(400, 'quantity_invalid', 'Say how many pieces are done.');
    }
    let weightMg = null;
    if (input.weightMg !== undefined && input.weightMg !== null && input.weightMg !== '') {
      weightMg = Number(input.weightMg);
      if (!Number.isSafeInteger(weightMg) || weightMg < 0) {
        throw refusal(400, 'weight_invalid', 'Weight is a number of kilograms, 0 or more.');
      }
    }
    const note = String(input.note || '').trim();
    if (note.length > NOTE_MAX) {
      throw refusal(400, 'note_too_long', `A note is at most ${NOTE_MAX} letters.`);
    }
    const source = String(input.source || 'desktop').trim().toLowerCase();
    if (!REPORT_SOURCES.includes(source)) {
      throw refusal(400, 'report_source_invalid', 'A report comes from the phone or the desktop.');
    }
    const requestKey = input.requestKey ? String(input.requestKey).trim().slice(0, 100) : null;
    return {
      state, pieces, weightMg, note, source, requestKey,
      photoKey: String(input.photoKey || '').trim().slice(0, 500),
    };
  }

  /// Writes one report on [nodeKey] of [job]. Sent twice with the same
  /// [requestKey], it is written once: the second answers null.
  async function add(job, nodeKey, pass, said, { actorUserId = null, stamp, occurredAt }) {
    if (said.requestKey) {
      const seen = await get('SELECT id FROM work_order_node_reports WHERE request_key = ?', [said.requestKey]);
      if (seen) return null;
    }
    const at = Date.parse(occurredAt || '');
    const occurred = Number.isFinite(at) && at < Date.parse(stamp) ? new Date(at).toISOString() : stamp;
    const written = await run(
      `INSERT INTO work_order_node_reports
         (work_order_id, node_key, pass, state, pieces, weight_mg, note, photo_key, source, request_key,
          created_by, occurred_at, recorded_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [
        job.id, nodeKey, pass, said.state, said.pieces, said.weightMg, said.note, said.photoKey, said.source,
        said.requestKey, actorUserId, occurred, stamp,
      ],
    );
    return { id: Number(written.lastID ?? written.lastInsertRowid), occurredAt: occurred };
  }

  return { reportsOf, read, add };
}

module.exports = { createNodeReports, rowToReportDto, REPORT_STATES, REPORT_SOURCES };
