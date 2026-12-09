# 18 — Local-first writes: every save finishes on the Mac

Living tracking doc (plan · checklist · flowchart · bugs). Start here after a context loss.

## Why

Owner, 2026-12-08: "my client has 100 Mbps of speed, but it fluctuates… from 0 to 100 in a
second or two… make the whole app local, and according to the events, queue it so that it
reaches the server… it will happen in the background. Let the user see what he is doing."

What was true when this started:

- **Reads are local** (Tier 3 replica, doc 04/05): lists and dropdowns read `paper_local.db`.
  Some detail reads still go to the network (e.g. `GET /api/items/:id` before an item save).
- **Writes are not.** About 190 write calls across 23 features go straight to the server and
  wait. `AuthenticatedHttpClient` retries a write that cannot get through after 1, 2, 3, 5, 8
  and 13 s — up to ~32 s of spinner on a connection that drops out. That is the spinner the
  client sees.
- **Only challans use the outbox** (doc 14), and even they wait for the server while it is
  reachable; they queue only once it is not.
- One office, managers and admin staff: no two people edit the same record at once (owner).
  So last-write-wins in queue order is acceptable; the server still enforces every rule.

## Decisions (owner, 2026-12-08)

| Question | Decision |
|---|---|
| Numbers only the server hands out (Part Code, challan no., order no.) before sync | Show **"Pending"**; fills in by itself once the server has it. Never invented on the Mac. |
| A queued save the server later refuses | **Keep the record on screen, marked red "Not saved"** with the reason; listed in the Action Center with Fix / Send again / Discard. Nothing typed is lost. |
| Order | Shared mechanism → **item sheet + items first** → clients/vendors → WorkForce → machines/dies → stock, orders, challans, production. |

## Design

```mermaid
flowchart LR
  U[Button: Save] --> R[Repository.record]
  R -->|1 entry, own key| O[(Outbox file<br/>per user)]
  R -->|preview row| V[Overlay]
  R -->|returns at once| U
  O -->|background, FIFO,<br/>retry with backoff| S[Server]
  S -->|answer: real id, codes| O
  S -->|changelog → SSE / catch-up| P[(Replica)]
  P --> M[Reads = replica + overlay]
  V --> M
  O -->|refused| A[Action Center: Not saved<br/>row marked red]
```

1. **Record, don't wait.** `OutboxSyncEngine.record(...)` stores the write and returns; the
   drain runs in the background (strict FIFO, backoff 1 s → 30 s, idempotency key = entry id,
   already built). The old `submit` (waits while online) stays for callers that need the
   server's answer now.
2. **Temporary ids.** A create gets id `-seq` until the server answers. Later writes that
   name it carry `{ref:<entry id>}` in the endpoint **or anywhere in the JSON body**; resolved
   at send time. A refused parent refuses its dependents (already built for endpoints).
3. **Overlay.** Every unsynced entry carries a preview: `{table, key, op: upsert|delete,
   row}` where `row` is the replica's own payload shape. `ReplicaReader` lays the overlay over
   replica rows (fold by key in queue order). After sync the server's answer replaces the
   preview row (temp id → real id) until the replica has caught up, then the entry drops out.
   A local write no longer sends reads to the network.
4. **When it happened.** Each entry sends `X-Paper-Occurred-At` (the moment of Save on the
   Mac); the server stamps activity/Track with it, so a save that waited in the queue is not
   recorded as happening when it arrived (design-philosophy §6: occurred vs recorded).
5. **Status everywhere.** A pill in the sidebar: *All saved* · *Saving 3…* · *Offline — 5
   waiting* · *2 not saved* (opens the Action Center). Rows waiting show a small clock;
   refused rows a red mark.
6. **Refused saves.** `conflict` entries → Action Center **Not saved** tab: what was typed,
   the server's reason, Fix (opens the record), Send again, Discard.
7. **Stays online** (needs the server's answer to mean anything): sign-in, accounts and
   permissions, Clear data / Factory reset, Delete all, reports / PDFs / exports, barcode
   lookups. These say plainly when the server cannot be reached.
8. **Files.** Photos and documents are copied next to the outbox and uploaded in the
   background (presign at send time), shown from the local copy meanwhile.

Rule kept from doc 14: **unsent work never lives in the replica** (it is disposable). The
overlay is read from the outbox file.

## Checklist

### Phase 0 — shared mechanism
- [x] `OutboxSyncEngine.record()` returns at once, drains in the background; `pathId` / `bodyId` give a temp id as `{ref:}` (or the server id once known) — `local_first_writes_test.dart`
- [x] `{ref:}` resolved anywhere in the JSON body as well as the endpoint; a refused parent refuses its dependents
- [x] Outbox file v3 (add-only): `preview_table`, `preview_key`, `change_id`; old v2 file upgrades with rows kept (test)
- [x] `PendingOverlay` (core/sync/pending_overlay.dart): folds queue entries per record; temp→server id; a synced write shows the server's answer until the replica cursor reaches its change id, then drops out
- [x] `ReplicaReader.readAll/readOne` lay the overlay over replica rows (changed, removed, new); `readOne` answers a queued record even offline
- [x] Server: `X-Paper-Change-Id` on every write answer; `X-Paper-Occurred-At` stamps Track's `created_at` (receivedAt kept in details) — `backend/test/local-first-writes.test.js`
- [x] Engine stops cleanly when disposed mid-send (sign-out) — found by the tests (L3)
- [x] `SyncStatusPill` in the sidebar (All saved · Saving n… · Offline — n waiting · n not saved → Action Center) — `sync_status_and_not_saved_test.dart`
- [x] `PendingMark` widget for rows (clock / red Not saved)
- [x] Action Center **Not saved** tab (only while something was refused): reason, Send again, Discard after asking. *Fix (open the record) comes with each module.*
- [x] Writes outside the outbox keep the 1–13 s restart retry: they are the online-only actions (sign-in, wipes, reports), where waiting for the server is the point. Every save moved to `record()` no longer goes through it.

### Phase 1 — item sheet + items
- [x] Inventory of every write the sheet makes (item, deal, raw plan per die, section tree, property columns, parties/people from the sheet, groups from the sheet, photos) — below
- [x] The replica holds each part's **full record** (`GET /api/items/:id` = item + `dieRawPlans` + `routes`; first load `/api/items?full=1`; replica `schemaVersion` 2) — `backend/test/local-first-writes.test.js`
- [x] Migration 064: a raw plan, route or route step changing announces its part (`trg_derived_*_items_*`), so the copy's full record follows
- [x] Item detail reads local: `getItemFresh` / the save's starting record from the copy, server only when the copy does not hold the part whole (R1/R2 gone)
- [x] Raw plans (R6) and routes (R7) open from the copy, then one quiet 10 s check — no spinner, no retry loop; the sheet takes the server's only when it differs and nobody is typing
- [x] createItem / updateItem recorded with a full-record preview (`item_record_preview.dart`); every one-field write (dies, machines, raw sheet, Developed For) rides on updateItem; no `_wrote` (R3 gone) — `local_first_item_saves_test.dart`
- [x] Part Code "Pending" on a new part; the status bar says it was saved on this computer
- [x] A new part's temp id: later saves of it queue with `{ref:}`; the sheet rows, the raw/route/tree sections and the items list follow `PendingOverlay.renumbered` to the server's id
- [x] Section tree, raw plan per die, route save / declare version recorded (routes previewed by the server's own rules; "already active" refused here at once)
- [x] Deals' people, property columns recorded — people ride inside the company's row (`local_clients`, answer is the person: `answerIsRecord: false`), the first active one mirrored as the main contact; property columns get their own replica table `local_item_sheet_properties` (`REPLICA_LISTS.item_sheet_properties`) and `LocalFirstSheetPropertyRepository` (`property_exists`, `default_property` refused here) — `local_first_sheet_saves_test.dart`
- [x] Parties / people / groups / dies / machines created from the sheet recorded — `QueuedSave` (core/sync/queued_save.dart) is the one-record save every repository uses; a new top-level group is filed under Primary Group as the server files it; same-name company, die code and machine asset id refused here with the server's codes; the item body names them by `{ref:}` (groupId, dieIds, machineIds, deal clientId / contactIds) — `local_first_sheet_saves_test.dart`, `local_first_item_saves_test.dart`, root `local_first_die_machine_saves_test.dart`
- [x] Photos in the background — a photo is one queue entry (`assets.upload`) whose body is the upload intent and whose bytes (photo + small copy) sit beside it in the outbox file (`client_outbox_files`, outbox v4, add-only); at send time `AssetUploadStep` runs intent → PUT to storage → complete, so the storage link is always fresh; storage refusing the bytes or an expired session goes again later, the server's own refusal (photo limit) is a person's decision; a lost answer is safe (the server finds the photo by its fingerprint). Shown at once from its bytes with the clock (slot, gallery, the sheet's photo section); the gallery's removals and order queue too, the order naming new photos by `{ref:}`; a part saved here and not numbered yet takes photos (they wait for it). Documents still go straight (not a photo) — `photo_queue_test.dart`
- [x] Files kept on this computer — `FileCache` (core/media/file_cache.dart): memory (96 MB, LRU) + disk per workspace (1 GB, oldest-read trimmed), keyed by the asset (`asset:<id>[:thumb]`) or the link without its signature, so a fresh signed link is the same file; the same file asked twice at once is downloaded once; what is saved here goes in before it is sent, so it is never downloaded back. `PaperImage` (core/media/paper_image.dart) draws from it in the first frame and downloads only on a miss — every `Image.network` in the desktop and phone apps (35 places: parts, companies, people, departments, sets, dies, machines, groups, challans, templates) is now one. A record's photo list and the photo index are kept too (`json:` keys), so a gallery or slot opens with what was last seen and the server is checked quietly after — `local_files_test.dart`
- [x] Documents through the queue — a company document's upload, rename and removal are queue entries (upload = `assets.upload` with `documentTitle`); the list shows the change at once (a new one marked "saved on this computer, sending…", a refused one red); the list last read opens at once next time; opening a document reads the copy saved here or opened before (images in the dialog, other files with the Mac's own app from a named file), downloading once otherwise — `local_files_test.dart`
- [ ] Files saved with a record (`/api/upload/generic`) — the mechanism is built (Phase 2: `GenericUploadStep` + `paper-file:` in the body); clients and vendors use it. People's photos and IDs, set photos, CAD, PO documents, template backgrounds and die photos switch on (`queued: true`) as their module's save moves
- [ ] E2E on a throttled link (backend/test/benchmarks/throttle-proxy.js) — save while 0 Mbps, see it land

### Phase 2 — clients, vendors (contacts), WorkForce, units, groups
- [x] Clients: edit, archive, restore, remove and a person archived are queue entries (`LocalFirstClientRepository`); with create, people added and changed (Phase 1) nothing a company's screen saves waits for the server. Same name, and the same GST at the same address, refused here at once from the copy (the server's `findClientDuplicate`); an archive the server refuses (`client_in_use`) comes back red. Archiving the first call hands it to the longest-standing person, as the server does — `local_first_party_saves_test.dart`
- [x] Vendors: create, edit, remove queued (`LocalFirstVendorRepository`, bodies shared with the API repository: `ApiVendorRepository.createBody/updateBody`); same duplicate rule here; vendor groups stay online (not replicated) and refuse a vendor not numbered yet, saying so
- [x] Files saved in a record — a logo or photo picked in the client or vendor editor is its own queue entry (`uploads.generic`, `GenericUploadStep`: `/api/upload/generic` → PUT → `{url}`); the field carries `paper-file:<entry>` meanwhile, drawn from `FileCache`, and the engine fills in the upload's link when the record's save goes out (a refused file refuses the save, saying why). Sub-contractors' photo still uploads straight (their saves are not queued)
- [x] A removal the server refuses keeps the record listed (the server still has it) and red in the Action Center — `ReplicaReader` (L16)
- [x] WorkForce: the people join the replica (`REPLICA_LISTS.employees` → `local_employees`, list refetch; their triggers were already there from 058, now also in `TRIGGER_LOGGED_TABLES` so the trash no longer logs them twice). `LocalFirstDepartmentsRepository`: departments made / renamed / removed and people added / edited / moved / removed are queue entries (`DepartmentsRepository.employeeBody` shared); a department made here can take people at once (`{ref:}`); name required and dates (YYYY-MM-DD, leaving not before joining) checked here; a login (an account) stays online and waits for a person not numbered yet, saying so. Department and people pictures (photo, Aadhar, PAN) queue with the save — `local_first_workforce_saves_test.dart`
- [x] A save that cannot use the copy (not ready yet) goes straight, but never with a picture still waiting here (`GenericUploadStep.refuseWaitingFiles`); a save's starting row is read even while the copy catches up (`ReplicaReader.readOne(evenIfBehind:)`) so that is rare
- [ ] Sub-contractors (no replica table yet), vendor groups, units, groups' own screen
### Phase 3 — machines, dies, die makers, process routes
### Phase 4 — stock, orders, challans (switch to record), production, jobs

## Progress

```mermaid
flowchart TD
  a[2026-12-08 found: writes online + 32 s retry] --> b[decisions: Pending / red / sheet first]
  b --> c[Phase 0: mechanism]
  c --> c1[server: change id + occurred-at]
  c --> c2[outbox v3: record, refs in bodies, previews]
  c --> c3[overlay over replica reads]
  c --> c4[pill, row mark, Not saved tab]
  c4 --> d[Phase 1: item sheet inventory]
  d --> e1[full record in the replica + migration 064]
  d --> e2[raw plans + routes from the copy, quiet check]
  d --> e3[item / tree / raw plan / route saves recorded]
  e3 --> e4[temp id → server id followed by sheet + list]
  e4 --> e5[groups, companies, people, dies, machines, property columns recorded]
  e5 --> e6[photos queued: bytes in the outbox, steps run at send time]
  e6 --> e7[files kept on this computer: FileCache + PaperImage everywhere; documents queued]
  e7 --> e8[Phase 2: clients + vendors queued, record files via paper-file]
  e8 --> e9[WorkForce queued: employees in the replica]
  e9 --> f[next: sub-contractors, units, groups; Phase 3; E2E on a throttled link]
```

## Bugs found

| # | Found | What | Status |
|---|---|---|---|
| L1 | 2026-12-08 | Writes retry silently up to ~32 s behind the Save spinner on a dropping link | goes away per module as its saves move to `record()` |
| L2 | 2026-12-08 | Challan saves wait for the server whenever it is reachable; queue only when it is not | open (Phase 4) |
| L3 | 2026-12-08 | A background send still running when the outbox engine was disposed (sign-out) threw "Cannot add new events after calling close" | fixed (`_disposed` guard) |
| L4 | 2026-12-08 | Ran `dart format` over core/sync: reformatted 8 untouched files; restored after proving each was formatting-only | fixed (house rule) |
| L5 | 2026-12-08 | The bulk full-record load read `process_routes` straight from the items module; module-borders test caught it | fixed: asks `process_routes.network` at the desk (declared in server.js) |
| L6 | 2026-12-08 | `_loadRoute` read the route service outside its guard: a screen without one threw (65 sheet tests) | fixed: read inside the guard, as before |
| L7 | 2026-12-08 | A sent raw-plan / route write (answer is not the item) showed its preview's empty Part Code over the create's answer | fixed: the overlay keeps the newest server answer per record under later sent previews |
| L8 | 2026-12-08 | A variation node numbered on the Mac (negative id) would be refused by the contract (`min: 1`) on the next save | fixed: ids under 1 go out as new (`ItemVariationNodeRequest.toJson`). Two queued saves of a brand-new node re-create it once on the server (full replace); harmless for a part nothing uses yet |
| L9 | 2026-12-08 | A person added to a company made offline vanished from it once both were sent: the company's answer (`contacts: []`) was laid over the later person preview | fixed: a carried answer fills only fields the later preview left as the answered write had them (`PendingOverlay._shown`) |
| L10 | 2026-12-08 | Dies and machines answer with their id as text (`{die: {id: '503'}}`); the queue read numbers only, so a die made offline was never numbered and a part linking it waited for ever | fixed: `OutboxSyncEngine.idIn` reads text ids too (engine and overlay) |
| L11 | 2026-12-08 | A part saved offline (negative id) opened its photo gallery and uploaded under id `-5` | fixed: photo slots and the gallery wait for the server's number (`MiniPhoto.isWaiting`) |
| L12 | 2026-12-08 | The groups screen with covers read the server only: a group made offline showed an error and was missing | fixed: covers list + the queue's new groups; with the line down, the copy without covers |
| L13 | 2026-12-09 | A queued DELETE with no body went out as the JSON text `null`, which the server's parser refuses — the write would have been refused | fixed: the engine sends no body for `null` |
| L14 | 2026-12-09 | A send still out when the engine was disposed (sign-out) wrote to the closed outbox and threw | fixed: the drain stops quietly once disposed; the entry stays in flight on disk and `recover()` puts it back |
| L15 | 2026-12-09 | The photo index save timer ran in tests with nowhere to keep it, leaving a timer pending after the widget tree went | fixed: nothing is saved when files are not kept on disk (`FileCache.onDisk`) |
| L16 | 2026-12-09 | A queued removal the server refused (still in use) hid the record for good — the server still had it, and only Discard in the Action Center brought it back | fixed: `ReplicaReader` lists a refused removal's record from the copy, marked refused |
| L17 | 2026-12-09 | An edit made while the copy was catching up (a live change not applied yet) skipped the queue and went straight — with a picture picked here, the server would have stored its placeholder text | fixed: the save's starting row is read anyway; a straight save carrying a waiting picture is refused, saying why |
| L18 | 2026-12-09 | Employees had changelog triggers (058) but were not in `TRIGGER_LOGGED_TABLES`: a trash restore or delete logged each twice | fixed |
| L11 (update) | 2026-12-09 | Photo slots of a part not numbered yet were drawn disabled | superseded: with the queue they take photos, which wait for the part |

## Notes for the module phases

- **Phase 1 still goes to the server for:** company documents (named files, not photos). Part numbers were never on the sheet's save path: the sheet derives them
  from its own counters; only the catalog quick-entry dialog asks `nextPartIdentity`.
- A carried server answer fills in only what a later write left as the answered write had
  it (L9); an answer's id may be text (dies, machines — L10).
- A part the copy does not hold whole (a replica not re-taken yet after the v2 bump) saves
  the old way, so nothing is refused for lack of a copy.
- Schema snapshot re-recorded for migration 064's nine `trg_derived_*` triggers; contract
  snapshot for `process_routes.network` now used by items.

- A module's save becomes: build the replica-shaped row (the list DTO the replica stores),
  `engine.record(...)` with `OutboxPreview.upsert/delete`, return the domain object built
  from that row (temp id while new). Do **not** call `_reader.wrote(...)` for it: the
  overlay covers it, and marking the table behind would send reads to the network.
- After sync the overlay shows the server's answer row until the replica catches up. A write
  answer can be the detail DTO, not the list DTO; `fromJson` must accept both (check per
  module).
- Server-numbered fields (part code, challan/order no.) show "Pending" while the id is
  negative.

## Phase 1 inventory — what the item sheet writes and reads (2026-12-08)

28 kinds of write, all direct HTTP today. One "Save part" runs, in order: new Group/Type
(`POST /api/groups`, Type needs the Group's id) → each person line (`POST/PATCH
/api/clients/:id/contacts`) → the item (`POST /api/items` or full-replace `PATCH
/api/items/:id`, using the group, company and contact ids) → per held die `POST /api/dies`
then `PATCH /api/items/:id` (dieIds) → per held machine the same → `PUT
/api/items/:id/section-tree`. Save and close adds the raw sheet (`PATCH` penPaperBaseline
or `PUT /api/items/:id/die-raw-plans/:dieId`) and the route (`POST /api/items/:id/routes`).
Also: add company (`POST /api/clients`), add vendor / die maker / machine type / stage,
property columns (`/api/item-sheet-properties…`), photos (intent → presigned PUT →
complete → order), photo requests.

**Network reads that block a save or an open (as bad as the writes):**
- R1/R2 `GET /api/items/:id` before **every** item update and every single-field write
  (dies, machines, raw sheet, Developed For clear) — the replica's `local_items` holds the
  list DTO, which is not enough for a full-replace PATCH (B42). If the GET fails the save is
  refused.
- R3 `GET /api/items` after every item write (the table is marked behind).
- R6 die raw plans and R7 routes on opening a part (raw plans retry 1…13 s then every 15 s).
- R5 Track read during the duplicate / part-code check.

**What Phase 1 has to solve first:**
1. The item's full record kept locally (detail DTO per item, written from every read and
   every save answer), so updates start from it instead of R1/R2.
2. The chain of ids inside one Save: group → item → die → link. With `record()` each step
   returns a temp id and the next names it by `{ref:}`; the queue keeps them in order.
3. Part Code "Pending" on a new part until the server numbers it.
4. Raw plans and routes have no replica table: keep them in the outbox overlay under their
   own keys (`local_item_die_raw_plans`, `local_item_routes`), and the month-long raw-plan
   file stays the read-side copy.
5. Photos: copy the picked file into the outbox folder; upload steps run in the queue.
