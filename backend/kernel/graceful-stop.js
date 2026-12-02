'use strict';

// ---------------------------------------------------------------------------
// A restart that lets the saves in progress finish (owner, 2026-12-02: "what
// happens if a client is using the app and the server is restarted").
//
// pm2 restart used to kill the process outright: a save half-way through was
// rolled back by SQLite (nothing corrupt) but its answer never came, and a
// person seeing an error pressed Save again. Now, on SIGINT / SIGTERM:
//
//   1. no new connections; a request that still arrives on a kept-open one is
//      answered 503 `server_restarting` (the app resends it, with the same
//      idempotency key, to the server that comes back);
//   2. the requests already running finish — up to `waitMs`;
//   3. the live event streams are closed (the app reconnects by itself), the
//      database is closed, and the process exits.
//
// pm2's own kill_timeout must be longer than `waitMs`, or it kills the process
// first: `pm2 start server.js --name paper-backend --kill-timeout 12000`.
// ---------------------------------------------------------------------------

function createGracefulStop({ waitMs = 10000, log = console } = {}) {
  let stopping = false;
  let active = 0;
  const idleWaiters = new Set();

  function settle() {
    if (active > 0) return;
    for (const resolve of idleWaiters) resolve();
    idleWaiters.clear();
  }

  /// Express middleware: counts the requests running, and turns new ones away
  /// once stopping. The event stream is not counted — it never ends by itself.
  function middleware(req, res, next) {
    if (stopping) {
      res.set('Connection', 'close');
      res.set('Retry-After', '2');
      res.status(503).json({
        success: false,
        code: 'server_restarting',
        error: 'The server is restarting. Please retry in a moment.',
      });
      return;
    }
    if (req.path === '/api/events') return next();
    active += 1;
    let done = false;
    res.on('close', () => {
      if (done) return;
      done = true;
      active -= 1;
      settle();
    });
    next();
  }

  /// Resolves when nothing is running, or after [ms] — whichever is first.
  function idle(ms) {
    if (active === 0) return Promise.resolve(true);
    return new Promise((resolve) => {
      const timer = setTimeout(() => {
        idleWaiters.delete(done);
        resolve(false);
      }, ms);
      const done = () => {
        clearTimeout(timer);
        resolve(true);
      };
      idleWaiters.add(done);
    });
  }

  /// Stops [server] as described above; [closeDb] closes the database.
  async function stop(server, { closeDb, onExit = (code) => process.exit(code) } = {}) {
    if (stopping) return;
    stopping = true;
    log.warn?.(`[shutdown] stopping — ${active} request(s) running`);
    server.close();
    server.closeIdleConnections?.();
    const finished = await idle(waitMs);
    if (!finished) log.warn?.(`[shutdown] ${active} request(s) still running after ${waitMs} ms`);
    // The event streams and anything else still open.
    server.closeAllConnections?.();
    try {
      await closeDb?.();
    } catch (error) {
      log.error?.('[shutdown] could not close the database:', error.message);
    }
    log.warn?.('[shutdown] stopped');
    onExit(0);
  }

  return {
    middleware,
    stop,
    idle,
    get stopping() {
      return stopping;
    },
    get active() {
      return active;
    },
  };
}

module.exports = { createGracefulStop };
