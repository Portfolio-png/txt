'use strict';

// ---------------------------------------------------------------------------
// The customer's own files on an order, kept as they came, and the sections
// the shop keeps them in (owner, 2026-12-15: "will create 3D files, 2D files,
// and G code as 3 sections, and he can add these files there").
//
// A section belongs to the shop, not to one order, as a vendor group does.
// Deleting one retires it: an order already taken still finds its files under
// the name they were put in. A file belongs to its order, not to a part; a
// part keeps its own 3D file on its job.
// ---------------------------------------------------------------------------

/// What a shop starts with.
const DEFAULT_SECTIONS = Object.freeze(['3D files', '2D files', 'G code']);
const MAX_FILES = 200;

/// A file picked without a connection goes by a name only that computer
/// knows until it is stored (the app's OutboxSyncEngine.localFileKey).
const isStored = (key) => !String(key || '').startsWith('paper-file');

function createOrderFiles({ get, all, run, refusal, now }) {
  const sectionDto = (row) => ({ id: Number(row.id), name: row.name });

  async function add(name) {
    const { lastID } = await run(
      `INSERT INTO order_file_sections (name, position, created_at)
       VALUES (?, (SELECT COALESCE(MAX(position), 0) + 1 FROM order_file_sections), ?)`,
      [name, now()],
    );
    return { id: Number(lastID), name };
  }

  /// The sections in the order they were made. A shop that has never had one
  /// is given the usual three; one that deleted them is not.
  async function listSections() {
    if (!(await get('SELECT id FROM order_file_sections LIMIT 1'))) {
      for (const name of DEFAULT_SECTIONS) {
        await run(
          `INSERT OR IGNORE INTO order_file_sections (name, position, created_at)
           VALUES (?, (SELECT COALESCE(MAX(position), 0) + 1 FROM order_file_sections), ?)`,
          [name, now()],
        );
      }
    }
    const rows = await all('SELECT * FROM order_file_sections WHERE retired_at IS NULL ORDER BY position, id');
    return rows.map(sectionDto);
  }

  function readName(rawName) {
    const name = String(rawName || '').trim().replace(/\s+/g, ' ');
    if (!name) throw refusal(400, 'section_name_required', 'A folder needs a name.');
    if (name.length > 40) throw refusal(400, 'section_name_long', 'Keep a folder name under 40 characters.');
    return name;
  }

  async function createSection(rawName) {
    const name = readName(rawName);
    await listSections();
    const same = await get('SELECT * FROM order_file_sections WHERE name = ? COLLATE NOCASE', [name]);
    if (!same) return add(name);
    if (!same.retired_at) {
      throw refusal(409, 'section_exists', `There is already a folder called "${same.name}".`);
    }
    // Deleted before and wanted again: the same one, at the end.
    await run(
      `UPDATE order_file_sections
          SET name = ?, retired_at = NULL, position = (SELECT MAX(position) + 1 FROM order_file_sections)
        WHERE id = ?`,
      [name, same.id],
    );
    return { id: Number(same.id), name };
  }

  async function sectionThere(id) {
    const row = await get('SELECT * FROM order_file_sections WHERE id = ? AND retired_at IS NULL', [Number(id)]);
    if (!row) throw refusal(404, 'section_not_found', 'That folder is not there any more.');
    return row;
  }

  /// Called something else from now on, for the orders that have files in it
  /// too.
  async function renameSection(id, rawName) {
    const row = await sectionThere(id);
    const name = readName(rawName);
    const same = await get(
      'SELECT * FROM order_file_sections WHERE name = ? COLLATE NOCASE AND id <> ?', [name, row.id],
    );
    if (same) {
      throw refusal(409, 'section_exists', same.retired_at
        ? `A deleted folder was called "${same.name}", and older orders still use it. Create it again, or choose another name.`
        : `There is already a folder called "${same.name}".`);
    }
    await run('UPDATE order_file_sections SET name = ? WHERE id = ?', [name, row.id]);
    return { id: Number(row.id), name };
  }

  async function deleteSection(id) {
    const row = await sectionThere(id);
    await run('UPDATE order_file_sections SET retired_at = ? WHERE id = ?', [now(), row.id]);
    return sectionDto(row);
  }

  /// The files of an order being taken in, checked before anything is made.
  async function read(raw) {
    if (raw === undefined || raw === null) return [];
    if (!Array.isArray(raw)) throw refusal(400, 'files_invalid', 'The files are a list.');
    if (raw.length > MAX_FILES) throw refusal(400, 'too_many_files', `An order holds at most ${MAX_FILES} files.`);
    const files = [];
    for (const one of raw) {
      const fileKey = String(one?.fileKey || '').trim();
      const fileName = String(one?.fileName || '').trim();
      if (!fileKey || !fileName) throw refusal(400, 'file_invalid', 'A file of this order has no name.');
      if (!isStored(fileKey)) {
        throw refusal(409, 'file_not_stored', `${fileName} has not reached the server yet. Save again in a moment.`);
      }
      const size = Number(one.sizeBytes ?? 0);
      if (!Number.isSafeInteger(size) || size < 0) {
        throw refusal(400, 'file_invalid', `The size of ${fileName} is not a number of bytes.`);
      }
      // A section deleted while the order was being written still holds what
      // was put in it.
      const section = await get('SELECT id FROM order_file_sections WHERE id = ?', [Number(one.sectionId) || 0]);
      if (!section) throw refusal(400, 'section_not_found', `The folder of ${fileName} is not there any more.`);
      files.push({ sectionId: section.id, fileKey, fileName, size });
    }
    return files;
  }

  async function attach(orderNo, files, { actorUserId = null } = {}) {
    const stamp = now();
    for (const file of files) {
      await run(
        `INSERT INTO order_files (order_no, section_id, file_key, file_name, size_bytes, created_by, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?)`,
        [orderNo, file.sectionId, file.fileKey, file.fileName, file.size, actorUserId, stamp],
      );
    }
  }

  const EXTENSION = /\.[^.\s]+$/;

  /// Gives a file of an order another name. What kind of file it is stays: the
  /// extension it came with is put back when it was left off or changed.
  /// More of the customer's files, for an order already taken.
  async function addTo(orderNo, raw, { actorUserId = null } = {}) {
    const no = String(orderNo || '').trim();
    const taken = no && (await get('SELECT 1 FROM work_orders WHERE order_no = ? LIMIT 1', [no]));
    if (!taken) throw refusal(404, 'order_not_found', 'That order is not there any more.');
    const files = await read(raw);
    const had = await get('SELECT COUNT(*) AS n FROM order_files WHERE order_no = ?', [no]);
    if (Number(had.n) + files.length > MAX_FILES) {
      throw refusal(400, 'too_many_files', `An order holds at most ${MAX_FILES} files.`);
    }
    for (const file of files) {
      const same = await get(
        'SELECT 1 FROM order_files WHERE order_no = ? AND section_id = ? AND file_name = ? COLLATE NOCASE',
        [no, file.sectionId, file.fileName],
      );
      if (same) throw refusal(409, 'file_exists', `${file.fileName} is in that folder already.`);
    }
    await attach(no, files, { actorUserId });
    return filesOf(no);
  }

  async function renameFile(id, rawName) {
    const row = await get('SELECT * FROM order_files WHERE id = ?', [Number(id) || 0]);
    if (!row) throw refusal(404, 'file_not_found', 'That file is not there any more.');
    const ext = EXTENSION.exec(row.file_name)?.[0] || '';
    let stem = String(rawName || '').trim().replace(/\s+/g, ' ');
    if (ext && stem.toLowerCase().endsWith(ext.toLowerCase())) stem = stem.slice(0, -ext.length).trim();
    if (!stem) throw refusal(400, 'file_name_required', 'A file needs a name.');
    const name = `${stem}${ext}`;
    if (name.length > 200) throw refusal(400, 'file_name_long', 'Keep a file name under 200 characters.');
    const same = await get(
      `SELECT id FROM order_files
        WHERE order_no = ? AND section_id = ? AND file_name = ? COLLATE NOCASE AND id <> ?`,
      [row.order_no, row.section_id, name, row.id],
    );
    if (same) throw refusal(409, 'file_exists', `${name} is in that folder already.`);
    await run('UPDATE order_files SET file_name = ? WHERE id = ?', [name, row.id]);
    return { id: Number(row.id), fileName: name };
  }

  async function filesOf(orderNo) {
    const rows = await all(
      `SELECT f.*, s.name AS section_name
         FROM order_files f JOIN order_file_sections s ON s.id = f.section_id
        WHERE f.order_no = ?
        ORDER BY s.position, s.id, f.id`,
      [String(orderNo || '').trim()],
    );
    return rows.map((row) => ({
      id: Number(row.id),
      sectionId: Number(row.section_id),
      sectionName: row.section_name,
      fileKey: row.file_key,
      fileName: row.file_name,
      sizeBytes: Number(row.size_bytes),
      createdAt: row.created_at,
    }));
  }

  /// The order is gone, and its number may be given to another.
  const forget = (orderNo) => run('DELETE FROM order_files WHERE order_no = ?', [String(orderNo || '')]);

  return {
    listSections, createSection, renameSection, deleteSection, read, attach, addTo, renameFile, filesOf, forget,
  };
}

module.exports = { createOrderFiles, isStored };
