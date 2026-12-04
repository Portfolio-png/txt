# 14 — Offline data and versions

What is kept on a computer or phone, what happens to it when the server or the
app is updated, and the rules that stop an update from losing work. Started
2026-12-04 from the owner's questions: "what happens to the local store when we
push to AWS?", "what if there's a change in schema?", and "what if there are
unsaved and unsynced changes — wiping just because the stamp doesn't match
won't work. Then there are migration issues too."

## The one rule

**Copies may be thrown away. Unsent work may not.**

| What | Where (app support folder) | Kind | When it's lost |
|---|---|---|---|
| Replica | `replica/<workspace>/paper_local.db` | Copy | Nothing is lost: the server has every row and sends it again |
| Raw-plan copy | `die_raw_plans/<workspace>.json` | Copy (read only, 30 days) | Nothing is lost: replaced on the server's answer |
| Page cache (ETag) | memory | Copy | Nothing is lost |
| **Outbox** | `outbox/<workspace>/paper_outbox.db` | **Unsent work, the only copy** | Lost for good, so it is never deleted |
| Typed but not saved (sheet, held die drafts) | memory | Unsent work | The leave guard and quit guard ask before dropping it |

`<workspace>` = server + user (`workspace_namespace.dart`).

## How each update is handled

```mermaid
flowchart TD
  A[App opens] --> B{Replica stamp = this build's?}
  B -- yes --> C[Use it; catch up from its cursor]
  B -- no stamp, same tables --> C
  B -- other build / other tables --> D[Delete the replica file only] --> E[Empty replica: no cursor] --> F[Catch-up takes a fresh copy]
  A --> G{Outbox file version < this build's?}
  G -- yes --> H[VACUUM INTO backups/paper_outbox.vN.time.db] --> I[Run ADD-ONLY steps in one transaction]
  G -- no --> J[Open as is; an older build keeps every column]
  I --> K[Send queue, oldest first]
  J --> K
  K --> L[Each entry sent with X-Paper-Api-Version = the version it was RECORDED at]
  L --> M{Server}
  M -- version newer than the server --> N[409 api_version_ahead: entry waits, in order; NOT kept by idempotency]
  M -- version older than OLDEST_CONVERTIBLE --> O[409 api_version_too_old: conflict, a person checks and saves again]
  M -- otherwise --> P[idempotency check on the body AS SENT] --> Q[upcasters convert v to v+1 ... current] --> R[handler]
```

### 1. Replica stamp: `LocalDatabaseHelper.openAt`

- The stamp is `v<schemaVersion>:<FNV-1a of schemaStatements>`, kept in
  `sync_metadata.snapshot_version`. Changing a table changes the stamp
  automatically. Bump `schemaVersion` by hand only when every replica must be
  rebuilt for a reason the tables don't show, for example a screen starts
  reading a `raw_payload_json` field that old rows lack.
- A replica made before stamps existed (no stamp, `user_version` 1) is
  **adopted** when its tables and columns are exactly the ones this build makes.
  So the update causes no re-download on the client's slow line.
- If the stamp doesn't match, the replica **file** is deleted and recreated
  empty. With no cursor, the catch-up takes a fresh copy. The outbox is in
  another folder, so this can never reach it.
- `ReplicaSyncService.resync()` (delete the whole folder) still has no callers.
  Reaching for it is fine for the same reason.

### 2. API version on every request and every outbox entry

- `kPaperApiVersion` (core_erp `lib/core/sync/api_version.dart`) mirrors the
  backend's `API_VERSION` (`kernel/api-versions.js`). Bump both together.
- `AuthenticatedHttpClient` adds `X-Paper-Api-Version` to every request, unless
  one is already set.
- `client_outbox.api_version` is the version an entry was **recorded** at. The
  outbox sends that, never the sending build's version: the payload is still in
  the shape of the build that recorded it. Rows from before the column read as 1.
- The app never rewrites a queued payload. Converting it is the server's job.

### 3. Server conversion: `kernel/api-versions.js` + `kernel/api-upcasters.js`

- `gate` runs **before** idempotency. Idempotency keeps every 4xx for its key,
  so a "server too old" refusal kept there would be replayed after the server
  was updated.
- `upcast` runs **after** idempotency. The key's fingerprint is taken of the body
  as sent. Converted first, the same entry sent before and after an update would
  look like a reused key (422).
- A request with no header counts as version 1 (every build before the header).
  A script that sends a newer shape must say so in the header.
- `GET /api/system/api-versions` (admin) lists the upcasters and who still sends
  each version (`api_versions_seen`, one write per user per version every
  10 minutes). Use it to decide when an upcaster can go.

### 4. Outbox upgrades: add only, backup first (`OutboxStore.openAt`)

- `schemaVersion` = 2. `upgrades[2]` adds `api_version`.
- `checkAdditive` allows only `ALTER TABLE … ADD COLUMN`,
  `CREATE TABLE IF NOT EXISTS` and `CREATE [UNIQUE] INDEX IF NOT EXISTS`, one
  statement each. A test holds every step to this.
- An `ADD COLUMN` that's already there is skipped. That covers a file an older
  build reopened and a newer build opens again.
- Before any upgrade: `VACUUM INTO backups/paper_outbox.v<old>.<UTC time>.db`.
  The newest 3 are kept. A failed backup doesn't stop the upgrade: the steps are
  additive and run in one transaction, and an outbox that won't open would leave
  every unsent write unsent.
- On a downgrade (an older build opens a newer file), everything is kept.
- A test holds that the steps lead to the same table a new install gets.

## Changing a request's shape: the procedure

1. **Prefer adding.** A new optional field needs no version and no upcaster.
2. For a rename or a changed meaning: bump `API_VERSION` **and**
   `kPaperApiVersion`, and add `{ from, method, path, up(body) }` to
   `kernel/api-upcasters.js`. `up` is pure, leaves an already-new body alone,
   and throws when it can't convert honestly.
3. **Deploy the server before the app.** An app ahead of its server has its
   writes refused with `api_version_ahead`; outbox writes wait for the server.
4. Remove an upcaster only when `GET /api/system/api-versions` shows nobody
   sending its version for long enough. Then move `OLDEST_CONVERTIBLE` past it.
   Queued writes older than that become conflicts for a person, never silent
   drops.

## Checklist

- [x] Replica stamp + rebuild of the replica file only; unstamped replicas with the same tables adopted (`replica_schema_stamp_test.dart`, 6)
- [x] `X-Paper-Api-Version` on every request; outbox entries keep their recorded version (`outbox_versions_test.dart`)
- [x] Server gate before idempotency, conversion after; `api_version_ahead` / `too_old` / `conversion_failed` / `invalid`; versions-seen report (`api-versions.test.js`, 13)
- [x] Outbox add-only upgrades with a VACUUM INTO backup, idempotent steps, downgrade keeps all (`outbox_versions_test.dart`, 12 in all)
- [ ] Sync Health: show replica rebuilds (`LocalDatabaseHelper.lastRebuildReason`) and outbox entries waiting on `api_version_ahead`
- [ ] Raw-plan copy: format version + per-entry parsing (a bad entry drops the whole file today; harmless, it's a copy)
- [ ] A "resend everything" signal from the server after a migration that adds columns (old replica rows keep JSON without the new field until they change)

## Bugs log

- **B-14.1 (caught by its own test, fixed before commit).** The first version
  adopted any unstamped replica when this build's statements matched a
  remembered fingerprint. That never looked at the file, so a replica with
  different tables would have been kept. Now the file's tables and columns are
  compared with an empty copy built from `schemaStatements`.
- **B-14.2 (caught by its own test).** `X-Paper-Api-Converted` used `→`. Node
  refuses non-ASCII header values, the throw landed in the conversion's catch,
  and every converted write was refused as `api_version_conversion_failed`. It
  is ASCII `->` now.
