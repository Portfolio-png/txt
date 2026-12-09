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
- [x] Files saved with a record (`/api/upload/generic`) & PO uploads (`/api/order-po-uploads/*`) — `GenericUploadStep` resolves `paper-file:<entry>` (signed URL) and `paper-file-key:<entry>` (`objectKey`); clients, vendors, WorkForce (people's photos and IDs), sub-contractors, dies (`die_form_screen.dart`), sets (`inventory_set_editor_dialog.dart`), and items (`items_screen.dart`: part/property images, attachments, CAD drawings) queue through it, and `orders_screen.dart` queues PO documents via `PoUploadStep` (`{ref:}` → `poDocumentIds` / `linkPoDocuments`). Challan template backgrounds stay online because their upload completes pixel geometry calibration on the server immediately (`local_first_phase4_test.dart`)
- [x] E2E on a throttled link (`backend/test/benchmarks/throttle-proxy.js`) — save while 0 Mbps, see it land once on a slow/lossy link (`backend/test/local-first-throttled-e2e.test.js`)

### Phase 2 — clients, vendors (contacts), WorkForce, units, groups
- [x] Clients: edit, archive, restore, remove and a person archived are queue entries (`LocalFirstClientRepository`); with create, people added and changed (Phase 1) nothing a company's screen saves waits for the server. Same name, and the same GST at the same address, refused here at once from the copy (the server's `findClientDuplicate`); an archive the server refuses (`client_in_use`) comes back red. Archiving the first call hands it to the longest-standing person, as the server does — `local_first_party_saves_test.dart`
- [x] Vendors: create, edit, remove queued (`LocalFirstVendorRepository`, bodies shared with the API repository: `ApiVendorRepository.createBody/updateBody`); same duplicate rule here. Vendor groups also join the replica (`REPLICA_LISTS.vendor_groups` → `local_vendor_groups`, migration 065) and queue create, rename, member assignment (with `{ref:}` for offline vendors and `OutboxPreview.also` updating `local_vendors`) and delete — `local_first_phase2_leftovers_test.dart`
- [x] Files saved in a record — a logo or photo picked in the client, vendor, WorkForce or sub-contractor editor is its own queue entry (`uploads.generic`, `GenericUploadStep`: `/api/upload/generic` → PUT → `{url}`); the field carries `paper-file:<entry>` meanwhile, drawn from `FileCache`, and the engine fills in the upload's link when the record's save goes out (a refused file refuses the save, saying why)
- [x] A removal the server refuses keeps the record listed (the server still has it) and red in the Action Center — `ReplicaReader` (L16)
- [x] WorkForce: the people join the replica (`REPLICA_LISTS.employees` → `local_employees`, list refetch; their triggers were already there from 058, now also in `TRIGGER_LOGGED_TABLES` so the trash no longer logs them twice). `LocalFirstDepartmentsRepository`: departments made / renamed / removed and people added / edited / moved / removed are queue entries (`DepartmentsRepository.employeeBody` shared); a department made here can take people at once (`{ref:}`); name required and dates (YYYY-MM-DD, leaving not before joining) checked here; a login (an account) stays online and waits for a person not numbered yet, saying so. Department and people pictures (photo, Aadhar, PAN) queue with the save — `local_first_workforce_saves_test.dart`
- [x] A save that cannot use the copy (not ready yet) goes straight, but never with a picture still waiting here (`GenericUploadStep.refuseWaitingFiles`); a save's starting row is read even while the copy catches up (`ReplicaReader.readOne(evenIfBehind:)`) so that is rare
- [x] Sub-contractors (`REPLICA_LISTS.sub_contractors` → `local_sub_contractors`, migration 065, `LocalFirstSubContractorRepository` with queued photos & `{ref:}` clientId), vendor groups, units (`LocalFirstUnitRepository` create/update/delete queued, offline gauge-points fallback in `UnitsProvider`), and groups' own screen (`LocalFirstGroupRepository` update/archive/restore/cascade-delete/assignItems/offline-overview) — `local_first_phase2_leftovers_test.dart`
### Phase 3 — machines, dies, die makers, process routes
- [x] `die_makers` and `process_stages` added to backend `REPLICA_LISTS` and local SQLite replica (`local_die_makers`, `local_process_stages`; migration/sync bindings in `replica_api.dart`, `replica_bindings.dart`, `delta_sync_engine.dart`)
- [x] Machines & dies (`LocalFirstMachineRepository`, `LocalFirstDieRepository`): deletes queued via `QueuedSave.delete`, `GenericUploadStep.refuseWaitingFiles` fallback guard, `evenIfBehind: true` row reads, `{ref:}` on `dieMakerId`, `MachinesProvider` / `DiesProvider` follow `PendingOverlay.instance.renumbered`, and die photos queue offline in `die_form_screen.dart` via `GenericAssetService.queueUpload` (`paper-file:`) — `test/features/dies/local_first_phase3_dies_machines_test.dart`
- [x] Die makers (`LocalFirstDieMakerRepository`, `DieMakersProvider`): create, edit, and smart remove (archive when in use or referenced in `local_dies`, else delete) queued and following `renumbered` — `packages/core_erp/test/local_first_phase3_test.dart`
- [x] Process routes & stages (`LocalProcessRouteStore`, `ProcessRouteService`, `LocalFirstItemRepository.recordRoutes`): `stages()`, `createStage()`, `retireStage()`, `routesFor()`, `activeRoute()`, and `standingRoutes()` served from local copy/outbox; route steps rewrite `{ref:}` for `stageId` — `packages/core_erp/test/local_first_phase3_test.dart`

### Phase 4 — stock, orders, challans (switch to record), production, jobs
- [x] Migration 066 (`066-changelog-phase4.sql`) & replica: `inventory_sets`, `freelancer_jobs`, `freelancer_job_batches`, `freelancer_job_tasks` added to changelog triggers (`TRIGGER_LOGGED_TABLES`, `LATER`), `REPLICA_LISTS` (`GET /api/freelancer-jobs?section=...`), `LocalDatabaseHelper`, `ReplicaApi`, `ReplicaBindings`, and `DeltaSyncEngine`; `production.runs.start` accepts optional client `id` (`run-...`)
- [x] Challans (`LocalFirstChallanRepository`, `ChallanProvider`): switched `createChallan` and `issueChallan` from `outbox.submit()` to `engine.record()` / `QueuedSave` (fixing L2); also queued `updateChallan`, `cancelChallan`, `deleteChallan`, `updateChallanReportGroups`, `savePieceBarcodes`, and offline `getChallan(negativeId)` — `outbox_challan_repository_test.dart`, `local_first_challan_repository_test.dart`
- [x] Orders (`LocalFirstOrderRepository`, `OrdersProvider`): queued `createOrder`, `updateOrder`, `updateOrderLifecycle`, `deleteOrder`, `linkPoDocuments` with `{ref:}` resolution, offline replica fallback for `openOrders()` / `ordersForClient()`, and `renumbered` subscription — `packages/core_erp/test/local_first_phase4_test.dart`
- [x] Stock / Inventory (`LocalFirstInventoryRepository`, `InventoryProvider`, `inventory_set_editor_dialog.dart`): replica reads + queued writes for `saveSet`/`deleteSet` (local `version` check for `set_changed`, queued set photo via `GenericAssetService.queueUpload` / `paper-file:`), `updateMaterial`, `deleteMaterial`, `linkMaterialToGroup`, `linkMaterialToItem`, `unlinkMaterial`, `resetScanTrace`, `updateGroupConfiguration`, `createInventoryMovement`, and offline `getOverview` fallback — `packages/core_erp/test/local_first_phase4_test.dart`
- [x] Production pipelines (`LocalFirstPipelineRunRepository`, wired in `lib/main.dart`): replica reads (`local_pipeline_templates`, `local_pipeline_runs`) and queued template CRUD + run creation/status/barcodes/metrics/batches/scrap/delete — `test/features/production/local_first_phase4_production_jobs_test.dart`
- [x] Jobs (`LocalFirstJobsRepository`, `JobsProvider`, wired in `lib/main.dart`): replica reads (`local_freelancer_job_*`) and queued `createJob`, `createBatch` (`{ref:}` + `OutboxPreview.also`), `updateJobStatus`, `deleteJob`; `portalToken` intentionally stays server-signed — `test/features/production/local_first_phase4_production_jobs_test.dart`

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
  e9 --> e10[Phase 2 complete: sub-contractors, vendor groups, units, groups' own screen, throttled E2E]
  e10 --> e11[Phase 3 complete: machines, dies + photos, die makers, process routes]
  e11 --> e12[Phase 4 complete: challans record, orders, inventory + sets, pipelines, jobs]
  e12 --> e13[hardening + safe ID vault L19–L28]
  e13 --> e14[second review L29–L36: runs idempotent, 500s stop holding the queue, per-record order across lanes]
```

## Bugs found

| # | Found | What | Status |
|---|---|---|---|
| L1 | 2026-12-08 | Writes retry silently up to ~32 s behind the Save spinner on a dropping link | fixed across Phases 1–4 for all queued module writes |
| L2 | 2026-12-08 | Challan saves wait for the server whenever it is reachable; queue only when it is not | fixed (`LocalFirstChallanRepository` now uses `engine.record()`) |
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
| L19 | 2026-12-09 | A write the queue sent kept showing until the copy's cursor reached the change id the server gave it. After a restore the server's log restarts lower, so that id is never reached: the old record stayed on screen, painted over whatever now has its id. Also: the queue opens beside the copy at sign-in, so the first catch-up could find no queue at all | fixed: when a catch-up takes a fresh copy, the change ids of writes sent before it began are forgotten (`OutboxStore.forgetChangeIds` via `ReplicaSyncService(onFreshCopy:)`, which waits on `OutboxSession.ready`); a write sent while the copy downloads keeps its id. Found by running the e2e photo journey twice: the throwaway server restarts its log at the SAME number after seeding, so the copy looked current — `scripts/e2e-ui.sh` now clears the app's copies of its own port first. Open: a server rebuilt at the same address whose log grows past the Mac's cursor is not detected (no server identity) |
| L20 | 2026-12-09 | `OutboxStore.prune` dropped synced entries OLDER than the oldest unsent one — exactly the parents a waiting or refused write names by `{ref:}`/`paper-file:`. A refusal fixed a day later, or a Mac offline over a weekend, then failed for good ("Depends on a write whose server id is not known", "Its file has not been stored") and the record showed twice (-1 and 812) | fixed: an old synced entry goes only when no unsettled write names it |
| L21 | 2026-12-09 | (a) A later save that went through cleared a record's red mark though the refused write was still in Not saved. (b) Once the copy had a create, its answer (the part code the server gave) stopped filling in under a later write still waiting, which then hid the copy's code | fixed in `PendingOverlay`: a synced write keeps an earlier refusal's mark; its answer is recorded before it leaves the overlay |
| L22 | 2026-12-09 | A queued send timed out only until the headers; a link that died mid-body held the queue until the app restarted | fixed: the body read has the same timeout |
| L23 | 2026-12-09 | A replayed answer (sent after the first answer was lost) had no `X-Paper-Change-Id` (`res.send` skipped the wrapper), so a new record vanished until the copy caught up | fixed: JSON replays go through `res.json` |
| L24 | 2026-12-09 | Send again went under the same idempotency key, so the server replayed the refusal it kept for 24 h without looking again — Send again could not work for a fixed refusal | fixed: outbox v5 `send_round`; each Send again goes under `<id>:s<n>`, automatic retries keep the id. Open: Send again of an old full-replace PATCH after a newer save landed overwrites it (order) |
| L25 | 2026-12-09 | Removing a photo still waiting (or refused) came straight back (the queue re-read the upload), then went up only to be deleted; a refused one made the removal refused too; a discarded one kept showing as "landing" | fixed: a never-sent upload nothing names is taken out of the queue; otherwise its removal waits behind it and the photo stays off the screens; a discarded entry is not "sent" |
| L26 | 2026-12-09 | A part's save read its starting row only when the copy was not "behind" — which it is after every change for a moment — and otherwise went straight with ids made here: the server dropped a new die silently; WorkForce stored department -3 on a person | fixed: save starts read the copy even when behind; a straight save naming a negative id is refused, saying why |
| L27 | 2026-12-09 | `ItemsProvider._writtenHere` held queued saves for the whole session: a discarded new part stayed listed (opening it asked `/api/items/-5`), a discarded edit kept showing | fixed: a save the queue was seen holding is let go when the queue lets go of it |
| L28 | 2026-12-09 | The employee ID-number vault (PiiVault) failed unsafe. The Keychain refused every read in the real app (`-34018`, no keychain entitlement — the plugin's default "data protection" keychain), so the vault made up a new key each launch; a value it could not open read as `''`. A person queued before a restart would have gone to the server with blank Aadhar/PAN/bank numbers, wiping the real ones; a copy sealed under the lost key showed blanks that a save sent back | fixed: the app keeps the key in the login Keychain (`paperSecureStorage`, `usesDataProtectionKeychain: false` — `integration_test/keychain_test.dart` proves it in the sandboxed app); a key is used only once the store gives it back; a failing store seals nothing that run (plain text, as before); an unopenable value throws `PiiUnreadable`, never `''`; the queue refuses such a write (Not saved, "type them again"), the overlay leaves it off, the reader goes to the network, and a copy sealed under another key is thrown away and taken again (`pii_key_id` in sync_metadata). Tests: `pii_vault_safety_test.dart` (9) |
| L29 | 2026-12-09 | Production `/templates` and `/runs` had no idempotency middleware and no change id: a run whose answer was lost was applied twice on resend (stock consumed twice), and the queue could not tell when the copy held it | fixed (`withChangeId` + `idempotency.middleware` on both roots; `local-first-writes.test.js`) |
| L30 | 2026-12-09 | `run_barcode_inputs` had no changelog trigger: a material scanned into a run on one Mac never reached the run on another | fixed (`trg_derived_run_inputs_runs_*` in 066 → `pipeline_runs`; `changelog-triggers.test.js`, schema snapshot re-recorded) |
| L31 | 2026-12-09 | A save the server failed on every time (500) held its lane forever — a group with no unit, a sub-contractor under a client deleted on another Mac | fixed: outbox v6 `server_failures`; 6 server-made 500s in a row → a refusal for a person (not upload runners, whose storage step answers 503; 502/503/504 and no network still retry); server answers 400 (group with no name/unit) and 404 `client_not_found`; a busy database and a failed start answer 503; the app refuses a group with no name or unit before queueing |
| L32 | 2026-12-09 | Order across lanes and refusals (review of 2154e154): (1) a corrected refused create was overwritten by the old edit that waited on it, and that edit was laid over the fix; (2) pruning after a day dropped the newer save the Send-again guard needs; (3) a later save touching the same record (via `also`, or by server id) overtook one waiting on its file; (4) a photo added after one removed went first (refused at 5 photos); (5) a record deleted while its photo uploaded was deleted first; (6) after sign-out a long upload's last step went out under the next person's token | fixed: amend folds same-record whole-record dependents ("Folded into…") and resumes the rest; prune keeps a save newer than a refusal of its record; held records include `also` and temp/server ids, a write with no preview holds everything; a DELETE waits for earlier uploads; an upload waits for earlier `assets.*` writes; nothing is sent once the engine is stopped (`outbox_ordering_test.dart`, each fails on 2154e154) |
| L33 | 2026-12-09 | Challans: a vendor/order/owner client made offline was dropped from the challan (`toJson` keeps ids > 0); the "Pending upload" placeholder was sent as the number, and an edit with no number was renumbered by the server; the phone printed sheet tags for a challan not yet sent | fixed (`_wireBody` refs temp ids; `kPendingChallanNo` / `realChallanNo` never sent; server keeps the existing number; "Print all" drawn disabled with its reason; `challan_temp_refs_test.dart`, `pending_sheet_tags_test.dart`, `challans-routes.test.js`) |
| L34 | 2026-12-09 | Previews that disagreed with the server, and temp-id misses: stock adjust showed `onHand = qty` (server adds); a stage's use count read `stageId` only (server sends `stage_id`); a unit/vendor/vendor group/die maker/group saved by its temp id met itself as a duplicate; a die's new machine groups went out as temp ids | fixed (`local_first_inventory_repository.dart`, `local_process_route_store.dart`, new `same_record.dart`, `local_first_die_repository.dart`; tests in phase 2/3/4 files) |
| L35 | 2026-12-09 | The server deleted unlinked PO documents after 24 h — a PO uploaded by a Mac whose order was still queued after a weekend lost its file | fixed (kept 90 days, the idempotency key's life; `orders-api.test.js`) |
| L36 | 2026-12-09 | Die-form photos go up as general uploads onto the die's own list, not the shared photo store: the die gallery does not see them and the 5-photo limit is not counted | fixed 2026-12-09: the form's Photos card is the die's gallery (`MiniPhoto` + `showDiePhotoGallery`, as the machine form); a new die has "Save & add photos" (saved first — its temp id is fine, the photos wait behind it in the queue — then its gallery opens). Die saves no longer send `photoUrls` (the server keeps them and copies the gallery's main photo on): a form opened before a photo was added put the old list back. Real-app journey `scripts/e2e-ui.sh die_photo`; `die-photo-gallery.test.js` |
| L11 (update) | 2026-12-09 | Photo slots of a part not numbered yet were drawn disabled | superseded: with the queue they take photos, which wait for the part |

### Review 2026-12-09 — resolved

All review findings from `2b70ac67..481ef33f` and Phases 2–4:

- **Resend after >24h offline (fixed):** `backend/kernel/idempotency.js` keeps `idempotency_log` rows for **90 days** (`RETENTION_MS`), so a retry after a weekend offline replays or reports `already_applied` instead of doubling orders or stock moves (`backend/test/idempotency.test.js`).
- **Send again reorders (fixed):** an older refused full-replace draft is never removed automatically (owner, 2026-12-09: refusals wait for a person — the first version deleted them when a newer save was recorded; taken out). `OutboxSyncEngine.retry` checks `store.newerSaveFor` and throws `StaleOutboxRetryException` when a newer non-conflicted write already touched that record, and `ActionCenterScreen` marks superseded cards and hides Send again (`local_first_hardening_test.dart`).
- **Refused new part/record cannot be edited cleanly (fixed):** `OutboxSyncEngine.amendUnsentCreate` updates a refused `POST` create in place when re-saved (stripping `partIdentitySpecified` on items, bumping `sendRound`, resetting `conflict → pending`) so edits clear the refusal directly; `ActionCenterScreen` adds a **Fix** link to navigate to the record's screen (`local_first_hardening_test.dart`).
- **Big files block the queue (fixed):** `OutboxSyncEngine` uses a background media lane (`uploadOperationTypes`: `assets.upload`, `uploads.generic`, `orders.poUpload`, 5 min upload timeout, 50 ms yield) so slow/backing-off file uploads never block independent control saves (`local_first_hardening_test.dart`).
- **Queued photo removals and document renames lost across restarts (fixed):** `EntityPhotosProvider.reloadQueued` and `CompanyDocumentsProvider.reloadQueued` rehydrate `_removals` and `_changes` from unsettled `assets.delete` and `assets.rename` entries in `client_outbox` (`local_first_hardening_test.dart`).
- **Raw plan / route quiet checks ignore the queue (fixed):** `PendingOverlay.hasUnsettledWrite`, `_checkDieRawPlans`, `_onDiePlansChecked`, and `_loadRoute` skip overwriting screen state whenever `local_items` holds an unsettled write for the open part (`local_first_hardening_test.dart`).
- **Item archive/delete/regroup & missing `{ref:}` / duplicate-key fixes (fixed):** `LocalFirstItemRepository` queues `archiveItem`, `deleteItem` (discarding clean unsent creates), and `reassignItemGroup`, and resolves `unitId` + `unitConversions[].unitId`; `LocalFirstVendorRepository` resolves `vendorGroupId`; `LocalFirstDieRepository` / `LocalFirstMachineRepository` resolve `keyOf` in duplicate checks (`local_first_hardening_test.dart`).
- **`FileCache` bounds, server-hosted URL keys, and fresh-URL retry (fixed):** `keyOfUrl` strips `?exp=`/`&sig=`/`token` and normalizes `/api/assets/{local,view}/` across host changes; `_trim` recurses into `open/` scratch dirs and runs periodically during `put()` with workspace + global caps; `fetch()` never reuses a different stale in-flight URL for the same `cacheKey`, and `PaperImage` retries failed images on `streamLive` reconnect (`local_first_hardening_test.dart`).
- **Sign-in / sign-out timing & teardown (fixed):** `OutboxSession` and `ReplicaSession` serialize `start`/`stop` (`stop()` clears overlay/keys/cache memory and closes DB handles on `AuthProvider.logout()`); `_AuthGate` resets `_lastRefreshToken` on sign-out on both desktop and phone.
- **Employee PII encrypted at rest (fixed; made safe in L28 — it failed unsafe as first written):** `PiiVault` encrypts Aadhar, PAN, UAN, ESIC, and bank fields (`enc:v1:...` HMAC-SHA256 CTR + MAC) with an OS-keystore-backed 256-bit key (`FlutterSecureStorage`) in `local_employees` and `client_outbox` (`payload_json`, `preview_json`, `server_response_json`), unsealing only in RAM and before HTTP dispatch (`LocalDatabaseHelper.schemaVersion = 3`). Note: downloaded ID-proof image bytes stay unencrypted in `file_cache` unless opened in memory (`clearMemory()` wipes RAM on sign-out).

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
