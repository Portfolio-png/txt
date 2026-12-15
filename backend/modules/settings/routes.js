'use strict';

// ---------------------------------------------------------------------------
// Settings a workspace keeps for itself: a user's favourites, the company
// profile printed on documents.
//
//   GET    /api/favorites
//   POST   /api/favorites
//   DELETE /api/favorites/:itemId/:variationLeafNodeId
//   GET    /api/company-profile
//   PUT    /api/company-profile
//   GET    /api/workspace               which workspace profile this database serves
//   GET    /api/storage                 the local file store: folder, limit, use, disk  (super admin)
//   PUT    /api/storage                 set it up, or change its folder or limit        (super admin)
//   POST   /api/storage/recover         unlock it with the recovery code                (super admin)
//   GET    /api/app/latest              the desktop app's update feed
//   GET    /api/lists/hidden            values hidden from dropdown lists
//   POST   /api/lists/hidden            hide one   {list, value}
//   DELETE /api/lists/hidden            show it again {list, value}
//
// URLs, guards and the order routes are matched in are exactly as they were in
// server.js: each group below is registered into a router that holds the place
// its routes had there. Handlers are moved whole. What they use from the rest
// of the server (the database helpers, the permission checks, shared services)
// is handed in by name.
// ---------------------------------------------------------------------------
const { readWorkspace } = require('./workspace');

function registerSettingsRoutes(app, {
  all,
  get,
  getActiveCompanyProfile,
  localStore,
  requirePermission,
  requireRoles,
  rowToCompanyProfileDto,
  run,
  saveCompanyProfile,
  trackUpdate,
  usesLocalUploads,
}) {
  app.get('/api/favorites', async (req, res) => {
    try {
      const userId = req.user?.id;
      if (!userId) {
        return res.status(401).json({ success: false, error: 'Unauthorized' });
      }
      const rows = await all(
        'SELECT item_id, variation_leaf_node_id, variation_path_label, variation_path_node_ids, custom_variation_values FROM user_favorite_items WHERE user_id = ?',
        [userId]
      );
      res.json({
        success: true,
        favorites: rows.map(r => ({
          itemId: r.item_id,
          variationLeafNodeId: r.variation_leaf_node_id,
          variationPathLabel: r.variation_path_label,
          variationPathNodeIds: JSON.parse(r.variation_path_node_ids),
          customVariationValues: JSON.parse(r.custom_variation_values),
        })),
      });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  });

  app.post('/api/favorites', async (req, res) => {
    try {
      const userId = req.user?.id;
      if (!userId) {
        return res.status(401).json({ success: false, error: 'Unauthorized' });
      }
      const {
        itemId,
        variationLeafNodeId = 0,
        variationPathLabel = '',
        variationPathNodeIds = [],
        customVariationValues = {}
      } = req.body;

      if (!itemId) {
        return res.status(400).json({ success: false, error: 'itemId is required' });
      }

      await run(
        `INSERT INTO user_favorite_items (
          user_id, item_id, variation_leaf_node_id, variation_path_label, variation_path_node_ids, custom_variation_values, created_at
        ) VALUES (?, ?, ?, ?, ?, ?, CURRENT_TIMESTAMP)
        ON CONFLICT DO NOTHING`,
        [
          userId,
          itemId,
          variationLeafNodeId,
          variationPathLabel,
          JSON.stringify(variationPathNodeIds),
          JSON.stringify(customVariationValues)
        ]
      );
      res.json({ success: true });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  });

  app.delete('/api/favorites/:itemId/:variationLeafNodeId', async (req, res) => {
    try {
      const userId = req.user?.id;
      if (!userId) {
        return res.status(401).json({ success: false, error: 'Unauthorized' });
      }
      const itemId = Number(req.params.itemId);
      const variationLeafNodeId = Number(req.params.variationLeafNodeId);

      await run(
        'DELETE FROM user_favorite_items WHERE user_id = ? AND item_id = ? AND variation_leaf_node_id = ?',
        [userId, itemId, variationLeafNodeId]
      );
      res.json({ success: true });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  });

  // The desktop app's update feed: which version is current and where its
  // Windows build is. Set on the server, for a signed-in app to ask after it
  // starts (B32). Either unset means there is no update to offer.
  //   PAPER_DESKTOP_LATEST_VERSION   e.g. 1.0.412
  //   PAPER_DESKTOP_DOWNLOAD_URL     the .exe the desktop build uploaded to S3
  // Dropdown lists are mostly the values records already carry; a wrong one
  // is hidden from its list for everyone (the records keep it). Anyone signed
  // in reads what is hidden; hiding is a settings change.
  function listEntry(body) {
    const list = String(body?.list || '').trim();
    const value = String(body?.value || '').trim();
    if (!list || list.length > 120 || !value || value.length > 300) return null;
    return { list, value, key: value.toLowerCase() };
  }

  app.get('/api/lists/hidden', async (_req, res) => {
    try {
      const rows = await all('SELECT list_key, value FROM dropdown_hidden_values ORDER BY list_key, value');
      const hidden = {};
      for (const row of rows) (hidden[row.list_key] ||= []).push(row.value);
      res.json({ success: true, hidden, error: null });
    } catch (error) {
      res.status(500).json({ success: false, hidden: {}, error: error.message });
    }
  });

  app.post('/api/lists/hidden', requirePermission('config.write'), async (req, res) => {
    const entry = listEntry(req.body);
    if (!entry) {
      res.status(400).json({ success: false, error: 'Say which list and which value.' });
      return;
    }
    try {
      await run(
        `INSERT INTO dropdown_hidden_values (list_key, value_key, value, hidden_by, hidden_at)
         VALUES (?, ?, ?, ?, ?)
         ON CONFLICT(list_key, value_key) DO NOTHING`,
        [entry.list, entry.key, entry.value, req.user?.id ?? null, new Date().toISOString()],
      );
      res.status(201).json({ success: true, error: null });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  });

  app.delete('/api/lists/hidden', requirePermission('config.write'), async (req, res) => {
    const entry = listEntry({ ...req.query, ...(req.body || {}) });
    if (!entry) {
      res.status(400).json({ success: false, error: 'Say which list and which value.' });
      return;
    }
    try {
      await run('DELETE FROM dropdown_hidden_values WHERE list_key = ? AND value_key = ?', [entry.list, entry.key]);
      res.json({ success: true, error: null });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  });

  app.get('/api/app/latest', async (_req, res) => {
    const latestVersion = String(process.env.PAPER_DESKTOP_LATEST_VERSION || '').trim() || null;
    const downloadUrl = String(process.env.PAPER_DESKTOP_DOWNLOAD_URL || '').trim() || null;
    res.json({ success: true, latestVersion, downloadUrl, error: null });
  });

  app.get('/api/company-profile', requirePermission('config.read'), async (_req, res) => {
    try {
      const profile = await getActiveCompanyProfile();
      res.json({ success: true, data: rowToCompanyProfileDto(profile), error: null });
    } catch (error) {
      res.status(500).json({ success: false, data: null, error: error.message });
    }
  });

  app.put('/api/company-profile', requirePermission('config.write'), async (req, res) => {
    try {
      const profile = await saveCompanyProfile(req.body || {});
      res.json({ success: true, data: rowToCompanyProfileDto(profile), error: null });
    } catch (error) {
      res.status(error.statusCode || 500).json({
        success: false,
        data: null,
        error: error.message,
      });
    }
  });

  // Any signed-in user: the app draws its screens from the database's workspace
  // mode. Provisioned per database (WORKSPACE_MODE / set-workspace-mode.js),
  // never mutated from a client UI toggle.
  app.get('/api/workspace', async (_req, res) => {
    try {
      res.json({ success: true, workspace: await readWorkspace({ get }), error: null });
    } catch (error) {
      res.status(500).json({ success: false, workspace: null, error: error.message });
    }
  });

  // Settings → Storage: where a server without a bucket keeps its files, and
  // how much of the disk it may take (kernel/local-store.js, doc 20). A server
  // with a bucket answers `available: false` and refuses changes.
  function storageFailed(res, error) {
    res.status(error.statusCode || 500).json({ success: false, storage: null, code: error.code || null, error: error.message });
  }
  function assertLocal() {
    if (usesLocalUploads()) return;
    const error = new Error('This server keeps its files in the cloud.');
    error.statusCode = 400;
    error.code = 'storage_not_local';
    throw error;
  }

  app.get('/api/storage', requireRoles('super_admin'), async (req, res) => {
    try {
      if (!usesLocalUploads()) {
        res.json({ success: true, storage: { available: false }, error: null });
        return;
      }
      const dir = String(req.query?.dir || '').trim() || undefined;
      res.json({ success: true, storage: { available: true, ...(await localStore.status({ dir })) }, error: null });
    } catch (error) {
      storageFailed(res, error);
    }
  });

  app.put('/api/storage', requireRoles('super_admin'), async (req, res) => {
    try {
      assertLocal();
      const before = await localStore.status();
      const { recoveryCode, ...after } = await localStore.configure(req.body || {}, { userId: req.user?.id });
      try {
        trackUpdate(
          'storage', 1,
          { dir: before.dir, limit_bytes: before.limitBytes },
          { dir: after.dir, limit_bytes: after.limitBytes },
          req,
        );
      } catch (_) { /* the activity line is not worth refusing the change */ }
      res.json({
        success: true,
        storage: { available: true, ...after },
        // Only on the first set up; never again.
        ...(recoveryCode ? { recoveryCode } : {}),
        error: null,
      });
    } catch (error) {
      storageFailed(res, error);
    }
  });

  app.post('/api/storage/recover', requireRoles('super_admin'), async (req, res) => {
    try {
      assertLocal();
      const storage = await localStore.recover(req.body?.code, { userId: req.user?.id });
      res.json({ success: true, storage: { available: true, ...storage }, error: null });
    } catch (error) {
      storageFailed(res, error);
    }
  });
}

module.exports = {
  registerSettingsRoutes,
};
