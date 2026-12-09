'use strict';

const { readAddressParts, addressPartsOf, ensureAddressColumns, writeAddressParts, addressLine } = require('../../kernel/address-parts');

const { normalizePartyValue, normalizeGstNumber, normalizeAddressForMatch } = require('../parties/party-kit');

// ---------------------------------------------------------------------------
// The vendor master: reading it, shaping it for the wire, and the one save.
//
// Takes only {get, all, run, logChange} plus the challans port. A vendor's
// usage_count is the number of challans naming it; that table belongs to the
// challans module, so the count comes through `challans`, not from a join here.
// ---------------------------------------------------------------------------

function rowToVendorDto(row) {
  if (!row) {
    return null;
  }

  return {
    id: row.id,
    name: row.name || '',
    alias: row.alias || '',
    gstNumber: row.gst_number || '',
    address: row.address || '',
    addressParts: addressPartsOf(row),
    contactName: row.contact_name || '',
    phone: row.phone || '',
    email: row.email || '',
    logoUrl: row.logo_url || '',
    photoUrl: row.photo_url || '',
    isArchived: Boolean(row.is_archived),
    suppliesRawMaterial: Boolean(row.supplies_raw_material),
    doesOutsourcing: Boolean(row.does_outsourcing),
    vendorGroupId: row.vendor_group_id == null ? null : Number(row.vendor_group_id),
    usageCount: row.usage_count || 0,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

function createVendorService({ get, all, run, logChange, challans }) {
  async function getVendorRowById(id) {
    const row = await get('SELECT * FROM vendors WHERE id = ?', [id]);
    if (!row) {
      return row;
    }
    return { ...row, usage_count: await challans.vendorUsageCount(row.id) };
  }

  async function getVendorsWithUsage() {
    const rows = await all(`
      SELECT * FROM vendors
      ORDER BY is_archived ASC, LOWER(name) ASC, id ASC
    `);
    const usage = await challans.vendorUsageCounts();
    return rows.map((row) => ({ ...row, usage_count: usage.get(row.id) || 0 }));
  }

  /// A vendor already on file with this name, or with this GST number AT
  /// THIS ADDRESS: one GSTIN covers every works of a firm in the state, so
  /// the same GST elsewhere is another place of the same supplier (owner,
  /// 2026-12-08), not a repeat.
  async function findVendorDuplicate({ name, gstNumber = '', address = '', excludeId = null }) {
    const rows = await all('SELECT id, name, gst_number, address FROM vendors');
    const normalizedName = normalizePartyValue(name);
    const normalizedGst = normalizeGstNumber(gstNumber);
    const normalizedAddress = normalizeAddressForMatch(address);
    return rows.find((row) => {
      if (excludeId != null && row.id === excludeId) {
        return false;
      }
      const sameName = normalizePartyValue(row.name) === normalizedName;
      const sameGstHere =
        Boolean(normalizedGst) &&
        normalizeGstNumber(row.gst_number || '') === normalizedGst &&
        normalizeAddressForMatch(row.address) === normalizedAddress;
      return sameName || sameGstHere;
    }) || null;
  }

  async function saveVendor({
    name,
    alias = '',
    gstNumber = '',
    address = '',
    contactName = '',
    phone = '',
    email = '',
    // Absent keeps what is stored (the update reads it below); '' clears.
    logoUrl,
    photoUrl,
    // What the vendor is for. Absent (or null) on an update keeps what is
    // stored; on a create it is false.
    suppliesRawMaterial,
    doesOutsourcing,
    // The address in its parts; absent keeps them (2026-12-01).
    addressParts,
    // The vendor group (2026-12-02). Absent keeps what is stored; null
    // takes the vendor out of its group.
    vendorGroupId,
    id = null,
  }) {
    const readParts = readAddressParts(addressParts);
    if (readParts.refusal) {
      const error = new Error(readParts.refusal);
      error.statusCode = 400;
      throw error;
    }
    const trimmedName = String(name || '').trim();
    const trimmedAlias = String(alias || '').trim();
    const trimmedAddress = String(address || '').trim();
    const trimmedContactName = String(contactName || '').trim();
    const trimmedPhone = String(phone || '').trim();
    const trimmedEmail = String(email || '').trim();
    const trimmedGstNumber = normalizeGstNumber(gstNumber);
    if (!trimmedName) {
      const error = new Error('Vendor name is required.');
      error.statusCode = 400;
      throw error;
    }

    let groupId;
    if (vendorGroupId !== undefined && vendorGroupId !== null) {
      groupId = Number(vendorGroupId);
      const group = Number.isInteger(groupId) && groupId > 0
        ? await get('SELECT id FROM vendor_groups WHERE id = ?', [groupId])
        : null;
      if (!group) {
        const error = new Error('That vendor group does not exist any more.');
        error.statusCode = 400;
        throw error;
      }
    } else if (vendorGroupId === null) {
      groupId = null;
    }

    const duplicate = await findVendorDuplicate({
      name: trimmedName,
      gstNumber: trimmedGstNumber,
      address: readParts.parts ? addressLine(readParts.parts) : trimmedAddress,
      excludeId: id,
    });
    if (duplicate) {
      const sameName = normalizePartyValue(duplicate.name) === normalizePartyValue(trimmedName);
      const error = new Error(sameName
        ? 'A vendor with the same name already exists.'
        : 'A vendor with the same GST number at the same address already exists.');
      error.statusCode = 409;
      throw error;
    }

    const now = new Date().toISOString();
    if (id == null) {
      const result = await run(
        `
        INSERT INTO vendors (
          name, alias, gst_number, address, contact_name, phone, email, logo_url, photo_url,
          supplies_raw_material, does_outsourcing, vendor_group_id, is_archived, created_at, updated_at
        )
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?)
        `,
        [
          trimmedName,
          trimmedAlias,
          trimmedGstNumber,
          trimmedAddress,
          trimmedContactName,
          trimmedPhone,
          trimmedEmail,
          String(logoUrl || '').trim(),
          String(photoUrl || '').trim(),
          suppliesRawMaterial ? 1 : 0,
          doesOutsourcing ? 1 : 0,
          groupId ?? null,
          now,
          now,
        ],
      );
      if (readParts.parts) await writeAddressParts({ run, all }, 'vendors', result.lastID, readParts.parts);
      await logChange('vendors', result.lastID, 'INSERT');
      if (groupId != null) await logChange('vendor_groups', groupId, 'UPDATE', { force: true });
      return getVendorRowById(result.lastID);
    }

    const existing = await getVendorRowById(id);
    if (!existing) {
      const error = new Error('Vendor not found.');
      error.statusCode = 404;
      throw error;
    }

    await run(
      `
      UPDATE vendors
      SET name = ?, alias = ?, gst_number = ?, address = ?, contact_name = ?, phone = ?, email = ?, logo_url = ?, photo_url = ?,
          supplies_raw_material = ?, does_outsourcing = ?, vendor_group_id = ?, updated_at = ?
      WHERE id = ?
      `,
      [
        trimmedName,
        trimmedAlias,
        trimmedGstNumber,
        trimmedAddress,
        trimmedContactName,
        trimmedPhone,
        trimmedEmail,
        logoUrl !== undefined ? String(logoUrl || '').trim() : (existing.logo_url || ''),
        photoUrl !== undefined ? String(photoUrl || '').trim() : (existing.photo_url || ''),
        suppliesRawMaterial == null ? (existing.supplies_raw_material ? 1 : 0) : (suppliesRawMaterial ? 1 : 0),
        doesOutsourcing == null ? (existing.does_outsourcing ? 1 : 0) : (doesOutsourcing ? 1 : 0),
        groupId === undefined ? (existing.vendor_group_id ?? null) : groupId,
        now,
        id,
      ],
    );
    if (readParts.parts) await writeAddressParts({ run, all }, 'vendors', id, readParts.parts);
    await logChange('vendors', id, 'UPDATE');
    if (groupId !== undefined && groupId !== (existing.vendor_group_id ?? null)) {
      if (existing.vendor_group_id != null) {
        await logChange('vendor_groups', existing.vendor_group_id, 'UPDATE', { force: true });
      }
      if (groupId != null) {
        await logChange('vendor_groups', groupId, 'UPDATE', { force: true });
      }
    }
    return getVendorRowById(id);
  }

  // --- Vendor groups ------------------------------------------------------

  function refuse(message, statusCode, code) {
    const error = new Error(message);
    error.statusCode = statusCode;
    if (code) error.code = code;
    return error;
  }

  function groupDto(row) {
    return {
      id: row.id,
      name: row.name,
      vendorCount: Number(row.vendor_count || 0),
      createdAt: row.created_at,
      updatedAt: row.updated_at,
    };
  }

  async function listVendorGroups() {
    const rows = await all(`
      SELECT g.*, (SELECT COUNT(*) FROM vendors v WHERE v.vendor_group_id = g.id) AS vendor_count
      FROM vendor_groups g
      ORDER BY LOWER(g.name) ASC, g.id ASC
    `);
    return rows.map(groupDto);
  }

  async function groupById(groupId) {
    const row = await get(`
      SELECT g.*, (SELECT COUNT(*) FROM vendors v WHERE v.vendor_group_id = g.id) AS vendor_count
      FROM vendor_groups g WHERE g.id = ?
    `, [groupId]);
    return row ? groupDto(row) : null;
  }

  async function checkGroupName(name, excludeId = null) {
    const trimmed = String(name || '').trim().replace(/\s+/g, ' ');
    if (!trimmed) throw refuse('A vendor group needs a name.', 400);
    const clash = await get(
      'SELECT id FROM vendor_groups WHERE name = ? COLLATE NOCASE AND id != ?',
      [trimmed, excludeId ?? -1],
    );
    if (clash) {
      const error = refuse(`There is already a vendor group called "${trimmed}".`, 409, 'vendor_group_exists');
      error.groupId = clash.id;
      throw error;
    }
    return trimmed;
  }

  async function createVendorGroup({ name }) {
    const trimmed = await checkGroupName(name);
    const now = new Date().toISOString();
    const result = await run(
      'INSERT INTO vendor_groups (name, created_at, updated_at) VALUES (?, ?, ?)',
      [trimmed, now, now],
    );
    return groupById(result.lastID);
  }

  async function renameVendorGroup({ id: groupId, name }) {
    const existing = await groupById(groupId);
    if (!existing) throw refuse('Vendor group not found.', 404);
    const trimmed = await checkGroupName(name, groupId);
    await run('UPDATE vendor_groups SET name = ?, updated_at = ? WHERE id = ?', [
      trimmed,
      new Date().toISOString(),
      groupId,
    ]);
    return groupById(groupId);
  }

  /// Deleting a group keeps its vendors: they go back to having none.
  async function deleteVendorGroup({ id: groupId }) {
    const existing = await groupById(groupId);
    if (!existing) throw refuse('Vendor group not found.', 404);
    const members = await all('SELECT id FROM vendors WHERE vendor_group_id = ?', [groupId]);
    const now = new Date().toISOString();
    await run('UPDATE vendors SET vendor_group_id = NULL, updated_at = ? WHERE vendor_group_id = ?', [now, groupId]);
    for (const member of members) await logChange('vendors', member.id, 'UPDATE');
    await run('DELETE FROM vendor_groups WHERE id = ?', [groupId]);
    return { group: existing, released: members.length };
  }

  /// Makes the group hold exactly [vendorIds] (owner, 2026-12-02: "give a list
  /// option to add vendors available or ungrouped to new group with +, X").
  /// A vendor added here leaves whatever group it was in; one taken out is in
  /// none. Only the group is written, never the rest of a vendor.
  async function setVendorGroupMembers({ id: groupId, vendorIds }) {
    const existing = await groupById(groupId);
    if (!existing) throw refuse('Vendor group not found.', 404);
    const wanted = [...new Set((vendorIds || []).map(Number))];
    if (wanted.some((v) => !Number.isInteger(v) || v <= 0)) {
      throw refuse('Vendor ids are whole numbers.', 400);
    }
    if (wanted.length > 0) {
      const found = await all(
        `SELECT id FROM vendors WHERE id IN (${wanted.map(() => '?').join(',')})`,
        wanted,
      );
      if (found.length !== wanted.length) {
        throw refuse('One of those vendors does not exist any more.', 400);
      }
    }
    const current = (await all('SELECT id FROM vendors WHERE vendor_group_id = ?', [groupId]))
      .map((row) => row.id);
    const adding = wanted.filter((v) => !current.includes(v));
    const removing = current.filter((v) => !wanted.includes(v));
    const now = new Date().toISOString();
    for (const vendorId of adding) {
      await run('UPDATE vendors SET vendor_group_id = ?, updated_at = ? WHERE id = ?', [groupId, now, vendorId]);
      await logChange('vendors', vendorId, 'UPDATE');
    }
    for (const vendorId of removing) {
      await run('UPDATE vendors SET vendor_group_id = NULL, updated_at = ? WHERE id = ?', [now, vendorId]);
      await logChange('vendors', vendorId, 'UPDATE');
    }
    if (adding.length > 0 || removing.length > 0) {
      await logChange('vendor_groups', groupId, 'UPDATE', { force: true });
    }
    return { group: await groupById(groupId), added: adding.length, removed: removing.length };
  }

  return {
    setVendorGroupMembers,
    listVendorGroups,
    createVendorGroup,
    renameVendorGroup,
    deleteVendorGroup,
    rowToVendorDto,
    getVendorRowById,
    getVendorsWithUsage,
    findVendorDuplicate,
    saveVendor,
  };
}

module.exports = { createVendorService, rowToVendorDto };
