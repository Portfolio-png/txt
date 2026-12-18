'use strict';

// ---------------------------------------------------------------------------
// Search: finding a record by typing or by scanning. The global search, and
// the lookups a barcode gun or a phone camera lands on.
//
//   GET    /api/search
//   GET    /api/search/everything
//   GET    /api/search/history
//   POST   /api/search/history
//   POST   /api/search/clicks
//   GET    /api/scan/:code
//   GET    /api/barcode/lookup
//
// URLs, guards and the order routes are matched in are exactly as they were in
// server.js: each group below is registered into a router that holds the place
// its routes had there. Handlers are moved whole. What they use from the rest
// of the server (the database helpers, the permission checks, shared services)
// is handed in by name.
// ---------------------------------------------------------------------------
function registerSearchRoutes(app, {
  all,
  get,
  desk,
  hasPermission,
  itemsPorts,
  requirePermission,
  resolveBarcode,
  run,
}) {
  app.get('/api/search', requirePermission('inventory.read'), async (req, res) => {
    try {
      const q = (req.query.q || '').trim();
      if (!q) {
        return res.json({ success: true, results: [] });
      }
    
      const tokens = q.split(/\s+/).filter(Boolean);
      // Each owner finds its own hits; search merges and ranks them.
      const { rows: items } = await desk.ask('items.search.hits', { tokens, limit: 50 });
      const { rows: materials } = await desk.ask('inventory.materials.search', { tokens, limit: 50 });

      const clicks = await all(
        `SELECT entity_type, entity_id, COUNT(*) as click_count 
         FROM search_clicks 
         WHERE user_id = ? 
         GROUP BY entity_type, entity_id`,
        [req.user.id]
      );
      const clickMap = {};
      for (const c of clicks) {
        clickMap[`${c.entity_type}_${c.entity_id}`] = c.click_count;
      }

      // Fetch configurations for items
      const itemConfigs = {};
      const itemIds = [...new Set(items.map(i => i.id))];
      if (itemIds.length > 0) {
        const { props, nodes: allNodes, stockRows } = await desk.ask('items.search.configurations', { itemIds });
      
        const nodeMap = {};
        allNodes.forEach(n => nodeMap[n.id] = n);
      
        const schemaMap = {};
        props.forEach(p => {
          if (!schemaMap[p.item_id]) schemaMap[p.item_id] = {};
          schemaMap[p.item_id][p.property_key] = p.display_name;
        });

        const configsMap = {};
        for (const id of itemIds) {
          configsMap[id] = new Map();
        }

        // Initialize with base configs to preserve order
        allNodes.forEach(n => {
          if (!n.parent_node_id) {
            configsMap[n.item_id].set(n.display_name || n.name, new Set());
          }
        });
        props.forEach(p => {
          configsMap[p.item_id].set(p.display_name, new Set());
        });

        for (const row of stockRows) {
          const itemId = row.item_id;
        
          try {
            const pathIds = row.variation_path_node_ids_json ? JSON.parse(row.variation_path_node_ids_json) : [];
            for (const id of pathIds) {
              let curr = nodeMap[id];
              let value = curr ? (curr.display_name || curr.name) : null;
              let rootName = null;
              while (curr) {
                if (!curr.parent_node_id) {
                  rootName = curr.display_name || curr.name;
                  break;
                }
                curr = nodeMap[curr.parent_node_id];
              }
              if (rootName && value) {
                if (!configsMap[itemId].has(rootName)) configsMap[itemId].set(rootName, new Set());
                configsMap[itemId].get(rootName).add(value);
              }
            }
          } catch(e) {}
        
          try {
            if (row.custom_variation_values_json) {
              const customVals = typeof row.custom_variation_values_json === 'string' ? JSON.parse(row.custom_variation_values_json) : row.custom_variation_values_json;
              if (customVals && typeof customVals === 'object' && !Array.isArray(customVals)) {
                for (const [key, val] of Object.entries(customVals)) {
                  if (!val) continue;
                  const dispName = schemaMap[itemId]?.[key] || key;
                  if (!configsMap[itemId].has(dispName)) configsMap[itemId].set(dispName, new Set());
                  configsMap[itemId].get(dispName).add(String(val));
                }
              }
            }
          } catch(e) {}
        }
      
        for (const itemId of itemIds) {
          const arr = [];
          for (const [k, vSet] of configsMap[itemId].entries()) {
            arr.push({
              name: k,
              values: Array.from(vSet)
            });
          }
          itemConfigs[itemId] = arr;
        }
      }

      const results = [
        ...items.map(item => {
          const id = String(item.id);
          const isVariation = item.variation_leaf_node_id != null;
          let label = item.display_name || item.name;
          if (isVariation && item.variation_path_label) {
            label = `${label} - ${item.variation_path_label}`;
          }
        
          const qty = isVariation ? (item.var_quantity || 0) : (item.base_quantity || 0);
        
          return {
            type: 'item',
            id: isVariation ? `${id}_${item.variation_leaf_node_id}` : id,
            label: label,
            subLabel: `Item #${item.id} • Stock: ${qty}`,
            metadata: {
              stock: qty,
              category: item.category_name || 'Item',
              baseItemId: id,
              variationId: item.variation_leaf_node_id,
              configurations: itemConfigs[item.id] || [],
            },
            score: clickMap[`item_${id}`] || 0
          };
        }),
        ...materials.map(mat => {
          return {
            type: 'material',
            id: mat.barcode,
            label: mat.name,
            subLabel: `Material (${mat.type}) • Stock: ${mat.on_hand_qty || 0}`,
            metadata: {
              stock: mat.on_hand_qty,
              category: mat.type || 'Material',
            },
            score: clickMap[`material_${mat.barcode}`] || 0
          };
        })
      ];
    
      results.sort((a, b) => b.score - a.score);
    
      res.json({ success: true, results });
    } catch (error) {
      res.status(500).json({ success: false, results: [], error: error.message });
    }
  });

  // Every master in one search (owner, 2026-12-11: "let the product lookup
  // also involve every search — client, vendors, department, employees,
  // machines, dies — with a good profile view").
  //
  //   GET /api/search/everything?q=
  //
  // Each kind is asked of its own module and shown only to a user who may
  // read that master. A hit carries its profile: the lines the lookup draws,
  // in order. Never an ID number, a bank detail or a wage.
  const MASTER_KINDS = [
    {
      type: 'client', permission: 'clients.read', operation: 'clients.list', rows: 'clients',
      label: (r) => r.name,
      sub: (r) => [r.alias, r.phone || firstPhone(r), cityOf(r)].filter(Boolean).join(' • '),
      hay: (r) => [r.name, r.alias, r.gstNumber, r.phone, r.email, r.address, r.contactName,
        ...Object.values(r.addressParts || {}),
        ...(r.contacts || []).flatMap((c) => [c.name, c.phone, c.email, c.designation])],
      photo: (r) => r.logoUrl || r.photoUrl,
      profile: (r) => [
        ['Alias', r.alias], ['GST', r.gstNumber], ['Phone', r.phone], ['Email', r.email],
        ['Address', addressOf(r)],
        ...(r.contacts || []).filter((c) => !c.isArchived).map((c) => [
          c.designation ? `Contact (${c.designation})` : 'Contact',
          [c.name, c.phone, c.email].filter(Boolean).join(' • '),
        ]),
        ['Order lines naming it', r.usageCount ? String(r.usageCount) : ''],
        ['Status', r.isArchived ? 'Archived' : 'Active'],
      ],
    },
    {
      type: 'vendor', permission: 'vendors.read', operation: 'vendors.list', rows: 'vendors',
      label: (r) => r.name,
      sub: (r) => [r.alias, r.phone, cityOf(r)].filter(Boolean).join(' • '),
      hay: (r) => [r.name, r.alias, r.gstNumber, r.phone, r.email, r.address, r.contactName,
        ...Object.values(r.addressParts || {})],
      photo: (r) => r.logoUrl || r.photoUrl,
      profile: (r) => [
        ['Alias', r.alias], ['GST', r.gstNumber], ['Contact', r.contactName], ['Phone', r.phone],
        ['Email', r.email], ['Address', addressOf(r)],
        ['Supplies', [r.suppliesRawMaterial ? 'Raw material' : '', r.doesOutsourcing ? 'Outsourced work' : ''].filter(Boolean).join(', ')],
        ['Deliveries naming it', r.usageCount ? String(r.usageCount) : ''],
        ['Status', r.isArchived ? 'Archived' : 'Active'],
      ],
    },
    {
      type: 'department', permission: 'people.read', operation: 'people.departments.list', rows: 'departments',
      label: (r) => r.name,
      sub: (r) => r.description || 'Department',
      hay: (r) => [r.name, r.description],
      photo: (r) => r.photoUrl,
      profile: (r, ctx) => {
        const people = (ctx.employees || []).filter((e) => Number(e.departmentId) === Number(r.id));
        return [
          ['About', r.description],
          ['People', people.length ? String(people.length) : 'None yet'],
          ...people.slice(0, 12).map((e) => [e.role || 'Member', e.name]),
        ];
      },
    },
    {
      type: 'employee', permission: 'people.read', operation: 'people.employees.list', rows: 'employees',
      label: (r) => r.name,
      sub: (r, ctx) => [r.role, departmentName(ctx, r), r.phone].filter(Boolean).join(' • '),
      hay: (r, ctx) => [r.name, r.role, r.phone, r.email, r.barcodeId, departmentName(ctx, r)],
      photo: (r) => r.employeePhotoUrl,
      profile: (r, ctx) => [
        ['Role', r.role], ['Department', departmentName(ctx, r)], ['Phone', r.phone], ['Email', r.email],
        ['Works', r.employmentType === 'in-house' ? 'In house' : r.employmentType],
        ['Barcode', r.barcodeId],
        ['Status', r.status],
      ],
    },
    {
      type: 'machine', permission: 'machines.read', operation: 'machines.list', rows: 'machines',
      label: (r) => r.name,
      sub: (r) => [r.assetId, r.machineMake, r.status].filter(Boolean).join(' • '),
      hay: (r) => [r.name, r.assetId, r.barcode, r.machineMake, r.feederMake, r.status],
      photo: (r) => r.primaryPhotoUrl,
      profile: (r) => [
        ['Asset ID', r.assetId], ['Barcode', r.barcode], ['Make', r.machineMake],
        ['Made', r.manufacturedOn || (r.manufacturedYear ? String(r.manufacturedYear) : '')],
        ['Feeder make', r.feederMake],
        ['Status', r.status],
      ],
    },
    {
      type: 'die', permission: 'dies.read', operation: 'dies.list', rows: 'dies',
      label: (r) => r.toolCode || r.name,
      sub: (r) => [r.dieTypeLabel || r.dieType, r.madeBy ? `by ${r.madeBy}` : '', r.rackNo ? `rack ${r.rackNo}` : ''].filter(Boolean).join(' • '),
      hay: (r) => [r.toolCode, ...(r.formerCodes || []), r.name, r.dieType, r.dieTypeLabel, r.madeBy, r.storeArea, r.rackNo, r.status],
      photo: (r) => (Array.isArray(r.photoUrls) ? r.photoUrls[0] : ''),
      profile: (r) => [
        ['Die code', r.toolCode], ['Made for', r.name], ['Type', r.dieTypeLabel || r.dieType],
        ['Made by', r.madeBy],
        ['No. of sets', r.noOfSet == null ? '' : String(r.noOfSet)],
        ['Cavities', r.numberOfCavities == null ? '' : String(r.numberOfCavities)],
        ['Store area', r.storeArea], ['Rack', r.rackNo],
        ['Status', r.status],
      ],
    },
  ];

  function firstPhone(r) {
    return ((r.contacts || []).find((c) => c.phone) || {}).phone || '';
  }
  function cityOf(r) {
    return (r.addressParts && r.addressParts.city) || '';
  }
  function addressOf(r) {
    const p = r.addressParts || {};
    const typed = [p.line1, p.line2, p.city, p.district, p.state, p.pincode].filter(Boolean).join(', ');
    return typed || r.address || '';
  }
  function departmentName(ctx, employee) {
    const found = (ctx.departments || []).find((d) => Number(d.id) === Number(employee.departmentId));
    return found ? found.name : '';
  }
  /// Letters and digits only, so "98 220-11" finds 9822011 and case is ignored.
  function squash(text) {
    return String(text == null ? '' : text).toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '');
  }

  app.get('/api/search/everything', requirePermission('inventory.read'), async (req, res) => {
    try {
      const q = String(req.query.q || '').trim();
      const tokens = q.split(/\s+/).map(squash).filter(Boolean);
      if (tokens.length === 0) {
        return res.json({ success: true, results: [] });
      }
      const perKind = Math.min(Math.max(Number(req.query.limit) || 8, 1), 25);
      const may = (permission) => (hasPermission ? hasPermission(req, permission) : false);

      // Read once: a department's profile lists its people, an employee's
      // names its department.
      const lists = {};
      for (const kind of MASTER_KINDS) {
        if (!may(kind.permission)) continue;
        lists[kind.rows] = (await desk.ask(kind.operation, {}))[kind.rows] || [];
      }
      const ctx = { departments: lists.departments || [], employees: lists.employees || [] };

      const results = [];
      for (const kind of MASTER_KINDS) {
        const rows = lists[kind.rows];
        if (!rows) continue;
        const hits = [];
        for (const row of rows) {
          const hay = kind.hay(row, ctx).map(squash).join(' ');
          if (!tokens.every((token) => hay.includes(token))) continue;
          const label = String(kind.label(row) || '').trim();
          // Names that start with what was typed come first.
          const rank = squash(label).startsWith(tokens[0]) ? 0 : 1;
          hits.push({ row, label, rank });
        }
        hits.sort((a, b) => a.rank - b.rank || a.label.localeCompare(b.label));
        for (const hit of hits.slice(0, perKind)) {
          results.push({
            type: kind.type,
            id: String(hit.row.id),
            label: hit.label || `${kind.type} ${hit.row.id}`,
            subLabel: String(kind.sub(hit.row, ctx) || ''),
            metadata: {
              photoUrl: kind.photo(hit.row) || '',
              profile: kind
                .profile(hit.row, ctx)
                .filter(([, value]) => value != null && String(value).trim() !== '')
                .map(([label, value]) => ({ label, value: String(value) })),
              more: Math.max(hits.length - perKind, 0),
            },
          });
        }
      }

      // Parts, as the lookup has always found them.
      const { rows: items } = await desk.ask('items.search.hits', { tokens: q.split(/\s+/).filter(Boolean), limit: perKind * 3 });
      const seen = new Set();
      for (const item of items) {
        if (seen.has(item.id) || seen.size >= perKind) continue;
        seen.add(item.id);
        results.push({
          type: 'item',
          id: String(item.id),
          label: item.display_name || item.name,
          subLabel: `Part #${item.id}`,
          metadata: { baseItemId: String(item.id) },
        });
      }

      res.json({ success: true, results });
    } catch (error) {
      res.status(500).json({ success: false, results: [], error: error.message });
    }
  });

  app.get('/api/search/history', requirePermission('inventory.read'), async (req, res) => {
    try {
      const userId = req.user?.id;
      if (!userId) {
        return res.json({ success: true, history: [] });
      }
      const history = await all(
        'SELECT query, MAX(created_at) as last_searched FROM search_history WHERE user_id = ? GROUP BY query ORDER BY last_searched DESC LIMIT 10',
        [userId]
      );
      res.json({ success: true, history: history.map(h => h.query) });
    } catch (error) {
      res.status(500).json({ success: false, history: [], error: error.message });
    }
  });

  app.post('/api/search/history', requirePermission('inventory.read'), async (req, res) => {
    try {
      const userId = req.user?.id;
      const { query } = req.body;
      if (userId && query) {
        await run(
          'INSERT INTO search_history (user_id, query, created_at) VALUES (?, ?, ?)',
          [userId, String(query).trim(), new Date().toISOString()]
        );
      }
      res.json({ success: true });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  });

  app.post('/api/search/clicks', requirePermission('inventory.read'), async (req, res) => {
    try {
      const userId = req.user?.id;
      const { query, entityType, entityId, entityLabel } = req.body;
      if (userId && entityType && entityId) {
        await run(
          'INSERT INTO search_clicks (user_id, query, entity_type, entity_id, entity_label, created_at) VALUES (?, ?, ?, ?, ?, ?)',
          [userId, query || '', entityType, String(entityId), entityLabel || '', new Date().toISOString()]
        );
      }
      res.json({ success: true });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  });

  // One code in, everything known about it out. What a scanner gun talks to.
  app.get('/api/scan/:code', requirePermission('config.read'), async (req, res) => {
    try {
      const scan = await resolveBarcode({ all, get }, req.params.code);
      res.status(scan.found ? 200 : 404).json({
        success: scan.found,
        scan,
        error: scan.found ? null : 'Nothing here carries that code.',
      });
    } catch (error) {
      res.status(error.statusCode || 500).json({
        success: false,
        scan: null,
        error: error.message,
      });
    }
  });

  app.get('/api/barcode/lookup', requirePermission('config.read'), async (req, res) => {
    try {
      const { code } = req.query;
      if (!code) {
        return res.status(400).json({ success: false, error: 'Code is required' });
      }
    
      const { row } = await desk.ask('challans.pieceBarcodes.lookup', { code });
    
      if (row) {
        const itemDesc = await itemsPorts.describe(row.item_id);
        row.item_name = itemDesc?.name || 'Unknown Item';
        row.short_code = itemDesc?.shortCode || '';
        // The piece-barcode shape the existing client already reads, kept as it
        // was, plus the universal envelope beside it.
        const universal = await resolveBarcode({ all, get }, code);
        return res.json({ success: true, result: row, scan: universal });
      }

      // Everything that is not a piece barcode.
      //
      // This endpoint used to end here with a 404 — which is why scanning a sheet
      // you were holding said "Barcode not found in database.", the identical
      // answer it gave to a code that never existed. It searched `piece_barcodes`
      // and nothing else, so a real `materials.barcode` was indistinguishable
      // from nonsense.
      const universal = await resolveBarcode({ all, get }, code);
      if (!universal.found) {
        return res.status(404).json({
          success: false,
          error: universal.resolution.looksLikeOurs
            ? 'That is one of ours, but it names nothing here — it may belong to another workspace, or the record may have been deleted.'
            : 'Barcode not found in database.',
          scan: universal,
        });
      }
      res.json({ success: true, result: null, scan: universal });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  });
}

module.exports = {
  registerSearchRoutes,
};
