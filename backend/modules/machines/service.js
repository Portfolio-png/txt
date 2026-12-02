'use strict';

const { readAddressParts, addressPartsOf, writeAddressParts, addressLine } = require('../../kernel/address-parts');

const { MACHINE_TEXT_FIELDS, FEEDER_SIZE } = require('./schema');
const {
  buildMachineNo,
  nextMachineNo,
  nextFreeMachineNo,
} = require('./machine-identity');

// ---------------------------------------------------------------------------
// The machine master: reading it, shaping it for the wire, and the one upsert.
//
// Takes {get, all, run, parseJson}. Orders' production report and trace also
// shape machines for the wire, so rowToMachineDto is exported for them rather
// than copied; they hand it a row they have already read.
//
// saveMachine does not know about HTTP. It either returns what it saved, or a
// `refusal` ({status, body}) for the cases the caller has to answer with
// something other than a 500: a machine that is not there, a capacity kind that
// is not one, a machine number somebody already holds.
// ---------------------------------------------------------------------------

const MACHINE_CONTACT_ADDRESS = { prefix: 'machine_contact_address_', lineColumn: 'machine_contact_address' };

// A contact's numbers, emails and addresses (owner, 2026-12-02: "there can be
// multiple mobile numbers, email, address for machine contact"). Each list is
// kept whole in its JSON column; its FIRST entry is mirrored into the single
// column everything older reads.
const CONTACT_LIST_MAX = 10;
const EMAIL_SHAPE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

function parseList(json) {
  try {
    const value = JSON.parse(json || '[]');
    return Array.isArray(value) ? value : [];
  } catch (_) {
    return [];
  }
}

/// The list as the app should see it: what is stored, with the single
/// column's value first — an older app writes only that one, and the two must
/// not disagree.
function withFirst(list, first, key = (v) => String(v).toLowerCase()) {
  if (first == null || first === '' || (typeof first === 'object' && !addressLine(first))) return list;
  const k = key(first);
  return [first, ...list.filter((v) => key(v) !== k)];
}

/// Cleans a sent list of texts: trimmed, blanks and repeats dropped. A refusal
/// for a list that is not one, too long, or holding a bad email.
function readTextList(raw, { longest, email = false, noun }) {
  if (!Array.isArray(raw)) return { refusal: `${noun} must be a list.` };
  const seen = new Set();
  const out = [];
  for (const item of raw) {
    const text = item == null ? '' : String(item).trim().replace(/\s+/g, ' ');
    if (!text) continue;
    if (text.length > longest) return { refusal: `Keep each ${noun.toLowerCase()} under ${longest} characters.` };
    if (email && !EMAIL_SHAPE.test(text)) return { refusal: `"${text}" is not an email address.` };
    if (seen.has(text.toLowerCase())) continue;
    seen.add(text.toLowerCase());
    out.push(text);
  }
  if (out.length > CONTACT_LIST_MAX) return { refusal: `At most ${CONTACT_LIST_MAX} ${noun.toLowerCase()}.` };
  return { list: out };
}

function createMachineService({ get, all, run, parseJson, desk }) {
  function rowToMachineDto(r) {
    return {
      id: String(r.id),
      name: r.name,
      assetId: r.asset_id,
      barcode: r.barcode && r.barcode.length ? r.barcode : r.asset_id,
      primaryPhotoUrl: r.primary_photo_url,
      groupId: r.group_id,
      // The machine sheet (migrations/049). Null stays null: never read and
      // read as zero are different answers.
      machineMake: r.machine_make || '',
      manufacturedYear: r.manufactured_year == null ? null : Number(r.manufactured_year),
      // The date of manufacture, when it was picked as one ('YYYY-MM-DD').
      manufacturedOn: r.manufactured_on || null,
      // The motor's date of manufacture ('YYYY-MM-DD'), or null.
      motorMadeOn: r.motor_made_on || null,
      // A feeder's size: length and breadth, min and max, in whole
      // nanometres, and the unit they were typed in. Null where not given.
      ...Object.fromEntries(FEEDER_SIZE.map(([wire, column]) => [wire, r[column] == null ? null : Number(r[column])])),
      feedUnit: r.feed_unit || 'mm',
      feederMake: r.feeder_make || '',
      runningHours: r.running_hours == null ? null : Number(r.running_hours),
      strokesPerMinute:
        r.strokes_per_minute == null ? null : Number(r.strokes_per_minute),
      capacityKind: r.capacity_kind || '',
      capacityKgf: r.capacity_kgf == null ? null : Number(r.capacity_kgf),
      dieFeedType: r.die_feed_type || '',
      // Weight and motor, as typed (schema.js MACHINE_TEXT_FIELDS).
      ...Object.fromEntries(MACHINE_TEXT_FIELDS.map(([wire, col]) => [wire, r[col] || ''])),
      // The contact's address in its parts (2026-12-01).
      machineContactAddressParts: addressPartsOf(r, MACHINE_CONTACT_ADDRESS),
      // Every number, email and address the contact has (2026-12-02), the
      // single ones above first.
      machineContactPhones: withFirst(parseList(r.machine_contact_phones_json), r.machine_contact_phone || ''),
      machineContactEmails: withFirst(parseList(r.machine_contact_emails_json), r.machine_contact_email || ''),
      machineContactAddresses: withFirst(
        parseList(r.machine_contact_addresses_json),
        addressPartsOf(r, MACHINE_CONTACT_ADDRESS),
        (parts) => addressLine(parts || {}).toLowerCase(),
      ),
      makeModel: r.make_model,
      serialNumber: r.serial_number,
      location: r.location,
      installationDate: r.installation_date ? new Date(r.installation_date).toISOString() : null,
      status: r.status,
      reportOutputPerHour: r.report_output_per_hour,
      setupMinutes: r.setup_minutes,
      laborCount: r.labor_count,
      powerKw: r.power_kw,
      reportNotes: r.report_notes || '',
      customProperties: JSON.parse(r.custom_properties || '[]'),
      capabilities: parseJson(r.capabilities_json, []),
      createdAt: new Date(r.created_at).toISOString(),
      updatedAt: new Date(r.updated_at).toISOString(),
    };
  }

  /// The row as stored, or undefined.
  const getMachineRow = (id) => get('SELECT * FROM machines WHERE id = ?', [id]);

  /// Every machine as stored, for a report that keys them by id, number and name.
  const allMachineRows = () => all('SELECT * FROM machines');

  /// The machine a pipeline node names: nodes carry a machine number or a name.
  const getMachineRowByAssetOrName = (key) =>
    get('SELECT * FROM machines WHERE asset_id = ? OR name = ?', [key, key]);

  /// Deletes the row and nothing else: an approved delete request.
  const removeMachineRow = (id) => run('DELETE FROM machines WHERE id = ?', [id]);

  async function listMachines() {
    const rows = await all('SELECT * FROM machines ORDER BY created_at DESC');
    return rows.map(rowToMachineDto);
  }

  /// One machine as the wire shows it, or null.
  async function getMachine(id) {
    const r = await get('SELECT * FROM machines WHERE id = ?', [id]);
    return r ? rowToMachineDto(r) : null;
  }

  async function saveMachine(body) {
    const {
      id,
      name,
      assetId,
      barcode,
      primaryPhotoUrl,
      groupId,
      makeModel,
      serialNumber,
      location,
      installationDate,
      status,
      reportOutputPerHour,
      setupMinutes,
      laborCount,
      powerKw,
      reportNotes,
      customProperties,
      // What the machine can do (migrations/059). Absent keeps them.
      capabilities,
      // The machine sheet (migrations/049).
      machineMake,
      manufacturedYear,
      manufacturedOn,
      feederMake,
      runningHours,
      strokesPerMinute,
      capacityKind,
      capacityKgf,
      dieFeedType,
    } = body || {};

    const now = new Date().toISOString();
    // The id arrives as a number from the app (B69) and as a string from
    // older callers and the Dies / Machines screens; both must update.
    const idText = id === undefined || id === null ? '' : String(id).trim();
    const isUpdate = idText !== '' && !idText.startsWith('temp_') && Number.isFinite(Number(idText));
    const beforeRow = isUpdate
      ? await get('SELECT * FROM machines WHERE id = ?', [Number(id)])
      : null;
    if (isUpdate && !beforeRow) {
      return { refusal: { status: 404, body: { success: false, machine: null, error: 'Machine not found.' } } };
    }

    // Every field preserves what is stored when the caller does not mention
    // it. This route is an upsert that used to write every column from the
    // body, so the first save from the Machines screen after the wizard filled
    // in a maker would have blanked it — the same bug /api/dies had, and
    // already live here for the columns that were here before.
    const kept = (value, column, fallback = null) =>
      value !== undefined ? value : (beforeRow ? beforeRow[column] : fallback);
    const keptText = (value, column) => {
      const chosen = kept(value, column, '');
      return chosen === null || chosen === undefined ? '' : String(chosen);
    };
    const keptInt = (value, column) => {
      const chosen = kept(value, column);
      return chosen === null || chosen === undefined || chosen === '' ? null : Number(chosen);
    };

    const normalizedCapacityKind = String(keptText(capacityKind, 'capacity_kind')).trim();
    if (normalizedCapacityKind && !['rated', 'free_hand'].includes(normalizedCapacityKind)) {
      return {
        refusal: {
          status: 400,
          body: {
            success: false,
            machine: null,
            error: `"${normalizedCapacityKind}" is not a capacity kind.`,
          },
        },
      };
    }
    const normalizedGroupId = kept(groupId, 'group_id');

    // Derived from the machine's type before the timestamp fallback, so a
    // press is named after what it is rather than after the clock. The
    // fallback stays for a machine created with no type.
    let finalAssetId = String(assetId || '').trim();
    if (!finalAssetId && !isUpdate && normalizedGroupId) {
      const group = await desk.ask('items.groups.name', { id: Number(normalizedGroupId) });
      finalAssetId = buildMachineNo({
        groupName: group?.name || '',
        nextNumber: await nextMachineNo({ groupId: normalizedGroupId }, { get }),
      });
    }
    if (!finalAssetId) {
      finalAssetId = isUpdate ? String(beforeRow.asset_id) : `MACH-${Date.now()}`;
    }

    // Named before the index refuses it, so the message can say which machine
    // holds the number and the client can offer a free one. asset_id is unique
    // across the whole plant while the series is per type, so a clash is
    // expected traffic rather than an edge case.
    const clash = await get(
      'SELECT id, asset_id FROM machines WHERE UPPER(asset_id) = ? AND (? IS NULL OR id <> ?)',
      [finalAssetId.toUpperCase(), isUpdate ? Number(id) : null, isUpdate ? Number(id) : null],
    );
    if (clash) {
      const free = await nextFreeMachineNo(finalAssetId, {
        get,
        excludeId: isUpdate ? Number(id) : null,
      });
      return {
        refusal: {
          status: 409,
          body: {
            success: false,
            machine: null,
            code: 'machine_asset_id_duplicate',
            suggestedAssetId: free || null,
            error: free
              ? `Machine No "${finalAssetId}" is already used by machine #${clash.id}. Try "${free}".`
              : `Machine No "${finalAssetId}" is already used by machine #${clash.id}.`,
          },
        },
      };
    }

    // Machine barcode defaults to the asset tag when the client doesn't supply one.
    const keptBarcode = keptText(barcode, 'barcode').trim();
    const finalBarcode = keptBarcode !== '' ? keptBarcode : finalAssetId;

    // Once a photo is uploaded, the main photo's link belongs to the photo
    // store (it is rewritten as photos come and go). A save carries the link
    // its form opened with — empty for a machine whose photo was added after
    // — and used to write it back over the new one (2026-12-01: "a photo was
    // added but it didn't show up on the card").
    // The uploads are the kernel's: asked at the desk, not read here.
    const photoOwnedByStore = isUpdate
      ? Number(
          (await desk.ask('assets.primaryFor', { entityType: 'machine', entityId: Number(idText) }))
            .row?.is_primary || 0,
        ) === 1
      : false;

    const columns = [
      keptText(name, 'name'),
      finalAssetId,
      finalBarcode,
      kept(photoOwnedByStore ? undefined : primaryPhotoUrl, 'primary_photo_url'),
      normalizedGroupId,
      kept(makeModel, 'make_model'),
      kept(serialNumber, 'serial_number'),
      kept(location, 'location'),
      kept(installationDate, 'installation_date'),
      kept(status, 'status'),
      keptInt(reportOutputPerHour, 'report_output_per_hour'),
      keptInt(setupMinutes, 'setup_minutes'),
      keptInt(laborCount, 'labor_count'),
      keptInt(powerKw, 'power_kw'),
      keptText(reportNotes, 'report_notes'),
      customProperties !== undefined
        ? JSON.stringify(customProperties || [])
        : (beforeRow?.custom_properties ?? '[]'),
      keptText(machineMake, 'machine_make').trim(),
      keptInt(manufacturedYear, 'manufactured_year'),
      keptText(feederMake, 'feeder_make').trim(),
      keptInt(runningHours, 'running_hours'),
      keptInt(strokesPerMinute, 'strokes_per_minute'),
      normalizedCapacityKind,
      // Only a rated machine carries a figure: free hand means there is none,
      // and keeping the old number beside that kind would be two answers.
      normalizedCapacityKind === 'rated' ? keptInt(capacityKgf, 'capacity_kgf') : null,
      keptText(dieFeedType, 'die_feed_type').trim(),
      capabilities !== undefined
        ? JSON.stringify(Array.isArray(capabilities) ? capabilities : [])
        : (beforeRow?.capabilities_json ?? '[]'),
    ];

    let resultId = id;
    try {
      if (isUpdate) {
        await run(
          `UPDATE machines SET name = ?, asset_id = ?, barcode = ?, primary_photo_url = ?, group_id = ?, make_model = ?, serial_number = ?, location = ?, installation_date = ?, status = ?, report_output_per_hour = ?, setup_minutes = ?, labor_count = ?, power_kw = ?, report_notes = ?, custom_properties = ?, machine_make = ?, manufactured_year = ?, feeder_make = ?, running_hours = ?, strokes_per_minute = ?, capacity_kind = ?, capacity_kgf = ?, die_feed_type = ?, capabilities_json = ?, updated_at = ? WHERE id = ?`,
          [...columns, now, Number(id)],
        );
      } else {
        const info = await run(
          `INSERT INTO machines (name, asset_id, barcode, primary_photo_url, group_id, make_model, serial_number, location, installation_date, status, report_output_per_hour, setup_minutes, labor_count, power_kw, report_notes, custom_properties, machine_make, manufactured_year, feeder_make, running_hours, strokes_per_minute, capacity_kind, capacity_kgf, die_feed_type, capabilities_json, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
          [...columns, now, now],
        );
        resultId = String(info.lastID);
      }
    } catch (error) {
      // The index is the real guard and catches the race the check above
      // cannot. Same answer, so it reads the same to the client.
      if (String(error.message || '').includes('UNIQUE constraint failed: machines.asset_id')) {
        return {
          refusal: {
            status: 409,
            body: {
              success: false,
              machine: null,
              code: 'machine_asset_id_duplicate',
              error: `Machine No "${finalAssetId}" was taken a moment ago. Pick another.`,
            },
          },
        };
      }
      throw error;
    }

    // D.O.M. as a date: absent keeps it, null or '' clears it, a date sets
    // it and its year with it.
    if (manufacturedOn !== undefined) {
      const text = manufacturedOn == null ? '' : String(manufacturedOn).trim();
      const day = text.slice(0, 10);
      if (text && !/^\d{4}-\d{2}-\d{2}$/.test(day)) {
        return {
          refusal: {
            status: 400,
            body: { success: false, machine: null, error: 'D.O.M. must be a date (YYYY-MM-DD).' },
          },
        };
      }
      await run(
        day
          ? 'UPDATE machines SET manufactured_on = ?, manufactured_year = ? WHERE id = ?'
          : 'UPDATE machines SET manufactured_on = NULL WHERE id = ?',
        day ? [day, Number(day.slice(0, 4)), Number(resultId)] : [Number(resultId)],
      );
    }

    // The motor's date of manufacture: absent keeps, null or '' clears, a
    // date sets it.
    const motorMadeOn = (body || {}).motorMadeOn;
    if (motorMadeOn !== undefined) {
      const text = motorMadeOn == null ? '' : String(motorMadeOn).trim();
      const day = text.slice(0, 10);
      if (text && !/^\d{4}-\d{2}-\d{2}$/.test(day)) {
        return {
          refusal: {
            status: 400,
            body: { success: false, machine: null, error: 'Motor manufacturing date must be a date (YYYY-MM-DD).' },
          },
        };
      }
      await run('UPDATE machines SET motor_made_on = ? WHERE id = ?', [day || null, Number(resultId)]);
    }

    // A feeder's size: each part absent keeps, null clears, a whole number of
    // nanometres sets it — never a fraction (the units contract refuses one).
    // A minimum above its maximum is refused by name.
    const size = {};
    for (const [wire, column] of FEEDER_SIZE) {
      const raw = (body || {})[wire];
      if (raw === undefined) continue;
      const value = raw == null || raw === '' ? null : Number(raw);
      if (value != null && (!Number.isSafeInteger(value) || value < 0)) {
        return {
          refusal: {
            status: 400,
            body: { success: false, machine: null, error: 'A feeder size must be a whole number of nanometres.' },
          },
        };
      }
      size[column] = value;
    }
    if (Object.keys(size).length) {
      const before = await get(`SELECT ${FEEDER_SIZE.map(([, c]) => c).join(', ')} FROM machines WHERE id = ?`, [Number(resultId)]);
      const after = { ...before, ...size };
      for (const [noun, min, max] of [
        ['length', 'feed_length_min_nm', 'feed_length_max_nm'],
        ['breadth', 'feed_breadth_min_nm', 'feed_breadth_max_nm'],
      ]) {
        if (after[min] != null && after[max] != null && Number(after[min]) > Number(after[max])) {
          return {
            refusal: {
              status: 400,
              body: { success: false, machine: null, error: `The feeder's minimum ${noun} is more than its maximum.` },
            },
          };
        }
      }
      const columns = Object.keys(size);
      const unit = String((body || {}).feedUnit || 'mm').trim().slice(0, 12) || 'mm';
      await run(
        `UPDATE machines SET ${columns.map((c) => `${c} = ?`).join(', ')}, feed_unit = ? WHERE id = ?`,
        [...columns.map((c) => size[c]), unit, Number(resultId)],
      );
      await retireOldFeedWidth(Number(resultId));
    }

    // Weight and motor: absent keeps, null or '' clears, text sets.
    for (const [wire, column, longest = 60] of MACHINE_TEXT_FIELDS) {
      const value = (body || {})[wire];
      if (value === undefined) continue;
      const text = value == null ? '' : String(value).trim().replace(/\s+/g, ' ');
      if (text.length > longest) {
        return {
          refusal: {
            status: 400,
            body: { success: false, machine: null, error: `Keep each machine field under ${longest} characters.` },
          },
        };
      }
      if (wire === 'machineContactEmail' && text && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(text)) {
        return {
          refusal: {
            status: 400,
            body: { success: false, machine: null, error: `"${text}" is not an email address.` },
          },
        };
      }
      await run(`UPDATE machines SET ${column} = ? WHERE id = ?`, [text, Number(resultId)]);
    }

    // The contact's address in its parts: absent keeps them; they write the
    // one-line machine_contact_address too.
    const contactParts = readAddressParts((body || {}).machineContactAddressParts);
    if (contactParts.refusal) {
      return { refusal: { status: 400, body: { success: false, machine: null, error: contactParts.refusal } } };
    }
    if (contactParts.parts) {
      await writeAddressParts({ run, all }, 'machines', Number(resultId), contactParts.parts, MACHINE_CONTACT_ADDRESS);
    }

    // The contact's lists: absent keeps, [] clears. Each writes its first entry
    // into the single column too, after the single fields above, so the list
    // is what wins.
    const lists = [
      ['machineContactPhones', 'machine_contact_phones_json', 'machine_contact_phone', { longest: 60, noun: 'Numbers' }],
      ['machineContactEmails', 'machine_contact_emails_json', 'machine_contact_email', { longest: 120, email: true, noun: 'Emails' }],
    ];
    for (const [wire, listColumn, singleColumn, rules] of lists) {
      const raw = (body || {})[wire];
      if (raw === undefined) continue;
      const read = readTextList(raw, rules);
      if (read.refusal) {
        return { refusal: { status: 400, body: { success: false, machine: null, error: read.refusal } } };
      }
      await run(`UPDATE machines SET ${listColumn} = ?, ${singleColumn} = ? WHERE id = ?`, [
        JSON.stringify(read.list),
        read.list[0] || '',
        Number(resultId),
      ]);
    }
    const rawAddresses = (body || {}).machineContactAddresses;
    if (rawAddresses !== undefined) {
      if (!Array.isArray(rawAddresses)) {
        return { refusal: { status: 400, body: { success: false, machine: null, error: 'Addresses must be a list.' } } };
      }
      const addresses = [];
      const seen = new Set();
      for (const item of rawAddresses) {
        const read = readAddressParts(item ?? {});
        if (read.refusal) {
          return { refusal: { status: 400, body: { success: false, machine: null, error: read.refusal } } };
        }
        const line = addressLine(read.parts).toLowerCase();
        if (!line || seen.has(line)) continue;
        seen.add(line);
        addresses.push(read.parts);
      }
      if (addresses.length > CONTACT_LIST_MAX) {
        return {
          refusal: { status: 400, body: { success: false, machine: null, error: `At most ${CONTACT_LIST_MAX} addresses.` } },
        };
      }
      await run('UPDATE machines SET machine_contact_addresses_json = ? WHERE id = ?', [
        JSON.stringify(addresses),
        Number(resultId),
      ]);
      const first = addresses[0] || { line1: '', line2: '', city: '', district: '', state: '', pincode: '' };
      await writeAddressParts({ run, all }, 'machines', Number(resultId), first, MACHINE_CONTACT_ADDRESS);
    }

    const row = await get('SELECT * FROM machines WHERE id = ?', [resultId]);
    return { isUpdate, resultId, beforeRow, row, machine: rowToMachineDto(row) };
  }

  /// The single feed width a short-lived build kept (feed_width_nm /
  /// feed_width_unit, 2026-12-02) before a feeder's size became length and
  /// breadth, min and max. Owner: the old value goes when that feeder is
  /// edited and its new size entered — and once no machine holds one, the
  /// columns go too. Nothing reads them; a database that never had them has
  /// nothing to do.
  async function retireOldFeedWidth(machineId) {
    const old = await all(
      "SELECT name FROM pragma_table_info('machines') WHERE name IN ('feed_width_nm', 'feed_width_unit')",
    );
    if (!old.length) return;
    const hasWidth = old.some((c) => c.name === 'feed_width_nm');
    if (hasWidth) {
      await run('UPDATE machines SET feed_width_nm = NULL WHERE id = ?', [machineId]);
      const left = await get('SELECT COUNT(*) AS n FROM machines WHERE feed_width_nm IS NOT NULL');
      if (Number(left?.n || 0) > 0) return;
    }
    for (const { name } of old) {
      await run(`ALTER TABLE machines DROP COLUMN ${name}`);
    }
  }

  /// The row about to go, and its removal. Whether it MAY go is the caller's
  /// question (a live run holds it), and so are the links and variations that
  /// hang off it.
  async function deleteMachine(id) {
    const before = await get('SELECT * FROM machines WHERE id = ?', [id]);
    await run('DELETE FROM machines WHERE id = ?', [id]);
    return before;
  }

  return { rowToMachineDto, getMachineRow, getMachineRowByAssetOrName, allMachineRows, removeMachineRow, listMachines, getMachine, saveMachine, deleteMachine };
}

module.exports = { createMachineService };
