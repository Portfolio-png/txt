'use strict';

// ---------------------------------------------------------------------------
// The benches work is done at by hand (owner, 2026-12-15: "second is
// assigning a bench"): deburring, inspection, packing. A bench is a name, made
// where it is needed. It is not a machine: it holds no pieces, it runs no
// program and it has no hours.
//
// Deleting one retires it. A job keeps the bench's name as it was when the
// order was taken.
// ---------------------------------------------------------------------------

function createBenches({ get, all, run, refusal, now }) {
  const dto = (row) => ({ id: Number(row.id), name: row.name });

  const there = (id) => get('SELECT * FROM work_benches WHERE id = ? AND retired_at IS NULL', [Number(id) || 0]);

  const list = async () =>
    (await all('SELECT * FROM work_benches WHERE retired_at IS NULL ORDER BY name COLLATE NOCASE')).map(dto);

  async function create(rawName) {
    const name = String(rawName || '').trim().replace(/\s+/g, ' ');
    if (!name) throw refusal(400, 'bench_name_required', 'A bench needs a name.');
    if (name.length > 40) throw refusal(400, 'bench_name_long', 'Keep a bench name under 40 characters.');
    const same = await get('SELECT * FROM work_benches WHERE name = ? COLLATE NOCASE', [name]);
    if (same && !same.retired_at) {
      throw refusal(409, 'bench_exists', `There is already a bench called "${same.name}".`);
    }
    if (same) {
      await run('UPDATE work_benches SET name = ?, retired_at = NULL WHERE id = ?', [name, same.id]);
      return { id: Number(same.id), name };
    }
    const { lastID } = await run('INSERT INTO work_benches (name, created_at) VALUES (?, ?)', [name, now()]);
    return { id: Number(lastID), name };
  }

  async function remove(id) {
    const row = await there(id);
    if (!row) throw refusal(404, 'bench_not_found', 'That bench is not there any more.');
    await run('UPDATE work_benches SET retired_at = ? WHERE id = ?', [now(), row.id]);
    return dto(row);
  }

  return { there, list, create, remove };
}

module.exports = { createBenches };
