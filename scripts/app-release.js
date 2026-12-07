#!/usr/bin/env node
'use strict';

// Publishes a Mac app build to a Paper server, and lists or withdraws them
// (backend kernel/app-releases.js; Docs/architecture/15-mac-app-updates.md).
// Called by scripts/release-macos.sh; usable on its own:
//
//   node scripts/app-release.js publish --server URL --build B --version V --api N
//        --zip FILE --signature SIG --length BYTES [--min-os 10.15] [--notes TEXT]
//        [--critical] [--delta FROM_BUILD:FILE:SIG:BYTES ...]
//   node scripts/app-release.js list --server URL
//   node scripts/app-release.js withdraw --server URL --build B
//
// Signs in as an admin: PAPER_RELEASE_EMAIL / PAPER_RELEASE_PASSWORD, or asked
// at the prompt (the password is never echoed or stored).

const fs = require('node:fs');
const readline = require('node:readline');

function parseArgs(argv) {
  const [command, ...rest] = argv;
  const args = { command, deltas: [] };
  for (let i = 0; i < rest.length; i += 1) {
    const flag = rest[i];
    if (!flag.startsWith('--')) throw new Error(`Unexpected argument: ${flag}`);
    const name = flag.slice(2);
    if (name === 'critical') { args.critical = true; continue; }
    const value = rest[i + 1];
    if (value == null) throw new Error(`${flag} needs a value`);
    i += 1;
    if (name === 'delta') args.deltas.push(value);
    else args[name.replace(/-([a-z])/g, (_, c) => c.toUpperCase())] = value;
  }
  return args;
}

function ask(question, { hidden = false } = {}) {
  return new Promise((resolve) => {
    const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: true });
    if (hidden) {
      rl._writeToOutput = (text) => {
        if (text.startsWith(question)) rl.output.write(question);
      };
    }
    rl.question(question, (answer) => {
      rl.close();
      if (hidden) process.stdout.write('\n');
      resolve(answer);
    });
  });
}

async function signIn(server) {
  const email = process.env.PAPER_RELEASE_EMAIL || (await ask(`Admin email for ${server}: `));
  const password = process.env.PAPER_RELEASE_PASSWORD || (await ask('Password: ', { hidden: true }));
  const response = await fetch(`${server}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: email.trim(), password }),
  });
  const body = await response.json().catch(() => ({}));
  if (!response.ok || !body.token) throw new Error(`Sign-in refused (${response.status}): ${body.error || 'no token'}`);
  return body.token;
}

function client(server, token) {
  return async (method, route, payload) => {
    const response = await fetch(`${server}${route}`, {
      method,
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
      body: payload == null ? undefined : JSON.stringify(payload),
    });
    const body = await response.json().catch(() => ({}));
    if (!response.ok) {
      const error = new Error(`${method} ${route} → ${response.status} ${body.code || ''} ${body.error || ''}`.trim());
      error.code = body.code;
      throw error;
    }
    return body;
  };
}

async function uploadFile(call, build, file, fromBuild) {
  const ticket = await call('POST', '/api/app/releases/upload-url', { platform: 'macos', build, fromBuild });
  const bytes = fs.readFileSync(file);
  const put = await fetch(ticket.uploadUrl, {
    method: 'PUT',
    headers: { 'Content-Type': ticket.contentType || 'application/octet-stream' },
    body: bytes,
  });
  if (!put.ok) throw new Error(`Upload of ${file} failed (${put.status}): ${await put.text()}`);
  return ticket.objectKey;
}

async function publish(args) {
  for (const name of ['server', 'build', 'api', 'zip', 'signature', 'length']) {
    if (!args[name]) throw new Error(`--${name} is required`);
  }
  const server = args.server.replace(/\/+$/, '');
  const token = await signIn(server);
  const call = client(server, token);

  // The server must already speak the build's API (deploy the server first).
  const status = await call('GET', '/api/system/status');
  if (Number(status.apiVersion) < Number(args.api)) {
    throw new Error(`The server speaks API ${status.apiVersion}; this build needs ${args.api}. Deploy the server first.`);
  }

  console.log(`Uploading ${args.zip} …`);
  const objectKey = await uploadFile(call, args.build, args.zip);
  const deltas = [];
  for (const spec of args.deltas) {
    const [fromBuild, file, edSignature, length] = spec.split(':');
    console.log(`Uploading delta from ${fromBuild} …`);
    deltas.push({
      fromBuild, objectKey: await uploadFile(call, args.build, file, fromBuild), edSignature, length: Number(length),
    });
  }
  const answer = await call('POST', '/api/app/releases', {
    platform: 'macos',
    build: args.build,
    version: args.version || args.build,
    apiVersion: Number(args.api),
    objectKey,
    length: Number(args.length),
    edSignature: args.signature,
    minimumSystemVersion: args.minOs || null,
    notes: args.notes || null,
    critical: Boolean(args.critical),
    deltas,
  });
  console.log(`Published ${answer.release.version} on ${server} — its Macs offer it within 4 hours, or at their next launch.`);
}

async function list(args) {
  const server = args.server.replace(/\/+$/, '');
  const call = client(server, await signIn(server));
  const body = await call('GET', '/api/app/releases?platform=macos');
  console.log(`${server} (API ${body.serverApiVersion})`);
  for (const r of body.releases) {
    console.log(`  ${r.build.padEnd(16)} ${r.state.padEnd(10)} ${r.offered ? 'offered' : '—'}  API ${r.apiVersion}  ${r.publishedAt}${r.critical ? '  critical' : ''}`);
  }
  if (!body.releases.length) console.log('  nothing published');
}

async function withdraw(args) {
  if (!args.build) throw new Error('--build is required');
  const server = args.server.replace(/\/+$/, '');
  const call = client(server, await signIn(server));
  await call('POST', `/api/app/releases/macos/${encodeURIComponent(args.build)}/withdraw`, {});
  console.log(`Withdrawn ${args.build} on ${server}. Macs already on it stay on it; publish a newer build to move them.`);
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  if (!args.server) throw new Error('--server is required');
  if (args.command === 'publish') return publish(args);
  if (args.command === 'list') return list(args);
  if (args.command === 'withdraw') return withdraw(args);
  throw new Error('Commands: publish, list, withdraw');
}

main().catch((error) => {
  console.error(`app-release: ${error.message}`);
  process.exit(1);
});
