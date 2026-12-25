// The Windows demo's server, started by the app itself (doc 19). Started with
// no window, so everything the server prints goes to PAPER_DEMO_LOG instead.
// Copied into the bundle's server folder by the CNC demo workflow.
const fs = require('fs');

const log = fs.createWriteStream(process.env.PAPER_DEMO_LOG || 'demo-server.log', { flags: 'a' });
for (const stream of [process.stdout, process.stderr]) {
  stream.write = (chunk, encoding, done) => log.write(chunk, encoding, done);
}

require('./server.js').startServer().catch((error) => {
  console.error('Failed to initialize backend:', error);
  process.exit(1);
});
