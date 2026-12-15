# 20 · Local storage (CNC, server on the owner's PC)

Owner, 2026-12-16: "this app will be fully local … limiting storage … a slider
… at least 2 GB … ask for the file location … these files will be encrypted
and hidden from the user. … basically for Windows PC."

Decided with the owner:

- **Where it runs:** the server and database run on the CNC owner's Windows PC.
- **At the limit:** new files are refused. Nothing is ever deleted to make room.
- **Losing the key:** a recovery code, shown once when storage is set up, to
  write down or print.

## Plan

| Piece | Where | What |
|---|---|---|
| Store | `backend/kernel/local-store.js` | The only reader and writer of local files. It has two states: *not set up* (plain files under `PAPER_UPLOAD_DIR`, as before) and *set up* (encrypted, hidden, kept under a limit). |
| Encryption | same | AES-256-GCM. On disk: `LSE1` · iv 12 · tag 16 · ciphertext. The object key is the additional data, so a file renamed onto another key will not decrypt. File name = HMAC-SHA256(key, object key) + `.lsi`, in 256 shard folders. |
| Hidden | same | Folder `<chosen>\.linesight`, given `attrib +h +s` on Windows (the leading dot already hides it on Mac and Linux). |
| Key | same | 32 random bytes, never stored in the database. On Windows it is wrapped by DPAPI (CurrentUser, via `powershell.exe`) and the wrapped bytes go in the setting. Elsewhere it is a 0600 file in `~/.paper/storage-keys` (`PAPER_STORAGE_KEY_DIR`). `keyCheck` = HMAC of the key, stored so a code can be checked. |
| Recovery code | same | The key in Crockford base 32: 52 characters in groups of 4. It forgives O/0, I/L/1, dashes and spaces. It is returned only by the first `PUT /api/storage`. |
| Limit | same | At least 2 GB (`MIN_LIMIT_BYTES`), no less than what is already stored, and no more than free disk space plus what the store already holds there. It is checked on upload start (`/api/upload/generic`, when the size is known) and on the PUT of the bytes. Refusal: 507 `storage_full`. |
| Setting up | same | The plain files are copied in and each read back. The setting is saved, and only then are the plain copies deleted. A failure part way leaves the plain files alone. |
| Moving | same | A new folder copies every file, then removes the old folder. A folder inside the old one, or the other way round, is refused. |
| Setting | `workspace_settings` key `storage` | `{dir, limitBytes, keyWrap, keyCheck, wrappedKey?}`, version-checked (`expectedVersion` → 409 `storage_changed`). |
| API | `modules/settings/routes.js` | `GET /api/storage[?dir=]`, `PUT /api/storage`, `POST /api/storage/recover`. All are super admin only. A server with a bucket answers `available: false` and refuses changes (`storage_not_local`). The `storage` segment is in `MODULE_GATE_EXCLUDED_SEGMENTS`. |
| Server wiring | `server.js` | `localStore` replaces the direct `fs` calls in the local PUT, `assertS3ObjectExists`, `readS3ObjectBuffer` and `deleteStoredObjects`. `modules/assets/routes.js` GET serves `localStore.read`, with the type and name taken from the object key. |
| App | `core_erp/lib/features/storage/storage_settings.dart` | `StoragePane`: disk bar (Linesight / other / free), limit slider in whole GB (min 2), file location field plus Choose (system folder picker), Save / Set up storage, recovery code inline with Copy and "I have written it down", and Unlock with code when locked. |
| Shown where | `WorkspaceProfile.storageSettings` | `true` for CNC only; `app_sidebar.dart` filters the Settings pane. |

## Checklist

- [x] Store with plain / set-up states, encryption, hidden names, limit
- [x] Key kept outside the database (DPAPI on Windows, key file elsewhere)
- [x] Recovery code shown once; unlock with it
- [x] Plain files moved in on set up, safely
- [x] Folder move
- [x] API + super-admin gate + fixtures re-recorded
- [x] Settings → Storage pane (CNC)
- [x] Tests: `backend/test/local-store.test.js`, `core_erp/test/storage_settings_test.dart`, `test/workspace_type_test.dart`
- [ ] **Run on a real Windows PC** (W7): DPAPI wrap and unwrap through `powershell.exe`, `attrib +h +s`, folder picker, a path on another drive
- [ ] Restart the local test server so it has the new routes
- [ ] Encrypting the SQLite database itself (not done: only files are encrypted)

## Flow

```mermaid
flowchart TD
  A[Upload starts: /api/upload/generic] -->|size known| R{room under limit?}
  R -- no --> F[507 storage_full]
  R -- yes --> P[PUT signed /api/assets/local/key]
  P --> S{storage set up?}
  S -- no --> PL[plain file under PAPER_UPLOAD_DIR]
  S -- yes --> K{key found?}
  K -- no --> L[503 storage_locked → Settings: recovery code]
  K -- yes --> R2{room under limit?}
  R2 -- no --> F
  R2 -- yes --> E[AES-GCM → .linesight/ab/abcd….lsi]
```

## Bugs log

| Date | Bug | Fix |
|---|---|---|
| 2026-12-16 | A relative folder was accepted, because it was resolved before it was checked | Check `path.isAbsolute` on what was typed |
| 2026-12-16 | Owner asked for a file extension | Stored files are `<hash>.lsi` |
