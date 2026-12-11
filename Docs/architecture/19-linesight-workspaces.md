# 19 — Linesight workspaces: one codebase, two kinds of factory

Living tracking doc (plan · checklist · flowchart · bugs). Start here after a context loss.

## Why

Owner, 2026-12-09: a second client is arriving, a CNC job shop. A customer sends him a
3D file, he looks at it, quotes, and on approval cuts N pieces on one of a few fixed
machines in one or two steps, then hands them over. He needs none of the item, die and
variation depth the first client uses. Both products are to be called **Linesight**.

The owner's worry, which Milestone 1 exists to close:

> "when I push an update, will that local DB ask for an update if it is running for
> Manufacturing when the update is for CNC?"

What was true when this started:

- **Yes, silently.** The local copy's stamp is a fingerprint of every table, index and
  SQL comment in `LocalDatabaseHelper.schemaStatements`. One new table changes it, and
  every Mac and phone deletes its copy at the next open and downloads it again — even
  offline, where it then has nothing until the server is back. Unsent work is safe: the
  outbox is a different file (doc 14).
- **The Preferences switches do nothing.** Maintain Stocks, Trading, Manufacturing and
  Service only call `notifyListeners()`; `ConfigService` serves fixed defaults since the
  control plane was removed (2026-11-19). A CNC switch added the same way would do nothing.
- **A hidden screen is still reachable** by Ctrl+1..6, Action Center "Fix" buttons and
  screens that navigate to each other.
- **Updates are already per server.** Each server serves its own appcast; a build is
  tied to one server address when it is built.

## Decisions (owner, 2026-12-09)

| Question | Decision |
|---|---|
| One codebase or two | One. Separate databases (multi-PM2 processes per client `.db` on the same server, or separate hosts for Manufacturing vs CNC). |
| How the layout changes | Provisioned per database on the server (`WORKSPACE_MODE` on boot or `backend/scripts/set-workspace-mode.js`), read-only in the app. Super admins and staff never flip factory types inside Settings. |
| CNC owner's computer | Windows PC. |
| Looking at the 3D file | A preview inside Linesight, in the first CNC release. |
| How files arrive | He drags them in. A customer upload link comes later. |
| Floor tracking | One machine, one or two steps, pieces done per step. |

Taken while planning (mine, not the owner's — say so if any is wrong):

| Question | Decision | Why |
|---|---|---|
| Where the workspace type lives | `workspace_settings` inside each `.db` (`key = 'workspace'`, `key = 'db_identity'`), set via `WORKSPACE_MODE` or CLI `set-workspace-mode.js` | Keeps each database self-describing and immutable from the client UI (`PUT /api/workspace` removed), and gives each database a unique `dbId` so client caches never mix two DBs behind one host |
| The four old switches | Drawn disabled with "Set by workspace type" | Made real, Maintain Stocks off would strip the order link from every challan line (`challans/service.js:1098-1107`) |
| Maintain Stocks for CNC | Stays on; Inventory is hidden instead | Same reason |
| CNC floor tracking | Lean work orders on the canonical routes, not generated pipeline templates | A pipeline run finds its output item by matching a name (`production/service.js:824`) |
| A list that fails to arrive | Marked to be filled alone; it no longer holds the whole copy at "not downloaded" | Before, one failing list meant a full download on every launch |
| How the app is told the type | An optional hook on the sign-in client (`AuthApi.onWorkspace`), wired by the desktop app only | The challan apps never wire it, so nothing is applied there and their values cannot move (L9) |
| What the CNC type hides in M1 | Inventory, Production, Pipelines, Telemetry, Insights, Jobs, PM, Dies, Item Sets, Rivets, Springs; it lands on Orders | The mechanism has to be real to be tested. Quotes become the landing screen in M2 |
| A type the app does not know | Drawn as Manufacturing (every screen), and Settings says the app needs updating | A newer server must not leave an older app with screens missing for no stated reason |
| An older answer after a newer one | The latest answer always stands; versions are not compared | A factory reset takes the server back to version 0, and that must be believed |

## Design

```mermaid
flowchart TD
  S[(workspace_settings<br/>on each server)] -->|login answer + SSE workspace_changed| P[WorkspaceProfile<br/>one data object]
  P --> N[NavigationProvider.select<br/>one gate for every route]
  P --> C[ConfigService<br/>module flags]
  P --> R[ReplicaSession<br/>which extra tables to hold]

  subgraph Local copy
    K[Core tables<br/>frozen, one stamp, pinned by a test]
    A[Additive tables<br/>a stamp each]
  end
  R --> A
  A -->|made or reshaped: marked pending| F[Catch-up fills that table alone<br/>cursor does not move]
  K -->|stamp differs| W[Whole copy taken again<br/>as before]
```

**Why filling one table alone is sound.** The list is read now, so it holds every change
at or before the cursor. The replay then runs from the cursor and fetches every later
change again. Live changes do not move the cursor while a catch-up runs
(`replica_sync_service.dart`). A pending table reads from the network until it is filled.

**What "the same table" means.** The core tables are the ones in `schemaStatements` on
2026-12-09. Changing any of them still rebuilds every copy, on purpose, and a test pins
the stamp so that cannot happen by accident. Everything new goes in `additiveTables`.

## Adding a table from now on

1. Do not edit `LocalDatabaseHelper.schemaStatements`. `replica_schema_stamp_test.dart`
   pins its stamp (`v3:fb09d7f9`, 37 statements); a change there rebuilds every copy on
   every computer and phone, and the test says so before it ships.
2. Add an `AdditiveTable` to `LocalDatabaseHelper.additiveTables` (local name, server
   name, its statements). It is made in place on the next open and filled alone.
   Changing its statements later drops and refills that table only.
3. Server: add the list to `REPLICA_LISTS` (`modules/realtime/routes.js`) and give the
   table its changelog triggers.
4. If only one workspace type uses it, give its `ReplicaBinding` `optIn: true` and name
   it in that type's `WorkspaceProfile.replicaTables`. An app in another type then
   never creates, asks for or refills it.

## Adding a workspace type

1. Server: add the name to `WORKSPACE_MODES` in `modules/settings/workspace.js`.
2. App: add a `WorkspaceProfile` to `presets` (`core/workspace/workspace_profile.dart`):
   what it hides, where it lands, any module it switches, any table it adds.
3. No screen asks which type it is in. A screen asks `ConfigService.isNavKeyAllowed`,
   `isModuleEnabled` or `landingKey`, and navigation goes through
   `NavigationProvider.select`, which refuses a hidden screen for every caller.

Hiding a screen and switching a module off are different. With **Maintain Stocks** off
the server drops the order link from every challan line, so a type that only wants
Inventory out of sight hides the screen (`hiddenNavKeys`) and leaves the module on.

## Milestones

| | What | State |
|---|---|---|
| M1 | Workspace profile, local-copy safety, closing hidden screens. Ships to the live client; nothing changes for them outside Settings → Modules. | Built and tested, not committed. One proof left: the update on the staging Mac |
| W | Windows client and the CNC server (own host, own bucket) | Not started |
| M2 | Quotes, CAD files with a 3D preview, convert to order, the CNC layout | Designed, to be re-confirmed |
| M3 | Work orders: machine queue, pieces done, dispatch | Designed, to be re-confirmed |
| M4 | The name Linesight on screen | Not started |
| M5 | Customer upload link | Not started |

The full plan, with files and tests per milestone, is in the approved plan of 2026-12-09
(copied into the sections below as each milestone starts).

## Checklist — Milestone 1

Local copy:

- [x] `SyncMetadataStore`: per-table stamps, pending-refill marks, scope, last rebuild
- [x] `LocalDatabaseHelper`: `additiveTables` (empty for now) made in place; a reshaped one dropped and marked alone; a table from a newer build dropped
- [x] `ReplicaCatchUp`: fill pending tables before the replay, cursor untouched; a list that fails is marked instead of holding the cursor at 0
- [x] `ReplicaSyncService` / `ReplicaSession`: opt-in tables, scope change marks new tables, pending tables read from the network
- [x] Server: bootstrap names tables it does not serve (`unknown`)
- [x] Sync Health shows the last full download and why (desktop and phone), and any table waiting to refill
- [x] Test: the core stamp is pinned (`replica_schema_stamp_test.dart`)
- [x] Test: a new additive table does not rebuild the copy (the owner's test)
- [x] Test: a reshaped additive table refills alone
- [x] Test: the refill does not move the cursor and a later change is still fetched (`replica_table_refill_test.dart`, `replica_catch_up_test.dart`)

Workspace type:

- [x] Server: `workspace_settings` (`workspace` + `db_identity`), provisioned via `WORKSPACE_MODE` / `set-workspace-mode.js`, read-only `GET /api/workspace`, carried on login and `/api/auth/me`
- [x] App: `WorkspaceProfile` + `WorkspaceStore`, cached per server and `dbId` (`workspace_profile_test.dart`)
- [x] Sign-in says the type before anyone is shown as signed in (`AuthApi.onWorkspace`, `auth_workspace_test.dart`)
- [x] `ConfigService` and `PreferencesProvider` read the profile; unchanged when none is applied
- [x] One gate in `NavigationProvider.select`; `setTab`, Ctrl+Tab, Action Center links, quick-create and the landing screen go through it
- [x] Sidebar: tiles and their children by destination; an order of buttons per type (manufacturing keeps its key)
- [x] Settings → Modules: read-only active database workspace type (`CNC job shop` / `Manufacturing`, `dbId`); old switches drawn fixed with the reason
- [x] Live reconnect re-fetches `/api/workspace`
- [x] Tests: navigation, sidebar and Settings (`test/workspace_type_test.dart`), backend provisioning & DB identity, snapshots re-recorded

Proof on a real machine:

- [x] Real app against a real server: `./scripts/e2e-ui.sh workspace_type` (green 2026-12-10: the type changed to CNC and back from Settings, every screen followed without a restart, hidden screens refused the shortcuts, both changes in the activity log, no full download)
- [ ] Staging Mac: a build of `main` → the M1 build, Sync Health shows "Not since this copy was first made" (or its old date), not a new full download

## Bugs found on the way

| # | What | Where | State |
|---|---|---|---|
| L1 | CAD download does not work: the app calls `POST /api/items/:id/cad-file/read-url`; the server has no such route | `api_item_repository.dart:417` | Open (M2) |
| L2 | CAD upload works only against real S3: the local store refuses non-images and stops at 26 MB; no size or type check on the server | `server.js:8957-9000` | Open (M2) |
| L3 | One list endpoint answering 404 or 500 keeps the cursor at 0, so the whole copy is downloaded on every launch | `replica_catch_up.dart` `_hydrate` | Fixed (M1): the list is marked and filled alone later; the head is recorded |
| L4 | Bootstrap ignores a table name it does not know without saying so; that local table then stays empty behind a valid cursor | `realtime/routes.js:139-142` | Fixed (M1): answered as `unknown`; the app keeps it pending and reads it from the network |
| L5 | The old Windows updater downloads an unsigned file over http and swaps only the `.exe` | `lib/core/services/auto_updater_service.dart` | Open (W2) — must go before any Windows install |
| L6 | No quit guard on Windows: closing the window can lose unsaved work | `windows/runner/flutter_window.cpp` | Open (W3) |
| L7 | Windows names are the template's (`com.example` / `paper`); they decide the data folder and cannot change after the first install | `windows/runner/Runner.rc:92-98` | Open (W0) |
| L8 | `apps/portal` cannot work: fixed `localhost:3000`, routes behind staff login, ids trusted from the request body | `apps/portal`, `clients/portal-routes.js` | Open (M5 replaces it) |
| L9 | `apps/challans_only` never seeds the feature flags, so in a release build every flag reads off (Maintain Stocks included). Its settings dialog still draws the four switches live though they do nothing | `apps/challans_only/lib`, `core/widgets/app_settings_dialog.dart` | Open — M1 left its values alone (it applies no workspace type) |
| L10 | Anyone with `inventory.update` can rewrite the company profile | `server.js:1010, 2821-2887` | Open |
| L11 | Action Center "Fix" for clients, vendors, machines, dies and departments lands on the Dashboard: the keys are not ones the shell knows | `action_center_screen.dart:26-50` | Open (a link to a screen the workspace hides is no longer offered; the wrong keys are untouched) |
| L12 | Insights had no module, so with Production off its tile stayed and opened an empty screen | `config_service.dart` `_moduleForNavKey` | Fixed (M1): Insights follows Production |
| L13 | The sidebar's module tiles were filtered by module name, not destination, so a tile could not be hidden while its module stayed on | `app_sidebar.dart` `_shownModules` | Fixed (M1) |
| L14 | **The local copy was opened once per repository at sign-in, all at the same moment.** On a copy still being made (a new computer, or any computer just after a rebuild) the second open found tables and no stamp, took it for one from before stamps, and deleted the file under the first: "Replica rebuilt … database has already been closed", and that launch ran with no copy. Not from this work (stamps made an old harmless double open destructive); found by the real-app run of 2026-12-09 | `local_database_helper.dart` `get database` | Fixed (M1): one open, shared by everyone who asks while it runs (`local_database_single_open_test.dart`) |

## Log

| Date | What |
|---|---|
| 2026-12-09 | Plan approved (M1 only). Branch `feat/linesight-workspaces`. Tracking doc made. |
| 2026-12-09 | Local-copy safety built: core tables frozen and pinned (`v3:fb09d7f9`, 37 statements), additive tables made in place with a stamp each, single-table refill before the replay, a failed list marked instead of holding the cursor at 0 (L3), bootstrap names tables it does not serve (L4). |
| 2026-12-09 | Workspace type built on the server (`workspace_settings`, `GET/PUT /api/workspace`, super admin only, on the login and me answers, `workspace_changed`) and in the app (`WorkspaceProfile`, `WorkspaceStore`, the gate in `NavigationProvider.select`, sidebar by destination, Settings → Modules). L12 and L13 found and fixed on the way. |
| 2026-12-09 | Checked on a `.backup` copy of the real database: the server starts, `workspace_settings` appears empty (so the type reads manufacturing), items and users untouched. |
| 2026-12-09 | First run of the journey in the real app found L14 (the local copy opened several times at once, one open deleting the file under another). Fixed with one shared open; the test fails without the fix. |
| 2026-12-10 | Journey in the real app green on its second run (`./scripts/e2e-ui.sh workspace_type`, exit 0): `workspace_settings` reads manufacturing at version 2, two rows in the activity log, no "Replica rebuilt" line. The script got its own finish line for this journey (it used to go on and look for a route). |
| 2026-12-10 | Suites after the last change: server 602 of 602; `packages/core_erp` 1746 pass, 1 skipped; `test/workspace_type_test.dart` 14 of 14; `apps/challan_mobile` 43 of 43. The root suite has 77 failures that are the same 77 on a clean checkout of the last commit (65 in `test/widget_test.dart`, 11 in `test/features/production/production_widget_test.dart`, 1 in `test/job_work_stock_balance_test.dart`); none is from this work. |
| 2026-12-10 | Left for the owner: the staging-Mac update proof; commit and push; the go-ahead for Track W and M2. |
| 2026-12-12 | **Order Intake (CNC).** Owner: orders need no item made first; three columns (3D file, CNC program, client + pieces + PO) and a fourth for the machine. Server: `POST /api/work-orders/intake` makes the hidden unique item, the order line and the work order in one call; `PATCH /api/work-orders/:id/details`; `work_orders` gains `program_file_key`, `program_file_name`, `po_number`, `po_date`. App: `cnc_program.dart` (reads G-code as written, never simulates), `OrderIntakeScreen`, nav key `order_intake` (opt-in for CNC), PM tab visible in CNC with three sample layouts of the same order. Not offline: intake needs the server. Not run in the real app. Server 611 of 611; `packages/core_erp` 1811 pass with the 5 known refill failures. |
| 2026-12-12 | **New Order is a pop-up (CNC).** Owner: keep the normal Orders screen as the list; New Order opens the four columns as a dialog. The separate Order Intake tile and nav key are gone. `WorkspaceProfile.ordersFromFile`, `OrdersScreen(onNewOrder:)`, `OrderIntakeScreen.openDialog`, shell `openOrderFromFile`. Opening an existing order still shows the normal order details, so a program cannot yet be attached later from the Orders screen. |
| 2026-12-12 | **New Order is the normal order form (CNC).** Owner scrapped the four columns. The Create New Order form keeps its order details and PO upload; its part side is the CNC program, several 3D files (one big, the rest as swappable thumbnails), pieces, name and machine. Server: `work_orders.cad_files_json`, intake takes `cadFiles`, `orderNo`, draft status, dates, PO documents. The column screen is deleted. Server 611 of 611; `packages/core_erp` 1810 pass with the 5 known refill failures. Not run in the real app. |
| 2026-12-12 | **One program per 3D file (CNC).** Owner: several files on an order are different parts. Each file is a part with its own program, pieces, name and machine; the order makes a line and a job per part under one order number. Server intake takes `parts`, checks them all before making anything. Server 611 of 611; `packages/core_erp` 1811 pass with the 5 known refill failures. Known gap: if a later part fails while being made, the earlier parts of that order stay made. |
