'use strict';

// ---------------------------------------------------------------------------
// Items module — ingress contracts.
//
// Declared from the CURRENT accepted payloads (saveItem/saveGroup signatures
// and sanitizeNodes), warts included — the contract documents what the border
// accepts today, not an aspiration. Live in LOG-ONLY mode behind the existing
// routes: mismatches file guard alerts (entity_type 'kernel_guard' in
// entity_activity_log), nothing is rejected yet. Tightening (openFields:
// false, enforcement) happens with the items evacuation.
//
// The single most important rule in here: variation node ids must be POSITIVE
// when present. Synthetic negative ids (-propertyId, minted by the client
// selector for typed Gauge/Numeric values) must never persist — that class of
// bug produced the 2026-07-27 "invalid variation leaf" challan failures.
// ---------------------------------------------------------------------------

const variationNode = {
  type: 'object',
  openFields: true,
  fields: {
    id: { type: 'integer', nullable: true, min: 1 },
    kind: { type: 'string', required: true, enum: ['property', 'value'] },
    name: { type: 'string', required: true, nonEmpty: true },
    code: { type: 'string' },
    displayName: { type: 'string' },
    inputType: {
      type: 'string',
      enum: ['Text', 'Numeric', 'Gauge', 'Material'],
    },
    nameJoin: { type: 'string' },
    // Allowed range for 'Numeric' properties; either bound may be omitted.
    numericMin: { type: 'number', nullable: true },
    numericMax: { type: 'number', nullable: true },
    // Which material type a value under a 'Material' property stands for.
    // On the value, never on the property: the property declares that its
    // values are materials, each value says which one it is.
    materialTypeId: { type: 'integer', nullable: true, min: 1 },
    position: { type: 'integer', min: 0 },
    children: { type: 'array', items: () => variationNode },
  },
};

const itemWrite = {
  entity: 'item',
  openFields: true,
  fields: {
    id: { type: 'integer', nullable: true, min: 1 },
    name: { type: 'string', required: true, nonEmpty: true },
    alias: { type: 'string' },
    displayName: { type: 'string' },
    quantity: { type: 'number', min: 0 },
    groupId: { type: 'integer', required: true, min: 1 },
    unitId: { type: 'integer', required: true, min: 1 },
    unitConversions: {
      type: 'array',
      items: {
        type: 'object',
        openFields: true,
        fields: {
          unitId: { type: 'integer', required: true, min: 1 },
          factorToPrimary: { type: 'number', required: true, gt: 0 },
        },
      },
    },
    namingFormat: { type: 'array' },
    variationTree: { type: 'array', items: variationNode },
    defaultPipelineId: { type: 'string', nullable: true },
    baseItemId: { type: 'integer', nullable: true, min: 1 },
    photoUrl: { type: 'string', nullable: true },
    availableForPurchase: { type: 'boolean', nullable: true },
    // Per-item sample baseline (pen & paper yield record). Shape is owned by
    // the client's PenPaperBaseline model; the border only stores the JSON.
    penPaperBaseline: { type: 'object', nullable: true, openFields: true, fields: {} },
    // The number this part is issued and the code read off a drawing
    // (migrations/045). Absent means "leave whatever is stamped alone".
    partNo: { type: 'integer', nullable: true, min: 1 },
    // The letters after the number (7B → partNo 7, partNoSuffix 'B'). Absent
    // keeps them, unless the number itself changes: letters belong to their
    // number.
    partNoSuffix: { type: 'string', nullable: true },
    partCode: { type: 'string', nullable: true },
    // Who this part was developed for (migrations/047). Absent means "leave
    // whatever is recorded alone"; a present block with kind 'self' clears it.
    developedFor: {
      type: 'object',
      nullable: true,
      openFields: true,
      fields: {
        kind: { type: 'string', nullable: true },
        clientId: { type: 'integer', nullable: true, min: 1 },
        subContractorId: { type: 'integer', nullable: true, min: 1 },
        at: { type: 'string', nullable: true },
        quotationAmount: { type: 'number', nullable: true },
        costAmount: { type: 'number', nullable: true },
        // The client's people the deal was done with (056). Checked against
        // the client in normalizeDevelopedFor; absent keeps what is ticked.
        contactIds: { type: 'array', nullable: true },
      },
    },
    // Every company the part was developed for, in order (item_deals). Each
    // entry is shaped like developedFor without the cost; absent keeps what is
    // recorded, [] clears. Checked deal by deal in normalizeDeals.
    deals: { type: 'array', nullable: true },
    // A part kept for its order only, out of the Items master. Said on a
    // create; items.orderParts.saveAsItem is how it becomes an item.
    orderOnly: { type: 'boolean', nullable: true },
  },
};

const groupWrite = {
  entity: 'group',
  openFields: true,
  fields: {
    id: { type: 'integer', nullable: true, min: 1 },
    name: { type: 'string', required: true, nonEmpty: true },
    parentGroupId: { type: 'integer', nullable: true, min: 1 },
    unitId: { type: 'integer', nullable: true, min: 1 },
    groupType: { type: 'string' },
    groupStructure: { type: 'string' },
    description: { type: 'string' },
  },
};

// Egress projections — the DTO fields the border exposes (declared from
// rowToItemDto / rowToGroupDto). Documentation-first: enforcement (stripping
// undeclared fields) flips together with ingress enforcement at evacuation.
const itemEgress = {
  entity: 'item',
  fields: [
    'id', 'name', 'alias', 'shortCode', 'displayName', 'quantity',
    'groupId', 'unitId', 'unitConversions', 'namingFormat', 'isArchived',
    'usageCount', 'createdAt', 'updatedAt', 'variationTree', 'propertySchema',
    'baseItemId', 'combinationGroupIds', 'photoUrl', 'availableForPurchase',
    'penPaperBaseline', 'partNo', 'partNoSuffix', 'partCode', 'developedFor', 'sectionTree',
    'orderOnly',
  ],
};

const groupEgress = {
  entity: 'group',
  fields: [
    'id', 'name', 'groupType', 'groupStructure', 'description',
    'parentGroupId', 'unitId', 'isArchived', 'systemKey', 'usageCount',
    'createdAt', 'updatedAt',
  ],
};

module.exports = { itemWrite, groupWrite, variationNode, itemEgress, groupEgress };
