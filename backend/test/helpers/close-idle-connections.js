'use strict';

// Loaded before every test file (package.json "test": --require).
//
// Tests end with server.close(). On Node 18 (what CI runs) that waits for the
// client's idle keep-alive connections to time out — 5 s, every test: the CI
// log showed a 5.0 s pause after each test's last request, and the suite took
// 15 minutes against 1 minute on Node 25. Node 19+ closes idle connections in
// close() by itself; this does the same on 18. Tests only — the server is not
// touched.

const http = require('node:http');

const close = http.Server.prototype.close;
if (typeof http.Server.prototype.closeIdleConnections === 'function') {
  http.Server.prototype.close = function closeWithIdle(...args) {
    const result = close.apply(this, args);
    this.closeIdleConnections();
    return result;
  };
}
