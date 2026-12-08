'use strict';

const F = require('../../kernel/fields');

// ---------------------------------------------------------------------------
// The action centre — what the module offers at the kernel desk.
//
//   offered to users
//     action_center.trash.list · .trash.restore
//     action_center.deleteRequests.list · .create · .approve · .reject · .export
//     action_center.issues
//     action_center.importProblems.record · .list · .dismiss · .dismissAll
//
// WHO MAY ASK is what stood in front of each route. The trash and the issue
// scan are gated as the action centre. Delete requests are not: their paths
// are left out of the module gate, so reviewing them asks for
// `delete_requests.review`, approving or rejecting one also has to pass the old
// write gate, and anyone signed in may ask for a deletion.
//
// Approving a request deletes the record by asking the module that owns it
// (see the deleters in server.js): the action centre holds no other module's
// delete logic.
// ---------------------------------------------------------------------------

const { runMoved } = require('../../kernel/desk-kit');

// What the old write gate asks of a POST to a path no module claims.
const OLD_WRITE_GATE = {
  anyRole: ['super_admin', 'admin'],
  anyPermission: ['config.write', 'inventory.update'],
};

// Import problems: who may file them is whoever may import (create) clients or
// vendors; the route in front says which.
const IMPORT_KINDS = new Set(['clients', 'vendors']);
const MAX_PROBLEMS_PER_FILE = 5000;

function problemRow(row) {
  return {
    id: row.id,
    kind: row.kind,
    fileName: row.file_name || '',
    rowNumber: row.row_number,
    partyName: row.party_name || '',
    error: row.error || '',
    createdAt: row.created_at,
  };
}

module.exports = function actionCenterOperations({ work, run, all = null }) {
  return {
    'action_center.users.forget': {
      internal: true,
      joinsCallerTransaction: true,
      summary: 'A login account is being deleted: its delete requests go, and reviews it made lose their reviewer.',
      input: { fields: { userId: F.int } },
      run: async (input) => {
        await run('UPDATE delete_requests SET reviewed_by_user_id = NULL WHERE reviewed_by_user_id = ?', [input.userId]);
        await run('DELETE FROM delete_requests WHERE requested_by_user_id = ?', [input.userId]);
        return { ok: true };
      },
    },

    'action_center.trash.list': {
      permission: 'action_center.read',
      summary: 'What is in the trash.',
      input: { fields: { query: F.obj({ tableName: F.text }), data: F.none } },
      run: (input, ctx) => runMoved(work.listTrash, ctx, { query: input.query || {}, body: input.data }),
    },

    'action_center.trash.restore': {
      permission: 'action_center.create',
      summary: 'Put a trashed record back.',
      input: { fields: { query: F.none, data: F.obj({ tableName: F.text, recordId: { type: 'any' } }) } },
      run: (input, ctx) => runMoved(work.restoreTrash, ctx, { query: input.query || {}, body: input.data }),
    },

    'action_center.deleteRequests.list': {
      permission: 'delete_requests.review',
      summary: 'The delete requests waiting for review, and the reviewed ones.',
      input: { fields: { query: F.obj({ status: F.text, limit: F.int, offset: F.int, page: F.int }), data: F.none } },
      run: (input, ctx) => runMoved(work.listDeleteRequests, ctx, { query: input.query || {}, body: input.data }),
    },

    'action_center.deleteRequests.create': {
      access: 'signedIn',
      summary: 'Ask for a record to be deleted.',
      input: { fields: { query: F.none, data: F.obj({ entityType: F.text, entityId: { type: 'any' }, entityLabel: F.text, reason: F.text }) } },
      run: (input, ctx) => runMoved(work.createDeleteRequest, ctx, { query: input.query || {}, body: input.data }),
    },

    'action_center.deleteRequests.approve': {
      access: OLD_WRITE_GATE,
      permission: 'delete_requests.review',
      summary: 'Approve a delete request and delete the record.',
      input: { fields: { id: F.id, query: F.none, data: F.obj({ note: F.text }) } },
      run: (input, ctx) => runMoved(work.approveDeleteRequest, ctx, { params: { id: input.id }, query: input.query || {}, body: input.data }),
    },

    'action_center.deleteRequests.reject': {
      access: OLD_WRITE_GATE,
      permission: 'delete_requests.review',
      summary: 'Reject a delete request.',
      input: { fields: { id: F.id, query: F.none, data: F.obj({ note: F.text }) } },
      run: (input, ctx) => runMoved(work.rejectDeleteRequest, ctx, { params: { id: input.id }, query: input.query || {}, body: input.data }),
    },

    'action_center.deleteRequests.export': {
      permission: 'delete_requests.review',
      summary: 'Every delete request, as a CSV file.',
      input: { fields: { query: F.none, data: F.none } },
      run: (input, ctx) => runMoved(work.exportDeleteRequests, ctx, { query: input.query || {}, body: input.data }),
    },

    'action_center.issues': {
      permission: 'action_center.read',
      summary: 'References to records that are gone: an order naming a deleted client, an item in a deleted group.',
      input: { fields: { query: F.none, data: F.none } },
      run: (input, ctx) => runMoved(work.integrityIssues, ctx, { query: input.query || {}, body: input.data }),
    },
    'action_center.importProblems.record': {
      access: { anyRole: ['super_admin', 'admin'], anyPermission: ['clients.create', 'vendors.create'] },
      summary: 'Rows of an imported client or vendor file that could not be saved, for the Action Center.',
      input: {
        fields: {
          kind: F.key,
          fileName: F.text,
          problems: F.list(F.obj({ rowNumber: F.int, partyName: F.text, error: F.text })),
        },
      },
      run: async (input, ctx) => {
        if (!IMPORT_KINDS.has(input.kind)) {
          return { ok: false, status: 400, code: 'kind_unknown', error: 'Import problems are kept for clients and vendors.' };
        }
        const problems = (input.problems || []).slice(0, MAX_PROBLEMS_PER_FILE);
        const userId = ctx && ctx.actor && ctx.actor.kind === 'user' ? (ctx.actor.user && ctx.actor.user.id) || null : null;
        const now = new Date().toISOString();
        const fileName = String(input.fileName || '').slice(0, 300);
        for (const problem of problems) {
          await run(
            `INSERT INTO import_problems (kind, file_name, row_number, party_name, error, created_by_user_id, created_at)
             VALUES (?, ?, ?, ?, ?, ?, ?)`,
            [
              input.kind,
              fileName,
              Number.isInteger(problem.rowNumber) ? problem.rowNumber : null,
              String(problem.partyName || '').slice(0, 300),
              String(problem.error || '').slice(0, 1000) || 'Could not be saved.',
              userId,
              now,
            ],
          );
        }
        return { ok: true, recorded: problems.length };
      },
    },

    'action_center.importProblems.list': {
      permission: 'action_center.read',
      summary: 'Rows of imported files that could not be saved, newest first.',
      input: { fields: { query: F.none, data: F.none } },
      run: async () => {
        const rows = await all(
          'SELECT * FROM import_problems ORDER BY created_at DESC, id ASC LIMIT 5000',
        );
        return { ok: true, problems: rows.map(problemRow) };
      },
    },

    'action_center.importProblems.dismiss': {
      permission: 'action_center.delete',
      summary: 'Put away one import problem once it has been dealt with.',
      input: { fields: { id: F.id } },
      run: async (input) => {
        await run('DELETE FROM import_problems WHERE id = ?', [input.id]);
        return { ok: true };
      },
    },

    'action_center.importProblems.dismissAll': {
      permission: 'action_center.delete',
      summary: 'Put away every import problem.',
      input: { fields: { query: F.none, data: F.none } },
      run: async () => {
        await run('DELETE FROM import_problems');
        return { ok: true };
      },
    },
  };
};
