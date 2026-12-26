'use strict';

// ---------------------------------------------------------------------------
// The owner's notes on a stage of an order (owner, 2026-12-26; skill
// cnc-owner-manager §0.5). The owner watches production from his phone and
// may leave a note on a node; it shows on the manager's phone and in the
// PC's What happened. A note never carries pieces or weight: those come only
// from a report. Rows are only added; a wrong note is followed by another.
// ---------------------------------------------------------------------------

const NOTE_MAX = 2000;

function createNodeNotes({ get, all, run, refusal }) {
  const notesOf = (woId) =>
    all('SELECT * FROM work_order_node_notes WHERE work_order_id = ? ORDER BY id', [woId]);

  /// What a note says, checked.
  function read(input) {
    const text = String(input?.text ?? '').trim();
    if (!text) throw refusal(400, 'note_empty', 'Write the note.');
    if (text.length > NOTE_MAX) {
      throw refusal(400, 'note_too_long', `A note is at most ${NOTE_MAX} letters.`);
    }
    const nodeKey = String(input?.nodeKey ?? '').trim();
    if (!nodeKey) throw refusal(400, 'node_key_required', 'Say which stage the note is on.');
    const pass = Number(input?.pass ?? 0);
    if (!Number.isSafeInteger(pass) || pass < 0) {
      throw refusal(400, 'pass_invalid', 'A rework pass is a whole number, 0 or more.');
    }
    const requestKey = input?.requestKey ? String(input.requestKey).trim().slice(0, 100) : null;
    return { text, nodeKey, pass, requestKey };
  }

  /// Writes one note. Sent twice with the same request key, it is written
  /// once: the second answers null.
  async function add(job, said, { actorUserId = null, stamp, occurredAt }) {
    if (said.requestKey) {
      const seen = await get('SELECT id FROM work_order_node_notes WHERE request_key = ?', [said.requestKey]);
      if (seen) return null;
    }
    const at = Date.parse(occurredAt || '');
    const occurred = Number.isFinite(at) && at < Date.parse(stamp) ? new Date(at).toISOString() : stamp;
    const written = await run(
      `INSERT INTO work_order_node_notes
         (work_order_id, node_key, pass, text, request_key, created_by, occurred_at, recorded_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
      [job.id, said.nodeKey, said.pass, said.text, said.requestKey, actorUserId, occurred, stamp],
    );
    return { id: Number(written.lastID ?? written.lastInsertRowid), occurredAt: occurred };
  }

  return { notesOf, read, add };
}

module.exports = { createNodeNotes, NOTE_MAX };
