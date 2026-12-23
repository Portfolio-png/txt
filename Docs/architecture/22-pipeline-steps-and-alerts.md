# 22 — Pipeline steps list, rework loops and late-step alerts (CNC)

Living tracking doc (plan · checklist · flowchart · bugs). Start here after a context loss.
CNC workspace only; Manufacturing is not touched. Builds on doc 21 (the pipeline graph,
floor lots, floor numbers), which stays the one data model.

## Why

Owner, 2026-12-22, with the Figma frame "Pipeline Template — idle time per stage"
(file Funnel-Reborn, node 16680:2287):

> "make pipeline creation like this … Every … node … will be like a notification.
> Let's say there is this notifying 2 days. Let's say 2 days are over or coming to be
> over. The user will get the notification on his phone app … for this order ID …
> Just say the node or machine, the parts, and it will give the thing pending or all
> these statuses after it."

The frame is a numbered list of steps under a "When an order is approved" trigger.
Each step card has an icon, a title, a line under it, a **Notify in 2 days** pill and a
⋮ menu. Some cards carry an **If** row ("If not enough in stock → get a supplier quote
first", "If it fails → rework and inspect again (up to 2 times)"). Between the cards are
dashed ⊕ rows ("Add before step 1", "Add between 1 and 2", "Add after step 5"), and one
of them is open as a row of nine icon bubbles. At the top are the chips "5 steps",
"2 'If' rules" and "Used by 12 orders". At the bottom is "Done — customer gets a
shipping notice".

### What the owner decided (2026-12-22)

| Question | Answer |
|---|---|
| List or flowchart | **The list is the builder.** The flowchart stays as a second view of the same pipeline |
| Platforms | **Windows and Android only**: "no one owns mac in this line of market" |
| Who is alerted | **Only the owner** (super admins) |
| Rework loops ("up to 2 times") | **Yes, build it now** |
| How an order with rework shows | **Every pass is shown as steps of its own**: "The pipeline was about 12 steps, and it got to 14 or 16 steps due to rewinds." The owner sees the whole run, repeats included |

## The shape: no new model, a few more facts on it

A step in the list is a node of the doc 21 graph. An If row is a line out of a decision.
The list and the flowchart read and write the same version, through the same save and
the same rules (`process_routes/graphs.js`).

| Added | Where | Meaning |
|---|---|---|
| `icon` | `stage_pipeline_nodes` | One of the nine kinds in the Figma bubbles: material, buying, outside work, shipping, machining, quality, approval, wait, problem |
| `note` | `stage_pipeline_nodes` | The line under the title ("Material and quantity come from the order") |
| `notify_after_s` | `stage_pipeline_nodes` | How long pieces may wait at this step before the owner is told. Integer seconds; typed in days or hours |
| `back` + `most_times` | `stage_pipeline_lines` | A line that goes back to an earlier step, and how many times a piece may take it |
| `pipeline_alerts` | new table, append-only | One row per alert sent: job, step, kind (`soon` / `late`), when, pieces |

New columns go in the base CREATE plus `ensureColumnExists`; no migration file.

### How a pipeline with ways shows as a list

- A **decision** step shows its ways as If rows. A way that has its own steps shows them
  indented under the row, until the ways come back together.
- A **split** step does the same; its rows read "Divide → …" because every way runs.
- A **back line** is an If row: "If it fails → back to step 2 (up to 2 times)".
- A graph the list cannot lay out (ways that cross instead of nesting) opens in the
  flowchart, with a note saying why.

### Rules for back lines (backend, `graphs.js`)

- A back line leaves a **floor decision** and goes to a step **before** it.
- Without its back lines the graph must still have no loops. This is the old
  `pipeline_loop` rule, which now skips back lines.
- `most_times` is 1–9.
- On the floor, a piece is sent back only while that line still has times left. The
  server counts this from the moves (`way_key` = the back line), so the count can be
  rebuilt from the moves.

### How an order with rework shows (owner, 2026-12-22)

The pipeline itself stays as it was drawn: 12 steps, with a back line on the If row.
An **order's** run is shown unrolled. Each time pieces go back, the steps from the
back line's target up to the decision are added again after the decision. They are
drawn as new cards marked "Rework 1", "Rework 2", with their own pieces, times and
machine. A 12-step pipeline with one rework of 2 steps shows 14 steps on that order,
and with two reworks 16.

- **One-stage-at-a-time jobs:** never have a rework. A way back needs a decision made
  on the floor before it (`back_undecided`), and a pipeline with one keeps floor lots,
  so its orders are lot jobs. (Corrected while building S2: the plan had them append
  `work_order_stages` rows.)
- **Lot jobs:** each send-back is a move along the back line (`way_key`), and the pass
  number of every later move is counted from the moves. The order's list is rebuilt
  from the moves, as the floor numbers are.
- **Some pieces back, some on:** when only part of the batch goes back, the pieces that
  go on carry on down the main list. The rework cards sit after the decision with only
  the pieces sent back.
- **Floor numbers (doc 21 P5)** count every pass at the step it belongs to, so a
  step's time and scrap include its rework passes. The count of passes is shown
  beside them.

### When the owner is told

- **Soon:** when a quarter of the time is left. For 2 days that is 12 hours before.
- **Late:** when the time is over.
- Each alert is sent once each time pieces arrive at the step. Pieces that come back
  round a loop start the clock again.
- **Waiting since:** for a job that keeps floor lots, the oldest standing move into the
  step. For a one-stage-at-a-time job, the moment its stage was reached (the finish of
  the stage before it).
- **The alert says:** order no. · part · pieces · step (and its machine, if it has
  one) · how long it has waited · the steps still to come.
  Example: "SO-1042 · Bracket ×12 — Check material, waiting 2 days. Next: Machine the
  parts → Inspect → Pack and ship".
- A server timer looks every 5 minutes, writes `pipeline_alerts` rows and sends an
  id-only live event. Every screen reads the alerts back over one API, which only super
  admins may call.

### How the alert reaches the owner

| Where | How |
|---|---|
| Windows app | A bell with the open alerts, and a Windows notification when a new one arrives |
| Android phone | A background check every 15 minutes (WorkManager) that shows an Android notification. It needs no Firebase account. Tapping it opens the order |
| Later, if alerts arrive late | Firebase push. Some phone brands stop background checks to save battery, and Firebase push gets through anyway. Firebase needs a project from the owner |

## Steps

| Step | What | Done when |
|---|---|---|
| S1 | **Steps list builder.** The Figma list becomes the default Pipelines view (CNC): trigger card, numbered cards with icon, title and note, ⊕ rows with the icon bubbles, ⋮ menu (rename, icon, move up or down, delete), chips, a Done row and a flowchart toggle. Pressing a card opens the existing settings panel (machine, bench, material). The Notify pill is set on the card and saved | A pipeline can be built, published and used by an order without opening the flowchart, and the same version looks the same in both views |
| S2 | **Rework loops.** Back lines with a limit: graph rules, the If row, a curved line back in the flowchart, "Send back" on the floor for lot jobs and one-stage-at-a-time jobs, the limit enforced by the server, floor numbers that count re-entries | The Figma example "rework and inspect again (up to 2 times)" runs on the floor; the order shows every pass as cards of its own (12 steps → 14 → 16); the third send-back is refused |
| S3 | **Alerts on the server and the Windows app.** Waiting-since per job and step, the timer, `pipeline_alerts`, the super-admin API, the live event, the bell and the Windows notification | A job left at a step past its time raises one Soon and one Late alert naming the order, part, pieces, step and the steps still to come, and a hand count agrees |
| S4 | **Android alerts.** The background check, the Android notification, the tap that opens the order | A real Android phone shows the alert with the app closed |

## S1 as built (2026-12-22)

| Piece | Where |
|---|---|
| `icon`, `note`, `notify_after_s` on `stage_pipeline_nodes` (base CREATE + `ensureColumnExists`) | `process_routes/schema.js` |
| Checked as they come in: a picture of the nine, a note ≤ 120, notify 1 s–90 days and only where pieces wait (`node_icon_invalid`, `node_note_long`, `node_notify_invalid`, `node_notify_kind`) | `process_routes/graphs.js` `parse`, `holdsPieces` |
| Written, read, copied into the next draft | `graphs.writeGraph`, `pipelines.graphsOf`, `pipelines.startDraft` |
| App model: `PipelineStepIcon`, `icon` / `note` / `notifyAfterS` / `holdsPieces`, `moveStep` | `process_routes/domain/pipeline_graph.dart` |
| The list | `work_orders/presentation/widgets/pipeline_steps.dart` |
| Steps / Drawing in the bar; list by default; Note in the side panel; Start and End settable in the list | `pipeline_builder.dart`, `order_pipelines_screen.dart` |

Decided while building:

- **A step with no picture chosen** is shown with one guessed from its name ("Inspect…"
  → quality, "Pack…" → shipping, otherwise machining). The guess is only shown, never
  kept; picking one keeps it.
- **Numbers:** every step is numbered in reading order, including the steps down a way,
  so "Add between 2 and 3" always means what it says. The "N steps" chip counts them
  all.
- **Notify times** come from a menu: 4 h, 8 h, 1, 2, 3, 5 days, 1 week, 2 weeks, or
  Don't notify. A step with none set shows a faint "Notify" pill in a draft, and none
  once published.
- **"If" put from the ⊕** makes a floor decision whose first way is "Otherwise" (carry
  on), and asks at once for the second: "If … → then step". "Split" does the same with
  "Way 1".
- **The accent is the app's own**, not the Figma's orange, and the pictures are Material
  icons, close to the Figma ones. Text is at least 13 px (the Figma's 11.5 and 12.5 were
  raised).
- **The Figma's line under the title** ("Reusable pipeline. Each order gets its own
  copy…") is left out: no helper sentences on forms.

## S2 as built (2026-12-22)

| Piece | Where |
|---|---|
| `back` and `most_times` (1–9) on `stage_pipeline_lines` (base CREATE + `ensureColumnExists`), read, written, copied into the next draft, part of the version's signature | `process_routes/schema.js`, `graphs.js`, `pipelines.js`, `operations.js` |
| Rules: in-counts and the no-loops rule use forward lines only; `back_from`, `back_to`, `back_not_back`, `back_undecided`, `line_times_invalid`, `line_times_forward`; `lotPath` ignores back lines | `process_routes/graphs.js` `check` |
| The pass: `from_pass` / `to_pass` on `work_order_moves`; `pass` on `work_order_machines` (its unique key is now order + machine + node + pass, the table rebuilt once when the old key is found) | `work_orders/schema.js` |
| The floor: a place is a node on a pass; a move down a way back arrives on the next pass and is refused with `rework_limit` (409) past the line's most times; every action takes an optional `pass`; Take Back undoes the pass too | `work_orders/lots.js`, `service.js`, `routes.js`, `operations.js` |
| What the order is told: `visits` (came, left, scrapped on each node and pass); the pass on places, scrapped and moves | `lots.lotsDto` |
| Floor numbers: counted at every pass of a step; `cameBack` and `passes` on each node | `work_orders/tracking.js` |
| App model: `goesBack`, `onwardOf`, `backFrom`, `backTargets`, `loopNodes`, `addBackWay`, `backTimes`, `withoutLoneMerges`; the server's back rules mirrored | `process_routes/domain/pipeline_graph.dart` |
| Builder list: "Add an If" asks Then: Carry on, or Back to step N, and Up to once … 9 times; the way ends on a "Back to step N · name" row whose times change there | `pipeline_steps.dart` |
| Drawing: the way back leaves the right side and comes into the right side of the step it goes to, with a ↺ ×N pill that sets the times | `pipeline_builder_layout.dart`, `pipeline_builder.dart` |
| The order: Steps / Drawing on its drawing too. Steps lists the pipeline as drawn, then "Rework 1", "Rework 2"… with the steps gone through again and their own pieces; each card is pressed to finish or scrap the pieces on that pass. The drawing counts every pass, with the rework passes in the tooltip, and pass chips on a step's controls | `pipeline_steps.dart`, `pipeline_builder.dart` |

Decided while building:

- **What counts as a pass:** every way back taken adds one to the pass of the pieces
  that took it; pieces that leave every loop (on to Packing, say) are on pass 0 again.
  A way back's "most times" is checked against the pass the pieces would arrive on, so
  "up to twice" refuses the third.
- **A way back can start from a stage** at the end of an If's way ("If it fails →
  Deburr → back to step 2") or **straight from the decision** ("If it fails → back to
  step 2"), with no stage in between.
- **The way on:** when a decision's other ways all go back, the one left is the rest of
  the run. It has no merge, and it can't be taken out.
- **Numbers on rework cards** are the drawn step's own ("2 Turning" again under Rework
  1). The heading says which rework and how many came back.
- **The shop floor's hand-out to machines** is for first-go pieces only for now.
  Rework pieces are finished from the order. The server already takes a pass on a
  machine row, so the shop floor can follow later.
- **A drawing wider than its canvas** is placed so that what is drawn is in the middle,
  taking the empty side first. Before, the way back fell off the right edge.

## S3 as built (2026-12-22)

| Piece | Where |
|---|---|
| `pipeline_alerts`: order, node, pass, kind (soon / late), waiting since, due, raised, pieces, step, machines, next steps, message, cleared, dismissed (by whom). One row per order + node + pass + kind + waiting since, so an alert is raised once each time pieces arrive | `work_orders/schema.js`, `kernel/registry.js` |
| The check: every open job on a pipeline whose steps have a Notify time. Lot jobs wait from their oldest standing move into the step (each pass on its own); one-stage jobs from the moment their stage started. Soon at a quarter of the time left, Late at the end; a Late closes its Soon; alerts whose pieces have gone or whose order closed are cleared | `work_orders/alerts.js` |
| Next steps: the forward lines after the step, by name, at most 4 then "…". They stop at a split, a floor decision, or an order decision with more than one way, because which way the pieces go is not known yet. "done" when nothing is left | `alerts.js` `nextOnGraph` |
| Operations `work_orders.alerts.list`, `.check`, `.dismiss`: super admins only (`roles: ['super_admin']`). `GET /api/work-orders/alerts` checks first, so the bell is never more than a moment behind | `operations.js`, `routes.js` |
| The timer: first check 20 s after the server starts, then every 5 minutes. When anything was raised or cleared it sends the live event `pipeline_alerts` | `server.js` `startPipelineAlerts` |
| App: `PipelineAlertsService` and `PipelineAlertsProvider` (reads on start, on the live event and every 5 minutes; tells `onNew` once about each alert raised after the first read) | `core_erp/…/work_orders/data/pipeline_alerts.dart` |
| The bell: in the top bar for super admins when the workspace has `stepAlerts` (CNC). Count badge, red if any is late, amber otherwise. The panel lists each alert with its kind, order · part ×pieces, step and machine, how long, when due (Soon), and Next with arrows. Pressing one opens the order; × puts it away | `pipeline_alerts_bell.dart`, `lib/app/shell/app_topbar.dart` |
| Desktop notification: `local_notifier` (Windows, macOS, Linux). "Late: SO-1042 · Check material" with the alert's message; clicking it opens the order | `lib/core/services/desktop_alerts.dart` |

Decided while building:

- **The first read is silent.** Alerts already open when the app starts are in the bell;
  only alerts raised after that make a desktop notification, so opening the app doesn't
  pop up a pile of old ones.
- **A put-away alert stays away** for that arrival. If the pieces leave and come back
  (a rework pass), the new arrival can raise it again.
- **Next steps stop at the first choice.** The alert names only what is certain.
- **Not verified on Windows.** `local_notifier` uses Windows' own notifications. Its
  Windows build has not been run: this Mac can't build for Windows, and the Windows CI
  build runs on a push to `main`. The Mac shows the same notification, which is how it
  was checked here.

## S4 as built (2026-12-22, not yet run on a phone)

| Piece | Where |
|---|---|
| A phone's own key: `pipeline_alert_devices` (person, hash of the key, label, made, last used, ended). A sign-in lasts 12 hours and a new phone sign-in ends the last, so the background check can't use it. The key reads the open alerts and nothing else; only its hash is kept; a new key for the same person ends the old one | `work_orders/schema.js`, `alerts.js` `addDevice`, `revokeDevice`, `feed` |
| `POST /api/work-orders/alerts/devices` (super admins) gives the key once; `POST …/devices/:id/revoke` ends one of the asker's own | `operations.js`, `routes.js` |
| `GET /api/work-orders/alerts/feed` with `X-Alerts-Key`: before the sign-in check (`workOrdersBeforeLoginRouter`), runs the check, answers the open alerts. 401 when the key is unknown or ended, or its person is no longer an active super admin (asked of `accounts.users.get`, now declared in work_orders' uses) | `routes.js` `registerWorkOrdersRoutesBeforeLogin`, `server.js` |
| The phone: on the main app's Android build, when a super admin on a CNC server is signed in, the app asks for a key, keeps it and the server address in the phone's secure storage, counts the alerts open now as told, asks to notify, and has Android run the check every 15 minutes (network needed) | `lib/core/services/phone_alerts.dart`, `lib/app/shell/app_topbar.dart` |
| The background check (`phoneAlertsDispatcher`, `workmanager`): reads the feed with the key; a notification for each alert not shown before (`flutter_local_notifications`, channel "Late steps", the whole message); a key the server refuses stops the checks | `phone_alerts.dart` |
| The tap: the notification carries the order number. The app opens, and once a super admin is signed in it opens that order, as the bell does | `PhoneAlerts.pendingOrder`, `_AlertsAction` |
| Android build: desugaring on (the notification plugin needs it); `sentry_flutter` 8.x raised to Kotlin language 1.8 (Kotlin 2.2 refuses its 1.6) | `android/app/build.gradle.kts`, `android/build.gradle.kts` |

Decided while building:

- **The phone is the main app's Android build,** as suggested, not a new app. No
  separate phone home screen was built: the tap opens the order in the same layout
  the Windows app has. Making that layout fit a phone is its own piece of work.
- **The phone gets a fresh key each time the owner signs in on it,** which ends the
  key before. Signing out does not end it; it ends when a new one is made or the
  person is no longer an active super admin.
- **Background checks, not Firebase.** Some phone brands delay or stop them to save
  battery; if alerts come late on the owner's phone, Firebase push is the next step.

**Not verified:**

- The phone part has not run on a phone or an emulator. The disk filled up during the
  emulator test (117 MB left) and the emulator and the Android build were deleted
  to free it. The Kotlin compile got past the Sentry error before the disk ran out,
  but no APK was finished.
- The notification plugin also registers itself for Windows, macOS and Linux (the
  code calls it only on Android). Those builds have not been run with it.
- The Android app id is still the template default `com.example.paper`. It must be
  chosen before the app is put on anyone's phone; it can't be changed after.

## Drawing tab removed (2026-12-22, c340)

Owner: "remove drawing tab". The Pipelines screen has no Steps / Drawing switch:
the list is the only view. A pipeline whose ways cross, which no list can show,
shows the library and the drawing in the list's place. An order keeps its own
switch, because pieces are divided on its drawing. The floor numbers that were
only drawn on the drawing now sit on the list: on each step and split card
(waiting, average time there, scrap share) and in the top chips (pieces made,
average time an order takes).

Version 1 (owner, 2026-12-22, after two corrections): clients come from Tally
and know WhatsApp and YouTube, so the interface is taught across versions: v1
journal, v2 structure, v3 insights. **In v1 the pipeline itself is the
journal.** The owner builds it as nodes and lines, like n8n but simpler: a node
is a name and a time ("Pre-processing · 1 day"). A node can have options, each
with its own time, drawn as small bubbles on the line just below the node,
side by side on the one straight line (owner rejected full child nodes,
bubbles inside the card, and a line that forks through them): Material → "Self procured · 2
days" / "Client procured · 2 days"; Turning → one bubble per machine.
On an order, once an option is picked the others are hidden and the picked
bubble sticks to the bottom of its node ("✓ Client procured · 21 Dec" on
Material, "Traub · till 4:30 pm" on Turning). The line has no forks. An operator picks the
option and marks the node done; the owner's Android phone gets "order · node ·
status" when a node is done or when its time is up. No pieces in v1. The whole
product being made is "the pipeline", never "material pipeline".

What exists vs what v1 needs: decisions made on the floor, a notify time per
step, time-up alerts and Android alerts are built (S1-S4). Built in c341
(below): a notification when a node is done, each option with its own time as a
bubble below its node. Still to do: hiding pieces, If rules and numbers for v1
behind workspace flags.

Mockups: Figma design file "Linesight Pipeline Mockups", page "Version 1 —
Pipeline is the journal" (build the pipeline, one order on its pipeline with
"What happened", operator marks a node, owner's lock screen). Rejected first
take (journal as a chat) kept on page "Not this — journal as a chat"; the page
"Later versions — structure & insights" is the v2/v3 picture.

## Version 1 as built (2026-12-22, c341)

Owner: "now build this in the app", from the Figma page "Version 1 — Pipeline is
the journal". Behind the workspace flag `pipelineJournal` (CNC on; manufacturing
never sees it).

- **Same data, new view.** No new table. A step with options is stored as a floor
  decision (the step's name), one operation per option (its own notify time) and a
  merge; a plain step is one operation. `journal_pipeline.dart` reads a graph that is
  one straight line into steps and writes steps back. Option names become stages in
  the stage master, as any operation's name does.
- **Builder.** The line of nodes, ⊕ between each pair, option bubbles under their
  node; the right panel holds the name, the time (or the options with a time each),
  Add an option (a plain node gets two), × on an option (down to one turns it back
  into a plain node with that time), Delete this node. A pipeline that is not one
  line (a split, an order decision, a back line) opens the way it always did.
- **An order.** Each node is done, now, time up or still to come. The option an
  order took is stuck to its node; the others are hidden. A node with options and
  pieces waiting shows its options as buttons; picking one sends all pieces that
  way. "Mark X done" finishes the pieces there (or moves a stage-mode order on).
  "What happened" at the right reads the order log with who did each thing.
- **Done alerts.** The server raises a `done` alert for a step finished in the last
  24 hours ("SO-1042 · Bracket — Pre-processing: done by Ramesh. Next: Turning") and
  drops it 24 hours later. Soon and late alerts no longer count pieces, and an
  option is told with its node ("Material · Client procured"). On the first start
  of this server, steps finished in the day before are told once.

Not built yet: the panel's "Tell me on my phone" switches (every node tells the
owner on done and on time up), "Time up" lines in What happened, and turning off
pieces, If rules and numbers elsewhere for version 1.

**Variants pill (2026-12-23, c342).** Owner: "show 2 variants while making pipelines and clicking on will open the right sidebar to show the variations name". While building, a node's options are no longer bubbles on the line: one pill "N variants" sticks to the node's foot, the way the picked option sticks to it on an order. Pressing the pill (or the node) opens the right panel, where the variants are named and timed. The word on screen is now "variant" (Variants, Add a variant, Variant 1).

## Keyboard only (2026-12-23, c343)

Owner: "the last time these guys used something was a calculator"; the build is Windows and can only be tried on the client's PC.

| Key | On the line (a node chosen) | In a box |
|---|---|---|
| ↑ ↓ | Node above / below; its settings follow; it is scrolled into view | Keeps what was typed, back on the line at the node above / below |
| A typed key | Starts the node's name with it | Types |
| Enter | Opens the name (on an empty line: the first node; on a shown version: Edit) | Next box: name → time, or each variant's name → time; after the last box, a new node under this one |
| + (Shift+=, =, numpad +) | Adds a variant, cursor in its name | In a time box: adds a variant |
| Backspace, Delete, −, numpad − | "Delete X?" — Enter deletes, Esc keeps | Deletes a character |
| Esc | Closes the panel | Puts the box back; a node made by Enter and not named yet goes again |
| Ctrl+S (Windows) / ⌘S (Mac) | Publish | Keeps the box, waits for the save, then publishes |

Times are typed: `2` = 2 days, `1.5` = 36 hours, `4h`, `30m`, `1w`, `1 day 4 hours`; Hindi digits and capitals read too. One that cannot be read turns red and keeps the cursor.

Windows care: no Alt / F-keys / Home / End / Insert; keys matched by the character typed (layouts, numpad); Enter in a box arrives as its submit, so a Hindi keyboard finishes its word; a builder narrower than 760 (a 1366×768 laptop at 125%) lays a 360-wide panel over the line and moves the line left. Keys the line has no action for are written once to paper.log (`KEYS …`), so a key that does nothing on the client's PC can be read from here.

Checked: `pipeline_journal_keys_test.dart` presses every key as macOS and as Windows; `order_pipelines_screen_test.dart` presses Ctrl+S and ⌘S. `.github/workflows/windows-tests.yml` runs them on a Windows machine with a release Windows build, on pushes to `main` and `feat/*`. Not checked from here: the client's physical keyboard and Hindi typing tool.

**Fixed the same day (owner on the Mac: "nothing's happening … with keyboard").** Clicking
Pipelines in the sidebar left the keys on the sidebar item, so the line never got them.
The builder now takes the keys when it opens, unless a box is being typed in, and a
click anywhere on the line takes them back. A box is recognised by the EditableText
above its focus (`isTypingIn`); the old check looked at the wrong widget and never
matched. Taking the keys from somewhere else is written to paper.log as
`KEYS pipeline builder took the keys from …`. Tested as macOS and as Windows.


## Keyboard path through the screen (2026-12-23, c344)

Owner: "to come to that menu is quite pathetic" — the nodes worked from the keys, but
nothing reached them. The Pipelines screen is three places side by side: the list, the
pipeline's name, its nodes. Plain keys move like on a map; jump keys for those who learn them.

| Where | Key | Does |
|---|---|---|
| Sidebar (Pipelines item) | → or Enter | Into the list. Tab / Shift+Tab keep walking screens; a screen opened by Tab leaves the keys on the sidebar. |
| List | ↑ ↓ | Choose a pipeline; it opens at the right as you go |
| List | → or Enter | Onto its nodes (the first is chosen) |
| List | ← or Esc | Back to the sidebar |
| List | + | New pipeline: type the name, Enter makes it and puts the keys on its nodes; Esc puts it away |
| Nodes | ↑ on the first | The name box: Enter (or ↓) keeps a changed name and goes back to the nodes; Esc puts the old name back |
| Nodes | ← | The list. Esc closes the open node; with none open, the list |
| Anywhere on the screen, the sidebar too | Ctrl+Shift+1 / 2 / 3 | List / name / nodes. Control on the Mac as well (⌘⇧3 is its screenshot); digits by key place, since Shift+1 types "!" |
| List or name | Ctrl+S / ⌘S | Publish, as on the nodes |

The list and the line are outlined while they hold the keys. Opened by a click or Ctrl+Tab,
the list takes the keys once read. How: `ScreenKeys` (core) links the sidebar and the open
screen; `PipelineKeyPlaces` links the screen and its builder (a request for the nodes waits
while a new pipeline is still read). Only the Pipelines screen sets `ScreenKeys.enter`, so
every other screen's sidebar keys are as they were. Found by its test and fixed: Enter in the
new name box read the name from the last drawing, so a typed name could be refused as empty.
Tests: `pipelines_keyboard_path_test` (5 × macOS and Windows), also in the Windows CI job.

**Fixed the same day (owner: "keyboard controls are not working good in material processing").**
In a node's boxes ↑ ↓ jumped to the node above or below, so in a node with variants
(material processing: its name, then each variant's name and time) the arrows left it
instead of walking its boxes. Now ↑ ↓ walk the open node's boxes like a form, in Enter's
order; past the first or last box, back on the line with the node still open. And a click
on a node or its "N variants" pill always opens it: a second click used to close it, which
closed a node the keys had just opened, so the next ↓ seemed to do nothing. The × or Esc
closes it.

## Open (decide before the step that needs it)

1. **Which Android app (S4).** Answered by building it in the main app's Android build
   (2026-12-22). Still open: a phone-sized layout for CNC, and the Android app id.
2. **Firebase push**, if the background check proves late on the owner's phone.
3. **Earlier rule:** settings for a node go in "a side panel on the right … only like
   that" (2026-12-19). The list keeps that panel for the detailed settings (machine,
   bench, material). Only the title, the note, the icon and the Notify time are set on
   the card itself, as the Figma frame shows.

## Flowchart

```mermaid
flowchart LR
  s1[S1 steps list builder] --> s2[S2 rework loops]
  s1 --> s3[S3 alerts: server + Windows]
  s3 --> s4[S4 Android alerts]
  s2 -. back-line re-entry restarts the clock .-> s3
```

## Checklist

- [x] S1 steps list builder (2026-12-22, c336)
- [x] S2 rework loops (2026-12-22, c337)
- [x] S3 alerts: server + Windows app (2026-12-22, c338; Windows build not run yet)
- [x] S4 Android alerts (2026-12-22, c339; built, not yet run on a phone)
- [x] Version 1: the pipeline is the journal (2026-12-22, c341)

## Bugs log

| # | Found | Fixed |
|---|---|---|
| 2 | S4: the main app's Android build failed: `sentry_flutter` 8.14.2 asks Kotlin for language 1.6, which Kotlin 2.2.20 refuses | Raised to 1.8 for that plugin only in `android/build.gradle.kts` (2026-12-22) |
| 1 | S3: the bell's panel drew its title but no alerts. A menu measures what it holds before showing it, and a list view can't be measured (found by the app test) | The alerts are a plain scrolling column (2026-12-22) |
