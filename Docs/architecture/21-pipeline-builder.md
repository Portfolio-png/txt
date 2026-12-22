# 21 — Pipeline builder (CNC): the shop draws its own process

Living tracking doc (plan · checklist · flowchart · bugs). Start here after a context loss.
CNC workspace only; Manufacturing's production pipelines are not touched.

## Why

Owner, 2026-12-19, with four pictures (two workflow builders, a product map, and a
batch that splits and comes back together):

> "do you understand what I'm telling you? This is something that I've intuitively
> wanted the user to do and make for themselves."

The pipelines built up to 2026-12-18 are a **list**: stages one after another, and one
level of nodes under a main node, of which an order goes through any **one**
(doc 19, change c329). The pictures need a **graph**:

- 10,000 pieces are cut, then **split** 6,000 / 3,000 / 1,000.
- The 3,000 go to Quality Hold, then a Disposition Decision.
- The 1,000 go to Rework, then Re-inspection.
- All of them **merge** again before Assembly.

That is work on parts of one batch at the same time, which a list cannot say.

### What the owner decided

| Question | Answer (2026-12-19) |
|---|---|
| Split amounts | **Typed on the floor when it happens**, not set in the pipeline |
| Settings for a node | A **side panel on the right**, for the selected node, "only like that" (as in his pictures). No card under a node, no pop-up |
| Where | **CNC only** |

Earlier, still in force: controls go on the drawing where they act; every change is
kept at once; the owner's sketch or picture is a reference to finish, not to copy
(memory `feedback-minimal-on-the-drawing`).

## The shape (one canonical model, design philosophy §2 P1)

A pipeline has **versions**. A version is a graph of **nodes** joined by **lines**.
A **published** version never changes. Changing it makes a new draft from it, so an
order keeps the version it was taken on (§3 rule 3).

### Node kinds

| Kind | In → out | What it means | Its settings (side panel) |
|---|---|---|---|
| **Start** | 0 → 1 | Where the pieces come in | Who brings the material: Self / Client Procured |
| **Operation** | 1 → 1 | Work done on the pieces: Cutting, Quality Hold, Rework, Re-inspection… (a stage from the stage list, or a new one typed) | Machine, bench or anything else, as the snapped blocks |
| **Split** | 1 → 2..6 | The pieces are **divided** and every way runs. How many go each way is typed on the floor | A name for each way |
| **Decision** | 1 → 2..6 | Each piece goes **one** of the ways: pass / fail, partner / own… | A label for each way; **decided when**: when the order is taken, or on the floor |
| **Merge** | 2..6 → 1 | The ways come back together | — |
| **End** | 1 → 0 | Finished pieces (today's "End product") | — |

The c329 kind "a main node with nodes under it, the order goes through any one"
becomes a **Decision decided when the order is taken**, followed by a Merge. Nothing
built so far is lost, and New Order keeps choosing the way as it does now.

### Rules the server enforces (P2; never only the screen)

1. One Start and one End.
2. Every node can be reached from Start, and every node reaches End.
3. No loops in the first version: rework goes forward to a re-inspection, as in the
   owner's picture. A loop back is an open question (below).
4. Each kind has the number of lines in and out its row above says.
5. A line out of a Split or a Decision has a label. Labels are unique per node.
6. An Operation names a stage. A stage appears once per version unless the stage is
   repeatable (as today: `route_stage_repeated`).
7. Only a draft is changed. Publish checks rules 1–6 and freezes the version; it
   refuses with every problem named, and the builder marks those nodes.

### Tables (server, base CREATE, no migration files)

| Table | Holds |
|---|---|
| `stage_pipelines` (exists) | The pipeline's name, default star, active |
| `stage_pipeline_versions` | `pipeline_id`, `version`, `status` draft / published / retired, `published_at`, `published_by` |
| `stage_pipeline_nodes` | `version_id`, `node_key` (stable per version), `kind`, `stage_id` (Operation), `label`, `decided_when` (Decision) |
| `stage_pipeline_lines` | `version_id`, `from_key`, `to_key`, `label`, `position` (order of ways out of a node) |
| `stage_pipeline_node_uses` | What a stage node is done with, by `version_id` + `node_key` (the old `stage_pipeline_uses` is only read by the backfill) |

`stage_pipeline_steps` and `stage_pipeline_uses` are read once at boot: each pipeline
with no version becomes version 1, published, drawn the same (`graphsFromLists` in
`schema.js`). They are not written any more, and leave the base CREATE once every
server has booted on this code. Not one of these is in the local copy on each computer: pipelines are
read from the server only, so the replica stamp is untouched (doc 19 M1).

Positions are **not stored**: the builder lays the graph out itself, top to bottom,
ways side by side, as in the owner's pictures. Proposed because it keeps every
pipeline tidy and removes a whole class of "boxes on top of each other" problems; the
owner can overrule.

### The floor: pieces move between nodes (P4)

Today a job is at **one** stage at a time (`work_order_stages`). With a Split, one
job's pieces are at several nodes at once. So the floor keeps **lots**: how many
pieces of a job are at which node, as append-only moves:

| `work_order_moves` | |
|---|---|
| `work_order_id`, `version_id` | The job and the version it was taken on |
| `from_key` → `to_key` | Null `from_key` = came in at Start |
| `quantity_pcs` INTEGER | Pieces, base unit, units skill |
| `kind` | `entered`, `finished`, `split`, `decided`, `scrapped` (no `merged`: see Step 4 as built) |
| `occurred_at`, `recorded_at`, `actor_id` | Floor time and entry time kept apart (§4 E2) |
| `cancels_id` | A wrong move is taken back by a move that names it, never edited (§4 E1) |
| `way_key` | The way a split or floor decision sent the pieces: the node its line goes to (P5) |

Pieces at a node = what came in − what went out: a projection, rebuildable (§4 E5).

- **Split**: the operator types how many go each way. The server refuses a split
  that does not add up to the pieces there.
- **Decision on the floor**: the operator types how many went each way (950 pass,
  50 fail).
- **Decision when the order is taken**: every piece follows the way chosen in New Order.
- **Merge**: pieces go on as they arrive. The node shows how many are still out on
  the other ways.
- **End**: pieces reaching it are the job's finished pieces (`completed_qty`).

A **job card** is one job at one node with pieces there: what the Shop Floor shows per
machine.

### Events (§4, §5)

Step 1 writes no event rows: the shared `event` table has no callers yet, and a
published version is itself the record, written once and never changed (who published
it and when are on the row). The floor events below start with step 4.

`pipeline_published`, `pipeline_versioned` (Process Routing → Shop-Floor Flow);
`pieces_entered`, `pieces_finished`, `lot_split`, `lot_decided`, `pieces_scrapped`
(Stage Tracking, Quality). They answer: pieces waiting at each node (WIP), time
pieces spend at a node, how much goes to rework or fails a decision, by stage,
machine and part.

## Screens (CNC, Masters › Pipelines)

```
┌────────────┬────────────────────────────────────────┬──────────────┐
│ Pipelines  │  Name ★   v3 published · Draft v4       │  (selected   │
│ list       │  ┌ Library ┐                            │   node)      │
│            │  │Operation│   ● Start                  │  Rework      │
│            │  │Split    │     ┊                      │  Operation   │
│            │  │Decision │   [ Cutting ]  ◖machine VMC1◗│  ─────────   │
│            │  │Merge    │     ┊                      │  machine …   │
│            │  │stages…  │   ◇ Batch split            │  bench …     │
│            │  └─────────┘   ┊      ┊       ┊          │              │
│            │          [6,000] [Q. Hold] [Rework] …   │              │
│            │                ⊕                        │              │
│            │                      Check · Publish    │              │
└────────────┴────────────────────────────────────────┴──────────────┘
```

- **Library** (left of the canvas): the node kinds, then the shop's own stages. Dragged
  onto a line or a ⊕, or clicked to add after the selected node.
- **Canvas**: dotted grid, pan and zoom; nodes are the coloured cards of 2026-12-19
  with a kind label on top; lines dotted, labelled where they leave a Split or a
  Decision; a dashed ⊕ at the end of a way adds the next node there.
- **Side panel**: only while a node is selected; name, kind, the snapped blocks for
  machine / bench / other, the ways of a Split or Decision, "decided when". Closes when
  nothing is selected.
- **Check** marks every node that breaks a rule, with the reason on it; **Publish**
  is drawn disabled with the reason until Check passes.
- A published version opens read-only with **Edit**, which makes the next draft.

New Order and the order view draw the same graph (smaller, no library) with where the
pieces are.

## Phases

Each phase ends tested and is shown to the owner before the next starts.

| Phase | What | Done when |
|---|---|---|
| **P1** Model + rules | Tables, the backfill from today's pipelines, the checker, draft / publish / new-draft endpoints, contract and schema fixtures | Backend tests prove every rule above, the backfill, and that orders already running keep their stages |
| **P2** Builder | Library, canvas with auto layout, side panel, Check, Publish, versions; the app's mock service speaks the new shape | Widget tests + pictures rendered with real fonts in light and dark, looked at before reporting |
| **P3** Orders on versions | New Order picks a published version, chooses intake Decisions, skips nodes; the order view draws the graph | Intake tests; an order on v3 stays on v3 after v4 is published |
| **P4** Floor lots | `work_order_moves`, split / decide typed on the floor (inline on the job card), merge, End; job cards per node on Shop Floor | Tests: a split that does not add up is refused; 10,000 → 6,000 / 3,000 / 1,000 → merged → finished |
| **P5** Tracking | WIP per node, time at node, rework and fail rates from the moves | Numbers equal a hand count on a seeded job |

## Checklist

- [x] Owner's answers recorded (split amounts on the floor; side panel only as pictured; CNC only)
- [x] Owner approves this plan (2026-12-19: "yes start step 1")
- [x] P1 Model + rules (2026-12-19, see below)
- [x] P2 Builder (2026-12-19, see below)
- [x] P3 Orders on versions (2026-12-19, see below)
- [x] P4 Floor lots (2026-12-19, see below)
- [x] P5 Tracking (2026-12-19, see below)
- [x] Mind map node and doc 19 row for each phase (P1 c331, P2 c332, P3 c333, P4 c334, P5 c335)

## Step 1 as built (2026-12-19)

| Piece | Where |
|---|---|
| Rules checker, list ⇄ graph, writing a version | `backend/modules/process_routes/graphs.js` |
| Tables and the boot backfill | `backend/modules/process_routes/schema.js` |
| Versions, drafts, publish, rename; lists read from the published version | `backend/modules/process_routes/pipelines.js` |
| Desk operations (contract) | `process_routes.pipelines.{graph, versions, startDraft, saveDraft, discardDraft, publish, createDrawn, rename}` |
| HTTP | `/api/process-stages/pipelines/drawn`, `/:id/graph`, `/:id/versions`, `/:id/draft` (POST start, PUT save, DELETE throw away), `/:id/publish`, `/:id/name` |
| Orders | `work_orders/service.js`: a pipeline that splits, decides on the floor or has nothing published is refused as `pipeline_not_for_orders` |
| Tests | `backend/test/stage-pipeline-graphs.test.js` (5); the 27 earlier pipeline tests and all 633 backend tests pass; contract, route and schema fixtures re-recorded |

How the old screen keeps working until step 2: the pipeline list answers each
pipeline's published version as the list it always was (`shape: 'list'`), plus
`version`, `hasDraft` and `shape`. The old Save writes the next version, published at
once, and makes none when nothing but the name changed. It is refused
(`pipeline_has_draft`) while a draft is being drawn. Refusals that protect running
orders until step 4:

- the default pipeline cannot be published as a graph New Order cannot take
  (`pipeline_default_for_orders`);
- such a pipeline cannot be made the default (`pipeline_not_for_orders`);
- when no default exists, only a list-shaped pipeline is made one, else Standard.

Decided while building: a draft that is thrown away never was a version, so its number
is used again. Drafts carry a `revision`; a save or publish that names an old one is
refused (`draft_changed`).

## Step 2 as built (2026-12-19)

| Piece | Where |
|---|---|
| The graph in the app: nodes, lines, rule check (same codes and words as the server), list ⇄ graph, edits (insert on a line, add / move / rename / remove a way, change a node, remove a node or a whole split with its merge) | `packages/core_erp/lib/features/process_routes/domain/pipeline_graph.dart` |
| Server calls and the mock that speaks the same shape (versions, drafts, revisions, publish refusals) | `process_route_service.dart` (`pipelineGraph`, `pipelineVersions`, `startPipelineDraft`, `savePipelineDraft`, `discardPipelineDraft`, `publishPipeline`, `createDrawnPipeline`, `renameStagePipeline`; 422 → `PipelineInvalidException`) |
| Auto layout: a split or decision puts its ways side by side and they meet at its merge; a way with nothing on it runs straight down its own column; anything else falls back to rows | `work_orders/presentation/widgets/pipeline_builder_layout.dart` |
| The builder: library (Stage, Split, Decision, the shop's stages, dragged or pressed), canvas (dotted coloured lines, ⊕ on every line to add or drop on, "+ Way" beside each split or decision, zoom out / fit / in, drag to pan), side panel for the pressed stage, split or decision only (name, kind, when it is decided, machine / bench / other, ways: rename, move, take out, add) | `work_orders/presentation/widgets/pipeline_builder.dart` |
| Pipelines screen | `order_pipelines_screen.dart`: list shows `vN · M stages`, `vN · splits or decides`, `Not published`, `· draft open`; New Pipeline asks only a name, then opens the builder |
| New Order | `order_pipeline_picker.dart`, `job_pipeline.dart`: only list-shaped published pipelines are offered until step 3 |
| Tests | `test/pipeline_graph_test.dart` (8: the owner's picture built by edits, rule codes, ways, list ⇄ graph, layout, row fallback, mock versions, HTTP shape); `test/order_pipelines_screen_test.dart` (10, rewritten for the builder) |

How it behaves:

- Every change is kept at once as the draft (one save at a time, naming the revision it
  started from; another window's save reloads instead of overwriting). The toolbar says
  **Kept**, **Saving…** or what went wrong, and the change is undone on the screen.
- A published version opens read-only; **Edit** makes the next draft. **Publish** is
  drawn disabled with "N to fix" until the rules pass; the server's answer replaces the
  app's own check. **Throw Away Draft** and every delete ask once on the same button.
- A new split or decision comes with its merge and one way, so it shows two problems
  until a second way is added.
- A decision "When the order is taken" needs each way named after the stage it starts
  with; its toggle is drawn disabled until the stage has a name.
- Older versions are picked from the clock menu and open read-only with **Back to
  Current**.
- Esc closes the side panel.

Left as it was: `pipeline_flowchart.dart` (the c329 flowchart). Another session rewrote it
on 2026-12-19; the Pipelines screen no longer uses it.

## Step 3 as built (2026-12-19)

Owner: "start step 3".

| Piece | Where |
|---|---|
| The order's way through a graph: at each decision made when the order is taken, the way chosen (by the stage the way starts with), the first when none is; each stage with its node and the decision it was chosen under. Refused: split or decided on the floor (`floor`, until step 4), a choice that is no way of that decision (`choice`) | `graphs.js` `orderPath`, `takesOrders`; `pipelines.js` `forOrder(id, choices)` |
| New rule: each way of a decision made with the order starts with a stage (`decision_way_stage`), since the order chooses the way by it. A way decided on the floor may still go straight on | `graphs.js` `check`; the same in the app's `checkPipelineGraph` |
| Which pipelines New Order takes: `forOrders` on each pipeline (a list, or a graph whose only branches are decided with the order); a graph also carries its `nodes` and `lines`, and every pipeline its `versionId`. The default and the one made default must take orders | `pipelines.js` `read`, `ensureDefault`, `makeDefault`, `publish` |
| The job keeps the version: `work_orders.pipeline_version_id`, `pipeline_version`; `work_order_stages.node_key`. An earlier order's way is copied with its version | `work_orders/schema.js`, `pipeline.js` `give`, `service.js` `pipelineOfJob` |
| An order says the version it was written on (`pipelineVersionId`); one published since is refused (`pipeline_changed`, 409) rather than taken unseen | `work_orders/service.js` `pipelineFor` |
| App: `StagePipeline.orderStages(choices)` walks a list or a graph the same way, and New Order's tree offers each decision's ways on the stage its chosen way starts with (as the main nodes of c329); the part sends `stageChoices` and `pipelineVersionId` | `stage_pipeline.dart`, `pipeline_graph.dart` (`orderPath`, `takesOrders`), `cnc_order_part_panel.dart`, `order_pipeline_picker.dart`, `work_order_models.dart` |
| The order view draws the graph: **Show Drawing** under a job's stages opens the version it was taken on, read only, opened big enough to read on the stage the part is at: its stages numbered as the job's, marked Done / Here / Left out, the ways not taken faded and marked "Not taken". A job taken before versions has the button drawn disabled, saying why | `job_pipeline.dart` `JobDrawing`; `PipelineBuilder.forJob` |
| Pipelines list | "vN · ways chosen with the order" for a graph New Order takes |
| Tests | backend `stage-pipeline-orders.test.js` (3: the walk, the new rule, and over the wire: ways, nodes, version kept after v2, `pipeline_changed`, earlier order's way, default refused); the full backend suite; contract and schema fixtures re-recorded. App: `pipeline_graph_test` (+1), `cnc_order_form_test` (+1: ways several stages long with a decision inside, sent with the version), `job_pipeline_test` (+1: the drawing, its marks, read only, disabled for an old job); 2 New Order tests now expect `pipelineVersionId` |

Decided while building:

- The ways are chosen by stage id, as the main nodes of c329 were (`stageChoices`
  `{ groupStageId, stageId }`): the request did not change shape, and old lists and
  new graphs go through the same code.
- A choice left on a decision the order does not reach is not refused, only not
  walked; the app sends only the choices on the way it goes.

## Step 4 as built (2026-12-19)

Owner: "start step 4", with the four answers above.

| Piece | Where |
|---|---|
| Which versions keep lots: one with a split or a decision made on the floor (`hasLots`). The way such an order goes through: every way of a split or floor decision, only the chosen way of a decision made with the order, each way walked whole (`lotPath`). Such a pipeline now takes orders, also as the default | `graphs.js` `hasLots`, `lotPath`, `takesOrders`; `pipelines.js` `read` (`lots`), `forOrder`, `versionGraph` (internal op `process_routes.pipelines.versionGraph`) |
| The job: `work_orders.pipeline_lots`; its pieces as append-only `work_order_moves` (`from_key` null = came in at Start, `to_key` null = scrapped, `cancels_id` takes a move back, `action_id` groups a split's moves). Pieces at a node = in − out | `work_orders/schema.js`, `pipeline.js` `give` |
| Moving them, each under the job's own queue and a savepoint: `enter`, `finish`, `scrap`, `divide` (all waiting, adding up), `takeBack` (refused once the pieces have moved on), `handOut`, `progress` (a machine's made / scrap counts move its pieces; a lower count takes back its latest moves) | new `work_orders/lots.js` |
| What follows the moves: `completed_qty` = pieces at End, `scrap_qty`, status (done when every piece is made or scrapped), each stage in progress / done / waiting | `lots.js` `follow` |
| Machines per stage: `work_order_machines.node_key`, UNIQUE (job, machine, node). A table with the old two-column UNIQUE is rebuilt once at boot (the module never reached main) | `work_orders/schema.js`, `service.js` `setMachinePieces` |
| HTTP: `POST /api/work-orders/:id/lots/finish`, `/lots/scrap` `{nodeKey, pieces, machineId?, occurredAt?}`; `/lots/divide` `{nodeKey, ways}`; `DELETE /api/work-orders/:id/moves/:moveId`; PUT machines and PATCH progress take `nodeKey`. A lot job's whole-job moves (`moveToStage`, `assignMachine`) are refused as `job_moves_by_pieces` | `routes.js`, `operations.js` |
| Events in `work_order_logs`: `pieces_entered`, `pieces_finished`, `lot_split`, `lot_decided`, `pieces_scrapped`, `move_taken_back`, `machine_assigned` / `machine_released` with the node | `lots.js` |
| App, the order: the drawing is open from the start. Each node says how many are there: "N in" (Start), "N here", "Done", "Left out" (a stage), "N to divide" (a split or floor decision), "N still out" (a merge), "N made" (End); the tooltip names pieces on machines and scrap. Press a stage: a pieces field (filled with those not on machines), **Done**, **Scrap**, beside it on the outer side. Press a split: a field on each way, **Divide T of N** disabled until they add up, Scrap. **Take Back** at the top right names what it takes back. Every button is drawn disabled with its reason | `pipeline_builder.dart` (`_onTheLots`, `_floorControls`, `_takeBackButton`), `job_pipeline.dart` |
| App, Shop Floor: each stage holding free pieces is its own card to hand out ("At Cutting"); a machine's load says the stage it is at | `shop_floor_view.dart`, `cnc_job_dialogs.dart` |
| Online only: lot changes are sent and answered, never queued in the outbox; the demo mode says they need the server | `work_order_repository.dart` `moveLots` |
| Tests | backend `stage-pipeline-lots.test.js` (3: the walk; 10,000 cut on a machine and by hand, a split of 9,999 refused, 6,000 / 3,000 / 1,000, merged, 10 scrapped, a floor check taken back and done again, packed on a machine, made 9,990; a pipeline changed only while all pieces wait at the entry); `stage-pipeline-orders` and `-graphs` changed for split pipelines now taking orders. App: `pipeline_graph_test` (+1, and the floor case now walks), `job_pipeline_test` (+1: counts, Done, Divide only when it adds up, Take Back), `shop_floor_test` (+1: a stage handed out, its machine's count at that stage), `order_pipelines_screen_test` (the default with a split publishes). Pictures rendered with real fonts in light and dark and looked at |

Decided while building:

- **No `merged` move.** A merge holds nothing (owner: pieces go on as they arrive), so a
  move goes from one place pieces rest to the next: a stage, a split, a floor decision
  or the End. Start, a merge, a decision made with the order and a stage left out are
  passed through. The merge's "still out" is the pieces at every node before it.
- A stage's pieces handed to a machine are not offered to Done by hand: they move on as
  the machine logs them, so the field is filled with those still free.
- A job's pipeline can be changed only while every piece waits at its first stage; the
  entry is taken back and made again on the new one.
- The refusal to publish an unusable default now says why in today's words ("an order
  cannot go through this drawing from its Start to its End past a stage"), not "not yet".

## Step 5 as built (2026-12-19)

Owner: "start step 5".

| Piece | Where |
|---|---|
| One version's numbers, read off what the floor recorded at every ask and never stored (§4 E5): per node the pieces waiting now, of how many orders, the longest wait; the time a piece spends there (first in, first out, weighted by pieces, whole seconds); pieces that went on and that were scrapped there. Per way of a split or floor decision the pieces sent down it; per way of a decision made with the order the orders (and their pieces) that took it. Orders taken, not done, pieces asked for, made, scrapped, and an order's average Start-to-End time | new `work_orders/tracking.js` (`trackVersion` pure, `createTracking`) |
| A job kept as lots is read from its moves as they stand: a move less what was taken back of it; the moves taking it back count for nothing. In the order recorded (a piece is recorded coming in before leaving), timed by floor time. A job one stage at a time is read from its stage rows: the whole job (pieces asked less scrapped) is at the stage under way; a done stage entered and left took the time between. A cancelled job waits nowhere | `tracking.js` |
| The way a split or floor decision sent pieces is kept on the move (`work_order_moves.way_key`): two ways can bring pieces to rest at the same next stage. A move from before has it worked out from where it came to rest | `schema.js`, `lots.js` `divide`, `takeBackIn` |
| HTTP: `GET /api/work-orders/pipeline-tracking?versionId=` (`orders.read`); 404 `version_not_found` for a version never published | `routes.js`, `operations.js` (`work_orders.pipelineTracking`), `service.js` |
| App: on the Pipelines drawing of a published or older version, a badge over each stage, split and floor decision ("1,200 waiting · ~2h 10m · 0.9% scrap", purple while pieces wait, grey after), the orders beside the Start, the pieces made beside the End, each way's share on its label (of the pieces divided there, or of the orders at a decision made with the order). Tooltips say the rest. A draft and a version with no orders show none; numbers that cannot be read leave the drawing as it is | `pipeline_tracking.dart` (model, `spanText`, `shareText`), `process_route_service.dart` `pipelineTracking`, `pipeline_builder.dart` (`_withNumbers`, `_wayLabel`, `_track`) |
| Tests | backend `stage-pipeline-tracking.test.js` (3: a lot job and four one-stage-at-a-time jobs, every number counted by hand beside its moves, including a move taken back and a cancelled job; the same numbers over the wire, 404). App `order_pipelines_screen_test` (+2: the badges, tooltips and shares on a published split, none on the next draft; none for a version with no orders). Pictures rendered with real fonts in light and dark and looked at |

Decided while building:

- **Where the numbers show**: on the drawing of the version they are of, in the
  Pipelines master. An older version picked from the clock shows its own. No new
  screen and no switch: a draft has no floor, so it shows none.
- **All time, per version**: no date range yet. A version is already a period: the
  numbers start again when a new one is published.
- **Time at a node** is weighted by pieces: a 1,000-piece order counts a thousand
  times a 1-piece one. It includes time on a machine.
- A one-stage-at-a-time job's scrap is the job's, not a stage's, so stage scrap
  shares come from lot jobs only.

## Owner's answers for step 4 (2026-12-19)

| Question | Answer |
|---|---|
| Merge | Pieces **go on as they arrive**; the merge shows how many are still out on the other ways |
| Scrap | **Scrap from any stage**: each place holding pieces has Scrap beside Finish; a Fail way may still lead to Rework if drawn so |
| Machines | **Hand out per stage**: each stage holding pieces is its own card in "to hand out", given to a machine as a part is today; pieces made on that machine move on to the next stage |
| Dividing at a split or a floor decision | **All waiting pieces at once**: the amounts typed must add up to the pieces there, or it is refused; pieces arriving later are divided when they arrive |

## Open questions (none blocks P1)

1. **Loops**: may a Decision send pieces back to an earlier node (rework and try
   again)? First version says no.
2. ~~**Merge**: should a Merge hold pieces until every way has arrived ("consolidate"),
   instead of passing them on as they come?~~ Answered 2026-12-19: they go on as they arrive.
3. **Scrap at a Decision**: is "fail" a way that leads somewhere (Rework), or can a way
   end in scrap with no node after it?

## How it went

```mermaid
flowchart TD
  a["2026-12-18 list + nodes under a main node (c329)"] --> b["2026-12-19 restyle: colour, dotted lines, Scratch blocks"]
  b --> c["2026-12-19 owner: the user builds the whole process (4 pictures)"]
  c --> d["Answers: split typed on floor · side panel only · CNC only"]
  d --> e["This plan"]
  e --> p1["P1 model + rules: graphs.js, versions, drafts, publish, backfill · 633/633 backend tests"]
  p1 --> p2["P2 builder: library, auto layout, side panel, versions, autosaved drafts · 18 app tests"]
  p2 --> p3["P3 orders on versions: ways chosen with the order, version kept, drawing on the order"]
  p3 --> a4["Owner's answers: go on as they arrive · scrap anywhere · hand out per stage · divide all at once"]
  a4 --> p4["P4 floor lots: work_order_moves, counts on the drawing, Divide / Done / Scrap / Take Back, stage cards on Shop Floor"]
  p4 --> p5["P5 tracking: numbers off the moves and stage times, on the Pipelines drawing (waiting, time, scrap, ways)"]
```

## Bugs found

| Date | Bug | Fixed by |
|---|---|---|
| 2026-12-18 | Nodes under a main node were dropped without a word by a server started before `parent_seq` existed | Server restarted; the app now refuses to pass over a save that lost them |
| 2026-12-19 | `pipelines.js`'s refusal helper took three arguments and dropped anything more, so publish's list of problems never reached the caller | `no()` now carries extra detail |
| 2026-12-19 | With no default, the first pipeline was made the default whatever it was, so a drawn one that splits became what every new order uses | Only a list-shaped pipeline is made the default; otherwise Standard (or the next free "Standard N") is made |
| 2026-12-19 | A way with nothing on it was drawn as a curve across the inner merge of the way beside it | It runs straight down its own column to the merge |
| 2026-12-19 | Esc did not close the side panel after a change, because focus went to the text field | The canvas takes focus back after every change and press |
| 2026-12-19 | The order drawing's lines to ways not taken were not faded: the painter set the dots' opacity to 0.9 over the faded colour | The dots keep the colour's own opacity |
| 2026-12-19 | The order drawing fitted whole was too small to read | It opens at 70% or more on the stage the part is at; the fit button shows all |
| 2026-12-19 | A stage's Done / Scrap strip under the stage covered the merge's "still out" count below it (seen on the render) | The strip sits beside the stage, on the outer side of the drawing |
| 2026-12-19 | The app's demo mode and the server still refused a default pipeline with a split "yet" after step 4 made it take orders | Both now refuse only a drawing no order can go through, saying why |
| 2026-12-19 | Since step 4 a pipeline that splits was listed as "ways chosen with the order", since it now takes orders | The list says "splits or decides" for one kept as lots |
| 2026-12-19 | On the first render the orders badge covered the word Start, and grey badges were hard to read in dark | The Start and End badges sit beside the pill; the grey is darker in dark |
