'use strict';

// ---------------------------------------------------------------------------
// The local file store: where a server with no S3 bucket keeps uploaded files
// (photos, documents, 3D files), on the machine it runs on. Doc 20.
//
// Two states:
//
//   * Not set up (every server today, and any server with a bucket): files are
//     plain, under PAPER_UPLOAD_DIR, named by their object key. Unchanged.
//   * Set up (Settings → Storage, super admin): files are AES-256-GCM
//     encrypted, under a hidden folder in the chosen location, each named by a
//     keyed hash of its object key, ending .lsi. A limit is kept: an
//     upload that would pass it is refused. Nothing is ever deleted to make
//     room. Setting up moves the plain files in.
//
// The data key never sits in the database. On Windows it is wrapped by DPAPI
// (tied to the Windows account the server runs as) and the wrapped bytes are
// kept in the storage setting; elsewhere it is a 0600 file under
// ~/.paper/storage-keys. A recovery code — the key itself, in Crockford base
// 32 — is handed out once, when the store is set up, for a new PC or a lost
// account.
//
// Stored file: "LSE1" · iv (12) · tag (16) · ciphertext. The object key is
// the additional data, so a file renamed onto another key does not decrypt.
//
// Not covered: the SQLite database itself is not encrypted.
// ---------------------------------------------------------------------------

const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFile } = require('node:child_process');

const STORAGE_KEY = 'storage';
const MIN_LIMIT_BYTES = 2 * 1024 * 1024 * 1024;
const STORE_FOLDER = '.linesight';
// Every stored file, whatever it was: a Linesight file, no hint of its type.
const FILE_EXTENSION = '.lsi';
const MAGIC = Buffer.from('LSE1');
const OVERHEAD = MAGIC.length + 12 + 16;
const CROCKFORD = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

function refusal(statusCode, code, message) {
  const error = new Error(message);
  error.statusCode = statusCode;
  error.code = code;
  return error;
}

function parseJson(raw) {
  try {
    return raw ? JSON.parse(raw) : null;
  } catch (_) {
    return null;
  }
}

// --- recovery code ----------------------------------------------------------

/// 32 bytes as 52 Crockford characters, in groups of four.
function encodeRecoveryCode(key) {
  let bits = '';
  for (const byte of key) bits += byte.toString(2).padStart(8, '0');
  while (bits.length % 5) bits += '0';
  let out = '';
  for (let i = 0; i < bits.length; i += 5) out += CROCKFORD[parseInt(bits.slice(i, i + 5), 2)];
  return out.match(/.{1,4}/g).join('-');
}

/// The key a recovery code holds; null for anything that is not one. Reads
/// O as 0 and I/L as 1, and ignores dashes and spaces, as Crockford intends.
function decodeRecoveryCode(code) {
  const clean = String(code || '')
    .toUpperCase()
    .replace(/[\s-]/g, '')
    .replace(/O/g, '0')
    .replace(/[IL]/g, '1');
  if (clean.length !== 52) return null;
  let bits = '';
  for (const ch of clean) {
    const value = CROCKFORD.indexOf(ch);
    if (value < 0) return null;
    bits += value.toString(2).padStart(5, '0');
  }
  const bytes = [];
  for (let i = 0; i + 8 <= 256; i += 8) bytes.push(parseInt(bits.slice(i, i + 8), 2));
  return Buffer.from(bytes);
}

function keyCheckOf(key) {
  return crypto.createHmac('sha256', key).update('linesight:store-key-check:v1').digest('hex');
}

// --- key keeping ------------------------------------------------------------

function runPowerShell(script, input) {
  return new Promise((resolve, reject) => {
    const child = execFile(
      'powershell.exe',
      ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', script],
      { windowsHide: true, timeout: 20000 },
      (error, stdout) => (error ? reject(error) : resolve(String(stdout).trim())),
    );
    child.stdin.end(input);
  });
}

const DPAPI = (verb) => [
  'Add-Type -AssemblyName System.Security;',
  '$b=[Convert]::FromBase64String([Console]::In.ReadToEnd().Trim());',
  `$o=[System.Security.Cryptography.ProtectedData]::${verb}($b,$null,'CurrentUser');`,
  '[Console]::Out.Write([Convert]::ToBase64String($o))',
].join('');

/// Windows: DPAPI, for the account the server runs as. The wrapped bytes go
/// into the storage setting; only that account on that PC can unwrap them.
const dpapiKeyring = {
  kind: 'dpapi',
  async keep(key) {
    return { wrappedKey: await runPowerShell(DPAPI('Protect'), key.toString('base64')) };
  },
  async find(setting) {
    if (!setting.wrappedKey) return null;
    try {
      return Buffer.from(await runPowerShell(DPAPI('Unprotect'), setting.wrappedKey), 'base64');
    } catch (_) {
      return null;
    }
  },
};

/// Elsewhere: a file only the server's user can read, outside the database.
function fileKeyring(dir = process.env.PAPER_STORAGE_KEY_DIR || path.join(os.homedir(), '.paper', 'storage-keys')) {
  const fileFor = (check) => path.join(dir, `${String(check).slice(0, 16)}.key`);
  return {
    kind: 'file',
    async keep(key) {
      await fs.promises.mkdir(dir, { recursive: true, mode: 0o700 });
      await fs.promises.writeFile(fileFor(keyCheckOf(key)), key.toString('base64'), { mode: 0o600 });
      return {};
    },
    async find(setting) {
      try {
        return Buffer.from((await fs.promises.readFile(fileFor(setting.keyCheck), 'utf8')).trim(), 'base64');
      } catch (_) {
        return null;
      }
    },
  };
}

function defaultKeyring() {
  return process.platform === 'win32' ? dpapiKeyring : fileKeyring();
}

/// Marks [dir] hidden: the system+hidden attributes on Windows (the dot in
/// its name already hides it elsewhere).
function hideFolder(dir) {
  if (process.platform !== 'win32') return Promise.resolve();
  return new Promise((resolve) => {
    execFile('attrib', ['+h', '+s', dir], { windowsHide: true }, () => resolve());
  });
}

// --- disk -------------------------------------------------------------------

/// The nearest folder of [dir] that exists (a chosen location may not yet).
function existingAncestor(dir) {
  let current = path.resolve(dir);
  while (!fs.existsSync(current)) {
    const parent = path.dirname(current);
    if (parent === current) return current;
    current = parent;
  }
  return current;
}

/// Size and free space of the disk [dir] is on.
function diskOf(dir) {
  try {
    const stats = fs.statfsSync(existingAncestor(dir));
    return {
      totalBytes: Number(stats.blocks) * Number(stats.bsize),
      freeBytes: Number(stats.bavail) * Number(stats.bsize),
    };
  } catch (_) {
    return { totalBytes: 0, freeBytes: 0 };
  }
}

async function walk(root) {
  const files = [];
  async function visit(dir) {
    let entries;
    try {
      entries = await fs.promises.readdir(dir, { withFileTypes: true });
    } catch (_) {
      return;
    }
    for (const entry of entries) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) await visit(full);
      else if (entry.isFile()) files.push(full);
    }
  }
  await visit(root);
  return files;
}

async function sizeOf(root) {
  let total = 0;
  for (const file of await walk(root)) {
    total += (await fs.promises.stat(file).catch(() => ({ size: 0 }))).size;
  }
  return total;
}

// --- the store --------------------------------------------------------------

/// [legacyRoot]: where plain files live (PAPER_UPLOAD_DIR). [db]: {get, run}.
function createLocalStore({
  legacyRoot,
  db,
  keyring = defaultKeyring(),
  minLimitBytes = MIN_LIMIT_BYTES,
  now = () => new Date().toISOString(),
}) {
  const root = path.resolve(legacyRoot);
  let setting;       // the stored row's value, or null when not set up; undefined until read
  let version = 0;
  let key = null;    // the data key once found
  let usedBytes = null;

  function plainPath(objectKey) {
    const keyText = String(objectKey || '');
    const full = path.resolve(root, keyText);
    if (!keyText || keyText.includes('\0') || !full.startsWith(root + path.sep)) {
      throw refusal(400, 'invalid_object_key', 'Invalid object key.');
    }
    return full;
  }

  function storeDir(dir = setting.dir) {
    return path.join(path.resolve(dir), STORE_FOLDER);
  }

  function hiddenPath(objectKey, dir) {
    const name = crypto.createHmac('sha256', key).update(`name:${objectKey}`).digest('hex');
    return path.join(storeDir(dir), name.slice(0, 2), `${name}${FILE_EXTENSION}`);
  }

  async function load() {
    if (setting !== undefined) return setting;
    const row = await db.get('SELECT value_json, version FROM workspace_settings WHERE key = ?', [STORAGE_KEY]);
    setting = parseJson(row?.value_json);
    version = row ? Number(row.version || 0) : 0;
    return setting;
  }

  async function save(next, userId) {
    await db.run(
      `INSERT INTO workspace_settings (key, value_json, version, updated_by, updated_at)
       VALUES (?, ?, 1, ?, ?)
       ON CONFLICT(key) DO UPDATE SET
         value_json = excluded.value_json,
         version = workspace_settings.version + 1,
         updated_by = excluded.updated_by,
         updated_at = excluded.updated_at`,
      [STORAGE_KEY, JSON.stringify(next), userId ?? null, now()],
    );
    setting = next;
    version += 1;
  }

  /// The data key; refuses when the store is set up but its key cannot be
  /// found (another PC or Windows account: the recovery code brings it back).
  async function needKey() {
    if (key) return key;
    const found = await keyring.find(setting);
    if (!found || keyCheckOf(found) !== setting.keyCheck) {
      throw refusal(503, 'storage_locked', 'Stored files are locked. Enter the recovery code in Settings → Storage.');
    }
    key = found;
    return key;
  }

  async function used() {
    if (usedBytes == null) usedBytes = await sizeOf(storeDir());
    return usedBytes;
  }

  function encrypt(objectKey, plain) {
    const iv = crypto.randomBytes(12);
    const cipher = crypto.createCipheriv('aes-256-gcm', key, iv);
    cipher.setAAD(Buffer.from(String(objectKey)));
    const body = Buffer.concat([cipher.update(plain), cipher.final()]);
    return Buffer.concat([MAGIC, iv, cipher.getAuthTag(), body]);
  }

  function decrypt(objectKey, stored) {
    if (stored.length < OVERHEAD || !stored.subarray(0, 4).equals(MAGIC)) {
      throw refusal(500, 'storage_corrupt', 'A stored file could not be read.');
    }
    const decipher = crypto.createDecipheriv('aes-256-gcm', key, stored.subarray(4, 16));
    decipher.setAAD(Buffer.from(String(objectKey)));
    decipher.setAuthTag(stored.subarray(16, 32));
    return Buffer.concat([decipher.update(stored.subarray(32)), decipher.final()]);
  }

  async function writeEncrypted(objectKey, plain, dir) {
    const target = hiddenPath(objectKey, dir);
    await fs.promises.mkdir(path.dirname(target), { recursive: true });
    const sealed = encrypt(objectKey, plain);
    const temp = `${target}.${crypto.randomBytes(4).toString('hex')}.part`;
    await fs.promises.writeFile(temp, sealed);
    await fs.promises.rename(temp, target);
    return sealed.length;
  }

  // --- what the upload paths call --------------------------------------------

  /// Throws 400 for a key that climbs out of the store; the same check the
  /// plain store has always made.
  function assertKey(objectKey) {
    plainPath(objectKey);
  }

  function full() {
    return refusal(507, 'storage_full', 'Storage is full. Raise the limit in Settings → Storage, or remove files.');
  }

  /// Refuses [bytes] more when they would pass the limit (nothing to check
  /// before the store is set up).
  async function assertRoom(bytes) {
    if (!(await load())) return;
    if ((await used()) + Number(bytes || 0) + OVERHEAD > setting.limitBytes) throw full();
  }

  async function write(objectKey, buffer) {
    assertKey(objectKey);
    if (!(await load())) {
      const target = plainPath(objectKey);
      await fs.promises.mkdir(path.dirname(target), { recursive: true });
      await fs.promises.writeFile(target, buffer);
      return;
    }
    await needKey();
    const target = hiddenPath(objectKey);
    const before = (await fs.promises.stat(target).catch(() => null))?.size || 0;
    const usage = await used();
    if (usage - before + buffer.length + OVERHEAD > setting.limitBytes) {
      throw full();
    }
    const written = await writeEncrypted(objectKey, buffer);
    usedBytes = usage - before + written;
  }

  async function read(objectKey) {
    assertKey(objectKey);
    if (await load()) {
      await needKey();
      const stored = await fs.promises.readFile(hiddenPath(objectKey)).catch(() => null);
      if (stored) return decrypt(objectKey, stored);
    }
    return fs.promises.readFile(plainPath(objectKey)).catch((error) => {
      if (error.code === 'ENOENT') return null;
      throw error;
    });
  }

  async function exists(objectKey) {
    assertKey(objectKey);
    if (await load()) {
      await needKey();
      if (fs.existsSync(hiddenPath(objectKey))) return true;
    }
    return fs.existsSync(plainPath(objectKey));
  }

  async function remove(objectKey) {
    assertKey(objectKey);
    const gone = (file) => fs.promises.unlink(file).catch((error) => {
      if (error.code !== 'ENOENT') throw error;
    });
    if (await load()) {
      await needKey();
      const target = hiddenPath(objectKey);
      const size = (await fs.promises.stat(target).catch(() => null))?.size || 0;
      await gone(target);
      if (usedBytes != null) usedBytes = Math.max(0, usedBytes - size);
    }
    await gone(plainPath(objectKey));
  }

  // --- what Settings → Storage calls -----------------------------------------

  /// The pane's picture. [dir]: a location being considered, whose disk the
  /// slider is drawn against.
  async function status({ dir } = {}) {
    const current = await load();
    const where = dir ? path.resolve(String(dir)) : (current ? current.dir : root);
    let keyReady = false;
    if (current) keyReady = Boolean(await needKey().catch(() => null));
    return {
      configured: Boolean(current),
      dir: current ? current.dir : null,
      suggestedDir: root,
      limitBytes: current ? current.limitBytes : null,
      usedBytes: current ? (keyReady ? await used() : await sizeOf(storeDir())) : await sizeOf(root),
      minLimitBytes,
      disk: { dir: where, ...diskOf(where) },
      keyReady,
      keyKeptBy: current ? current.keyWrap : keyring.kind,
      version,
    };
  }

  async function assertWritable(dir) {
    if (!path.isAbsolute(dir)) {
      throw refusal(400, 'dir_not_absolute', 'Choose a full folder path.');
    }
    try {
      await fs.promises.mkdir(dir, { recursive: true });
      const probe = path.join(dir, `.probe-${crypto.randomBytes(4).toString('hex')}`);
      await fs.promises.writeFile(probe, '');
      await fs.promises.unlink(probe);
    } catch (_) {
      throw refusal(400, 'dir_not_writable', 'Linesight cannot write to that folder.');
    }
  }

  function assertLimit(limitBytes, { dir, usedBytes: inUse, alreadyOnDisk }) {
    if (!Number.isSafeInteger(limitBytes) || limitBytes < minLimitBytes) {
      throw refusal(400, 'limit_too_small', 'Give Linesight at least 2 GB.');
    }
    if (limitBytes < inUse) {
      throw refusal(400, 'limit_below_used', 'The limit is below what is already stored.');
    }
    // What the disk could still hold for the store: its free space plus what
    // the store already takes there.
    const room = diskOf(dir).freeBytes + alreadyOnDisk;
    if (limitBytes > room) {
      throw refusal(400, 'limit_over_disk', 'That disk does not have that much free space.');
    }
  }

  /// Sets the store up, or changes its folder or limit. Answers the status;
  /// on the first set up also `recoveryCode`, which is never given again.
  async function configure(input = {}, { userId = null } = {}) {
    const current = await load();
    if (input.expectedVersion != null && Number(input.expectedVersion) !== version) {
      throw refusal(409, 'storage_changed', 'Storage settings were changed by someone else. Reload them.');
    }
    const asked = String(input.dir || current?.dir || '').trim() || root;
    if (!path.isAbsolute(asked)) {
      throw refusal(400, 'dir_not_absolute', 'Choose a full folder path.');
    }
    const dir = path.resolve(asked);
    const limitBytes = Number(input.limitBytes ?? current?.limitBytes);
    await assertWritable(dir);

    if (!current) {
      const plainBytes = await sizeOf(root);
      assertLimit(limitBytes, { dir, usedBytes: plainBytes, alreadyOnDisk: 0 });
      const fresh = crypto.randomBytes(32);
      const kept = await keyring.keep(fresh);
      key = fresh;
      const next = { dir, limitBytes, keyWrap: keyring.kind, keyCheck: keyCheckOf(fresh), ...kept };
      await fs.promises.mkdir(storeDir(dir), { recursive: true });
      await hideFolder(storeDir(dir));
      // The plain files are copied in and each read back; only once all are
      // in and the setting is saved do the plain copies go. A failure part
      // way leaves the plain files as they were.
      const moved = [];
      let total = 0;
      try {
        for (const file of await walk(root)) {
          if (file.startsWith(storeDir(dir) + path.sep)) continue;
          const objectKey = path.relative(root, file).split(path.sep).join('/');
          const plain = await fs.promises.readFile(file);
          total += await writeEncrypted(objectKey, plain, dir);
          const back = decrypt(objectKey, await fs.promises.readFile(hiddenPath(objectKey, dir)));
          if (!back.equals(plain)) throw refusal(500, 'storage_move_failed', 'A file could not be moved.');
          moved.push(file);
        }
        await save(next, userId);
      } catch (error) {
        key = null;
        setting = undefined;
        await fs.promises.rm(storeDir(dir), { recursive: true, force: true }).catch(() => {});
        throw error;
      }
      for (const file of moved) await fs.promises.unlink(file).catch(() => {});
      usedBytes = total;
      return { ...(await status()), recoveryCode: encodeRecoveryCode(fresh) };
    }

    await needKey();
    const inUse = await used();
    const moving = path.resolve(dir) !== path.resolve(current.dir);
    assertLimit(limitBytes, { dir, usedBytes: inUse, alreadyOnDisk: moving ? 0 : inUse });
    if (moving) {
      const from = storeDir(current.dir);
      const to = storeDir(dir);
      if (to.startsWith(from + path.sep) || from.startsWith(to + path.sep)) {
        throw refusal(400, 'dir_inside_store', 'Choose a folder outside the current one.');
      }
      await fs.promises.mkdir(to, { recursive: true });
      await hideFolder(to);
      for (const file of await walk(from)) {
        const target = path.join(to, path.relative(from, file));
        await fs.promises.mkdir(path.dirname(target), { recursive: true });
        await fs.promises.copyFile(file, target);
      }
      for (const file of await walk(from)) await fs.promises.unlink(file);
      await fs.promises.rm(from, { recursive: true, force: true });
      usedBytes = null;
    }
    await save({ ...current, dir, limitBytes }, userId);
    return status();
  }

  /// Brings the key back from its recovery code (a new PC, a new Windows
  /// account) and keeps it again for this one.
  async function recover(code, { userId = null } = {}) {
    const current = await load();
    if (!current) throw refusal(400, 'storage_not_set_up', 'Storage is not set up.');
    const candidate = decodeRecoveryCode(code);
    if (!candidate || keyCheckOf(candidate) !== current.keyCheck) {
      throw refusal(400, 'recovery_code_wrong', 'That recovery code does not match.');
    }
    const kept = await keyring.keep(candidate);
    key = candidate;
    const { wrappedKey: _old, ...rest } = current;
    await save({ ...rest, keyWrap: keyring.kind, ...kept }, userId);
    return status();
  }

  return {
    assertKey,
    assertRoom,
    write,
    read,
    exists,
    remove,
    status,
    configure,
    recover,
    /// For a cached server state after the row changed underneath (tests).
    forget() {
      setting = undefined;
      key = null;
      usedBytes = null;
    },
  };
}

module.exports = {
  FILE_EXTENSION,
  MIN_LIMIT_BYTES,
  STORE_FOLDER,
  createLocalStore,
  decodeRecoveryCode,
  encodeRecoveryCode,
  fileKeyring,
};
