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
| M3 | Work orders: machine queue, pieces done, dispatch | Built at the owner's request (2026-12-13): orders handed out to machines in pieces, pieces made per machine, dispatch; a pipeline of stages on every order (2026-12-14). Not committed |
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
| L15 | The job log never recorded who did a thing: all eleven work-order operations read `ctx.user`, which is always empty; the signed-in user is at `ctx.actor.user` | `work_orders/operations.js` | Fixed (2026-12-14), with a test; entries written before it stay without a name |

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
| 2026-12-12 | **An order shows its files and programs (CNC).** Opening an order taken in from files lands on a new **Parts & files** tab in Order Details: each part's 3D file big with the others as thumbnails, pieces made, machine, job status, and the program read as written with its code behind Show code. A program can be attached or replaced there until the job is dispatched or cancelled. Manufacturing orders have no such jobs, so their window is unchanged. `packages/core_erp` suite fails only the 5 known refill tests; 6 new view tests. Not run in the real app. |
| 2026-12-13 | **Orders are handed out to machines; an item is saved only when asked (CNC).** Owner: "give a button to save it as item … purely for incase", and the flow is order first, then handed out to machines "with custom pcs". **Production** (the Work Orders screen, renamed) opens on the **Shop floor**: parts with pieces left on one side, machines on the other; drag a part onto a machine, or press Hand out, and say how many. One part can be on several machines. Each machine starts, pauses, records pieces, and gives back what it has not made; one under maintenance is drawn and takes nothing. **All jobs** keeps the list with dispatch, which now asks first when the job is not finished. Server: table `work_order_machines`, `PUT /api/work-orders/:id/machines/:machineId` (pieces held afterwards, so safe to repeat and to queue offline), `POST /api/work-orders/:id/save-as-item`, `machineId` on progress; the order book reads In progress and Completed off the jobs. An order's part record carries `items.order_only` and stays out of the Items master, group pages and search until saved; existing ones are marked once at boot (069). Order window: button beside the part's name, pieces per machine, and the way into Production on that order. New Order still offers a machine for the whole part; left empty, the part waits in Production. Checked: server 612 of 612; `packages/core_erp` 1835 pass, 1 skipped, the same 5 `replica_table_refill_test` failures as before; `test/workspace_type_test.dart` 12 of 12; the app's own client against a throwaway server, its sums equal to the server's after every step; an upgrade boot on a copy of the owner's test database. Not clicked through in the real app. |
| 2026-12-14 | **An order is given a pipeline, and saving the order starts it (CNC).** Owner: "add a pipeline while entering the order … a standard or a default pipeline … say, 7 to 8 stages. That doesn't matter what in-and-out material is in those … once the order is saved, at that moment, that pipeline starts." A pipeline is a name and its stages in order, with no materials. **Standard** (Programming, Material, Setup, Machining, Deburring, Inspection, Packing, Delivery) is there from the start and chosen in New Order; others are made and changed in the same place. Every part of the order keeps its own copy of the stages and moves on its own, so changing a pipeline leaves running orders as they are. Saving starts the first stage; a draft waits until it leaves draft. The stage is moved by hand from the order or from Production, and the floor moves it forward only: work starting on a machine means Machining, the last piece made means the stage after it, dispatch finishes it. The order book reads In progress from the moment the order is saved, and Completed when the pipeline is finished or the job is dispatched, no longer when its pieces are made. Jobs taken in before this have no pipeline and are given one from the order. Server: tables `stage_pipelines`, `stage_pipeline_steps`, `work_order_stages`; `/api/process-stages/pipelines`; `PUT /api/work-orders/:id/stage` and `/pipeline`. Fixed on the way: L15. Checked: server 613 of 613; `packages/core_erp` 1845 pass, 1 skipped, the same 5 `replica_table_refill_test` failures as before; `test/workspace_type_test.dart` 12 of 12; the app's own client against a throwaway server, its stages equal to the server's after every step; an upgrade boot on a copy of the owner's test database. Not clicked through in the real app; dark mode not looked at. |
| 2026-12-14 | **The shop's own stages, and an order leaves out what it does not need (CNC).** Owner: the standard steps are "material processing, pre processing, Turning, Milling, Drilling, Polishing, post processing, end product … user can deselect any of this step then and there in order by opening this pipeline by chevron and that custom pipeline will be the instance of that pipeline for that order". Standard has those seven stages; **End product** is shown at the end of every pipeline as what comes out of it, not as a stage to finish. The pipeline is a box with a chevron, in New Order and on a saved order: open it and untick a stage. The order keeps that as its own; the pipeline and other orders stay as they are. On a saved order only stages still to come can be changed, part by part, and one stage at least stays. Machines move a part to the first of Turning, Milling and Drilling it goes through, and past that one when its last piece is made; further cutting stages are finished by hand, because pieces are counted once for a part. Server: `work_order_stages.status` has `skipped`; intake takes `skipStageIds`; `PUT /api/work-orders/:id/skipped-stages`. Checked: server 614 of 614; `packages/core_erp` 1848 pass, 1 skipped, the same 5 `replica_table_refill_test` failures; `test/workspace_type_test.dart` 12 of 12; the app's own client against a throwaway server, its stages and refusals equal to the server's at every step; an upgrade boot on a copy of the owner's test database, both jobs intact. Not clicked through in the real app; dark mode not looked at. |
| 2026-12-14 | **New Order shows titles and fields only (CNC).** Owner: "this side looks so text heavy, show only titles and in-field text". The explaining lines on the parts side are gone; what still matters is a hover tip. Machine is a field instead of a list, removing a part is a bin beside its title, the pipeline field says "Standard · 5 of 7 stages", and a part that still needs its pieces has a mark beside its name. The part's size in words is on the full-screen view only. Checked: `packages/core_erp` 1848 pass, 1 skipped, the same 5 `replica_table_refill_test` failures; pictures at 1440×860 looked at. Not clicked through in the real app. |
| 2026-12-14 | **New Order's parts are fields, the 3D picture is behind View, the pipeline is a waterfall (CNC).** Owner: "collapse that behind attached CAD file field and a view button … part 1 of 3 field, make them like client name fields … pipeline will be vertically shown like a waterfall model". Each part is a tab by name, and under it: Attached CAD File (with **View**, which opens the 3D file full screen), Part Name, Number of Pieces, Machine and CNC Program, in the same boxes as Client Name. A part begun from its program can be given its 3D file after. The pipeline stands beside them, each stage a step down and in to the next, ending in End product; the chevron shows the ticks. A saved order keeps the flat strip of stages. Checked: `packages/core_erp` 1849 pass, 1 skipped, the same 5 `replica_table_refill_test` failures; `workspace_type_test` 12 of 12; pictures at 1440×860 looked at, light and dark. Not clicked through in the real app. |
| 2026-12-14 | **New Order's pipeline is files with tabs (CNC).** Owner, with a picture of coloured folders: "make those nodes like tab and show a file attached to it, and when deselected, the file will collapse up". It replaces the waterfall of the same day. Each stage is a file with its name and tick on the tab, one in front of the other, End product in front of them all. Unticking a stage folds its file up into the tab and the files in front move up; the plain tab stays, to tick it again. The chevron is gone from New Order, since the tabs are the ticks. A saved order keeps the flat strip and its chevron. Checked: `packages/core_erp` 1849 pass, 1 skipped, the same 5 `replica_table_refill_test` failures; `workspace_type_test` 12 of 12; pictures at 1440×860 looked at, light and dark and halfway through a fold. Not clicked through in the real app. |
| 2026-12-14 | **New Order's pipeline is a tree of folders on dotted lines (CNC).** Owner, with a picture of one: "scrap that, make the dotted lines, and add those nodes in line below one by one, with text". It replaces the files with tabs of the same day. The pipeline has its own green folder; a dotted line runs down from it to a lilac folder for each stage, in order, with the name beside it, and to End product at the end. The tick is on the folder. A stage left out becomes a dotted outline and keeps its place. The names stand beside the folders, not below them as in the picture, so seven stages fit without scrolling. Checked: `packages/core_erp` 1849 pass, 1 skipped, the same 5 `replica_table_refill_test` failures; `workspace_type_test` 12 of 12; pictures at 1440×860 looked at, light and dark. Not clicked through in the real app. |
| 2026-12-14 | **The pipeline's tree has no folders (CNC).** Owner: "dont show the folder". New Order's pipeline is a dotted line hanging from the Pipeline field, with each stage's tick and name on it in order, and End product at the end. The folders of the same day are gone, and so is the top one: the field above already says Standard. A stage left out is an empty box and grey text in the same place. Checked: `packages/core_erp` 1849 pass, 1 skipped, the same 5 `replica_table_refill_test` failures; pictures at 1440×860 looked at, light and dark. The first run of the two form test files after the change reported 2 failures whose output was not kept; 18 later runs and the full suite did not repeat them. Not clicked through in the real app. |
| 2026-12-14 | **New Order does not ask for a machine (CNC).** Owner: "remove machine from there". The Machine field is gone from the parts side and Number of Pieces takes the whole row. Every part of a new order waits on the Shop floor in Production, where its pieces are handed out to machines. The server still accepts a machine on an order being taken in, so an app not yet updated keeps working. Checked: `packages/core_erp` 1851 pass, 1 skipped, the same 5 `replica_table_refill_test` failures; the main app's own suite has the same 77 failures as the last commit (`widget_test`, `production_widget_test`, `job_work_stock_balance_test`), compared name by name; picture at 1440×860 looked at. Not clicked through in the real app. |
| 2026-12-14 | **No Quotes tab (CNC).** Owner: "remove quotes tab". The CNC workspace does not show Quotes, no shortcut or link reaches it, and it opens on Orders, where Quotes was the first screen before. Nothing is deleted: the screen, the server's quotes and any records are kept, and naming `quotes` in the CNC profile again brings the tab back. The order's 3D files and programs are still stored through the same file store. Checked: `packages/core_erp` with only this change on the last commit, 1851 pass, 1 skipped, the same 5 `replica_table_refill_test` failures; `workspace_type_test` 12 of 12. Not clicked through in the real app. |
| 2026-12-14 | **A part needs no file, and an order can go through what an earlier one did (CNC).** Owner: "let the user edit part name, number of pieces, and CNC program … it doesn't matter if the CAD is attached or not", "per order, this pipeline also will be saved", "redesign the drop down according to our standards, and … show order IDs … rather than manually unchecking every node he doesn't need". New Order opens with one blank part and its fields always work; a name and a number of pieces are enough. `+ Part` adds another, `+ 3D files` adds one per file, and a CAD file can be attached or taken off later. An order's pipeline was already kept with its jobs (`work_order_stages`), which carry the order number; the Pipeline dropdown now lists those orders under "Orders", newest first, with what each leaves out, and can be searched by number or customer. Choosing one sends `pipelineFromWorkOrderId`; the server copies that job's own stages, so a pipeline changed or deleted since makes no difference. Edit always edits the kept pipeline, never an order's copy. The New/Edit pipeline dialog lost its explaining sentence. An app sending the new field needs the new server. Checked: backend 617 of 617; `packages/core_erp` 1846 pass, 1 skipped, 11 fail (the same 5 `replica_table_refill_test`, and 6 in `catalog_quick_entry_wizard_test` from another session's open change to `part_die_section.dart`); `workspace_type_test` 12 of 12; pictures at 1440×860, light and dark, looked at. Not clicked through in the real app. |
| 2026-12-14 | **The pipeline list is searched and filtered (CNC).** Owner: "give filters while searching for these pipelines … the part name, or … the order ID, or … the machine he has entered for it … or even … by workers login". One search finds an earlier order by part, number, client or machine, words in any order; each order says its parts and machines. Under it, **Machine** and **Worker** filters: Machine lists the machines earlier orders were handed out to (by id, so a renamed one is listed once); Worker is drawn disabled with its reason, since a job only records which login wrote an entry, not who worked. The shared dropdown gained both as optional parts (`SearchableSelectField.filters`, `SearchableSelectOption.detail`); a dropdown that does not use them is unchanged. Found by its test and fixed: choosing a filter took the keyboard off the search. App only. Checked: `packages/core_erp` 1850 pass, 1 skipped, the same 11 failures as the row above; `workspace_type_test` 12 of 12; pictures at 1440×860, light and dark, looked at. Not clicked through in the real app. |
| 2026-12-14 | **No ticks on New Order's pipeline (CNC).** Owner: "I don't want to leak our internal complexity onto the user … I like the dotted we have … give a little smooth curve in the last for end product". A stage's name is clicked to leave it out or put it back; the dotted line passes a stage that is out, its name goes grey in its place, and × or + shows only under the mouse. The line rounds into End product. Saved orders keep their strip. Checked with the row above. |
| 2026-12-14 | **Planned, not built: machines are scanned (CNC).** Owner: "we'll give every machine a barcode, and whatever the workforce … will log in and then scan the QR code they are working on. As simple as that … keep that in mind." A machine already has its code (`machines.barcode`, `MCH` in `kernel/barcodes.js`) and the phone app has the PIN login and the camera. To build: the phone app reads a machine's code, shows the jobs waiting on it, and starting one records worker, machine, job, the stage it is at, and from when to when. Nobody assigns workers. Then a stage shows its machine and worker, and the Worker filter above fills. Hand work with no machine: the bench is entered as a machine, so it has a code too. |
| 2026-12-14 | **A pipeline is made in the order form, not in a window over it (CNC).** Owner, with a picture: "don't open a pop-up upon a pop-up … they'll just see the new pipeline name in the drop down, and down below they can add the nodes as they go … if the stages are increasing, then don't enlarge the pop-up that we have for create order". New, Edit and "New pipeline …" from the search turn the Pipeline field into its name and the dotted line into its stages: typed one after another with Enter, dragged to another place, taken out with ×. Cancel and Save stand on the field's title line. The stages scroll under the field, so 16 of them leave the form its size. An order saved with a pipeline still being written keeps the pipeline first; unfinished, the order says what it needs; refused, the reason is under the name. Esc puts away the pipeline, where it would have closed the order. The tick "New orders use this one" is a star in the name field; Delete asks again in its own button. `stage_pipeline_dialog.dart` is deleted. App only. Checked: `packages/core_erp` 1852 pass, 1 skipped, the same 11 failures as before; `workspace_type_test` 12 of 12; pictures at 1440×860, light and dark, looked at. Not clicked through in the real app. |
| 2026-12-14 | **Sample data for a CNC workspace.** Owner: "I want you to seed some data so that I can check the flow." `backend/scripts/seed-cnc-demo.js [server]` saves through the running server as the app does: 4 clients, 5 machines, 3 people, 3 pipelines and 8 orders, S-101 to S-108, one for each state of the flow. It only adds, so it can be run again, and refuses a server that is not on this computer or whose workspace is not CNC. Tried on a copy first, twice; the second run added nothing. |
| 2026-12-14 | **Scrap by weight, for every stage, machine and order (CNC).** Owner: "this CNC process is scrap heavy … most profits comes from scrap. So every machine will have their scrap and every order will have their scrap … the nodes will make their scrap." `work_order_scrap` holds each weight in whole milligrams with its stage, its machine (or none), `occurred_at` and `recorded_at`; it is append-only, and a wrong entry is taken back by a row of the opposite weight. The order, stage and machine totals are sums of it and stored nowhere. Production has **Add scrap** at the top, on each part on a machine and on each job ("the workforce is not adding scrap properly, so that has to be done through … the software itself by the CEO"), also for a part already dispatched; the order's details only show it. A job with scrap cannot be deleted. Pieces that came out bad were called scrap and are now **rejected**. Events `scrap_logged` and `scrap_cancelled` in the job's log feed Material Yield. **Not built:** the worker's own entry, which goes through the same call once machines are scanned (row above: after the scan, the worker enters pieces and scrap kg); selling scrap and its rate per metal, which also needs each part's metal. |
| 2026-12-14 | **From a part in Production to its order, and back (CNC).** Owner: "in orders I can tap on the assigned pipeline and go back here in production. Same here, also give that order button so I can go back to the order … to and fro." An **Order** button on each part on a machine, beside each order in To hand out, and on every job goes to Orders with that order's window open (`OrdersProvider.openOnLine`, by order line, since an order's number can be changed). The window goes back with Open in Production, now also for a part already dispatched; an order with nothing left on the floor lands on All jobs. |
| 2026-12-14 | **Production's bar rebuilt (CNC).** Owner, pointing at it: "work on this". The Shop floor / All jobs switch is the app's own (`SoftSegmentedFilter`); the search moved to the app's top bar like the other masters (`resolveTopStrip`, `WorkOrdersProvider.searchQuery`) and is emptied when Production opens on an order; Read again and Add scrap sit at the right. Test in `shop_floor_test.dart`. |
| 2026-12-15 | **Typing on Orders goes into the search (both workspaces).** Owner: "if user types anything then it is directly in search bar on order's screen". `PaperShortcutManager` sent letters to the search only with nothing focused; on Orders something always is. A late key handler now takes any letter nothing focused used, on the screens in `_typeToSearchScreens` (only Orders). Fields, dialogs and shortcuts keep their keys. Tests in `test/type_to_search_test.dart`. |
| 2026-12-15 | **Keys that work everywhere (both workspaces).** Owner: Ctrl+N new, Ctrl+Enter submit/save, Ctrl+Tab and Ctrl+Shift+Tab down and up the sidebar, on any screen. Ctrl+Enter: `core/shortcuts/submit_anywhere.dart`, heard last by the shell, presses the saving button nearest the cursor; forms with their own Ctrl+Enter (order, challan, item sheet) keep it; a delete or a warning is never answered by it. Ctrl+N: the screen's own new record, else an order. Ctrl+Tab follows the sidebar as arranged. Tests: `submit_anywhere_test.dart`, `type_to_search_test.dart`, `sidebar_nesting_test.dart`, `widget_test.dart`. |
| 2026-12-15 | **New Order, one column after another (CNC).** Owner: first only the order (date, client, PO, completion date, code), by Enter; Next, and the window widens for the files, in sections the user makes and deletes; a part uploaded, and a third column opens for its name and pieces; the program is not attached to the 3D file for now; files are viewed in a 3x2 area in their own column. `CncOrderForm` (own window; the `fromFile` branch is gone from the shared order editor), `OrderFilesPanel`, `CncOrderPartPanel` (parts and pipeline only). Server: `order_file_sections` (the shop's, retired on delete so a file keeps its section's name), `order_files` (by order number, deleted with the order's last line), `GET/POST/DELETE /api/work-orders/file-sections`, `GET /api/work-orders/files`, `files` on intake, checked before anything is made. Programs and Word/Excel files can now be uploaded. Saved orders: Parts and Files tabs. **Bug found and fixed:** files go through the outbox and are named `paper-file-key:<id>` until sent; intake and `updateDetails` go straight to the server and stored that name, so the file opened only on the computer it was picked on. `LocalFirstWorkOrderRepository._storedKeys` sends what waits first; the server answers 409 `file_not_stored` to a placeholder. Orders saved before this keep the placeholder. A new client is made from its name alone, with no window over this one. Tests: `work-orders.test.js`, `cnc_order_form_test.dart`, `order_files_test.dart`. |
| 2026-12-15 | **Two dots under a stage, named Machine and Bench, and files in folders (CNC).** Owner, with a sketch: keep the preview smaller; "instead of deselecting by single click" a stage gives two dots, "first … to assign a machine … second is assigning a bench", each "a new inheritance tree below that node"; folders on lines with a Create folder button; "I can rename then and there". `PipelineTree` draws the dots and the branches, `OrderPipelinePicker` asks for the machine or the bench, `WorkOrderIntake.stagePlaces` sends them. Server: `machine_id/name`, `bench_id/name` on `work_order_stages`; new `work_benches` (`benches.js`); `readPlaces` refuses a machine that is down, and `machineOfPlaces` picks the one that is handed every piece: the first cutting stage's, else the first there is. **Limit:** a piece is held by one machine at a time, so a machine on a second cutting stage is kept on that stage and its pieces are handed over in Production. Renaming: `PATCH file-sections/:id`, `PATCH files/:id` (extension kept), also on a saved order's Files tab. Tests in `work-orders.test.js`, `cnc_order_form_test.dart`, `order_files_test.dart`. |
| 2026-12-15 | **Pipelines in Masters, and the order of Masters (CNC).** Owner: "give pipeline tab in masters … pipeline be the first tab … below a pipeline add machine, then workforce", clients, vendors, items, units. `OrderPipelinesScreen` under the opt-in key `configurator_pipelines`: list at the left, the chosen one written in place at the right with New Order's own `PipelineDraft`/`PipelineWriter`. `production_pipelines` (manufacturing's builder) stays hidden here. `WorkspaceProfile.mastersOrder` gives the sidebar its order; empty for manufacturing. Sample data seeded on the test server with `seed-cnc-demo.js`. Tests: `order_pipelines_screen_test`, `workspace_type_test`. |
| 2026-12-15 | **A low dropdown opens upwards (both workspaces).** Owner: "below 3/4 of the screen, then show the drop down up". `searchable_select.dart` `_upFrom` = 0.7 of the window's height, as the machine in the picture sat at 73 %. Before, it opened down until under 180 px were left. Test: `searchable_select_place_test`. |
| 2026-12-15 | **Material processing asks who brings the material (CNC).** Owner: "instead of machine, give self … one is self and second is client procured". Dots Self / Client Procured in `PipelineTree` (`JobStage.takesMaterial`, by stage code), `MaterialFrom` on `StagePlace`; server `work_order_stages.material_from`, codes `material_from_invalid`, `stage_takes_material`, `stage_takes_no_material`. Needs a server restart. Tests: `work-orders.test.js`, `cnc_order_form_test`. |
