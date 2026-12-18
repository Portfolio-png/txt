'use strict';

// ---------------------------------------------------------------------------
// Part codes beyond the save: the letters a die takes from its part, and the
// one renumbering of the parts that predate the rule (owner, 2026-12-18;
// Docs/architecture/20-part-and-die-codes.md).
//
// The rule itself — letters, a dash, the part's own number — is in
// part-identity.js, and a save gives it (save.js).
// ---------------------------------------------------------------------------

const {
  groupLineage,
  partTrunkLetters,
  partCodeLetters,
  partCodeFor,
  propertyCodeFor,
  isAutomaticPartCode,
  lettersOfOldPartCode,
} = require('./part-identity');

/// The lineage split the way a code reads it: groups, then the set.
async function lineageNames(groupId, { get }) {
  const lineage = await groupLineage(groupId, { get });
  return {
    groupName: lineage.slice(0, -1).join(' '),
    setName: lineage.length ? lineage[lineage.length - 1] : '',
  };
}

/// One code per top-level property, in the order they were declared: the
/// shop's own Code on its value, else propertyCodeFor — as a save reads them.
async function valueCodesOfItem(itemId, { all }) {
  const nodes = await all(
    `SELECT id, parent_node_id, kind, name, code, position FROM item_variation_nodes
      WHERE item_id = ? AND is_archived = 0
      ORDER BY position ASC, id ASC`,
    [itemId],
  );
  const codes = [];
  for (const property of nodes) {
    if (property.parent_node_id != null || property.kind !== 'property') continue;
    const value = nodes.find((node) => Number(node.parent_node_id) === Number(property.id));
    if (!value) continue;
    const code = String(value.code || '').trim() || propertyCodeFor(value.name);
    if (code) codes.push(code);
  }
  return codes;
}

/// Every code an item has been known by: its own first, then the old ones.
async function codesOfItem(row, { all }) {
  const former = await all(
    'SELECT code FROM item_former_codes WHERE item_id = ? ORDER BY replaced_at ASC, code ASC',
    [row.id],
  );
  return [row.part_code, ...former.map((entry) => entry.code)]
    .map((code) => String(code || '').trim().toUpperCase())
    .filter(Boolean);
}

/// The part a die is made for, found by its id or by a code it has had.
async function findPart({ itemId, partCode }, { get }) {
  if (Number(itemId) > 0) {
    const row = await get('SELECT id, name, group_id, part_code FROM items WHERE id = ?', [Number(itemId)]);
    if (row) return row;
  }
  const code = String(partCode || '').trim().toUpperCase();
  if (!code || code.endsWith('…')) return null;
  return (
    (await get(
      `SELECT id, name, group_id, part_code FROM items
        WHERE part_code = ? COLLATE NOCASE ORDER BY id ASC LIMIT 1`,
      [code],
    )) ||
    (await get(
      `SELECT items.id, items.name, items.group_id, items.part_code
         FROM item_former_codes JOIN items ON items.id = item_former_codes.item_id
        WHERE item_former_codes.code = ? COLLATE NOCASE ORDER BY items.id ASC LIMIT 1`,
      [code],
    ))
  );
}

/// The letters a die takes from [row]: the part's own, without properties.
async function dieLettersOf(row, { get }) {
  if (!row) return '';
  return partTrunkLetters({ ...(await lineageNames(row.group_id, { get })), itemName: row.name });
}

function createCodes({ get, all, run }) {
  /// What a die made for this part is called: the part's letters and every
  /// code the part has had (an old die code was built from one of them).
  async function codeLettersFor({ itemId, partCode }) {
    const row = await findPart({ itemId, partCode }, { get });
    if (!row) return { letters: '', itemId: null, partCodes: [] };
    return {
      letters: await dieLettersOf(row, { get }),
      itemId: Number(row.id),
      partCodes: await codesOfItem(row, { all }),
    };
  }

  /// The parts each die is made for, first linked first.
  async function partsForDies(dieIds) {
    const ids = [...new Set((dieIds || []).map(Number).filter((id) => Number.isInteger(id) && id > 0))];
    const rows = [];
    for (const dieId of ids) {
      const parts = await all(
        `SELECT items.id, items.name, items.group_id, items.part_code
           FROM item_dies JOIN items ON items.id = item_dies.item_id
          WHERE item_dies.die_id = ?
          ORDER BY item_dies.created_at ASC, items.id ASC`,
        [dieId],
      );
      const partCodes = [];
      for (const part of parts) partCodes.push(...(await codesOfItem(part, { all })));
      rows.push({
        dieId,
        itemId: parts.length ? Number(parts[0].id) : null,
        letters: parts.length ? await dieLettersOf(parts[0], { get }) : '',
        partCodes,
      });
    }
    return rows;
  }

  /// Gives every part whose code is blank or in the old automatic shape the
  /// new code; the old one is kept as a former code. A code typed by hand
  /// stays. Returns what changed, for the history the caller writes.
  ///
  /// The letters of an old automatic code are kept as they were (SADPB2248
  /// → SADPB22-1234): that is what people already read off the drawings.
  async function renumberParts(at) {
    const rows = await all('SELECT id, name, group_id, part_no, part_no_suffix, part_code FROM items ORDER BY id ASC');
    const changes = [];
    for (const row of rows) {
      const old = String(row.part_code || '').trim().toUpperCase();
      const numbers = [{ partNo: row.part_no, partNoSuffix: row.part_no_suffix }];
      if (old && !isAutomaticPartCode(old, numbers)) continue;
      const letters = old
        ? lettersOfOldPartCode(old, row.part_no, row.part_no_suffix)
        : partCodeLetters({
          ...(await lineageNames(row.group_id, { get })),
          itemName: row.name,
          valueCodes: await valueCodesOfItem(row.id, { all }),
        });
      const code = partCodeFor(letters, row.id);
      if (!code || code === old) continue;
      if (old) {
        await run(
          'INSERT OR IGNORE INTO item_former_codes (item_id, code, replaced_at) VALUES (?, ?, ?)',
          [row.id, old, at],
        );
      }
      await run('UPDATE items SET part_code = ?, updated_at = ? WHERE id = ?', [code, at, row.id]);
      changes.push({ id: Number(row.id), name: row.name || '', from: old, to: code });
    }
    return changes;
  }

  return { codeLettersFor, partsForDies, renumberParts };
}

module.exports = { createCodes, dieLettersOf, findPart };
