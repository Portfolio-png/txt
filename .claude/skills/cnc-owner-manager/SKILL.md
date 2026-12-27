---
name: cnc-owner-manager
description: Who does what in the CNC (Linesight job shop) workspace, and which way data flows. Use whenever building or changing anything CNC-only that touches orders on their pipeline, node reports, the manager's phone app, the owner's phone app, the PC (data entry and Production screen), phone alerts, or pieces and kg recorded on a node. Not for the manufacturing workspace.
---

# CNC: the owner on the desktop, the manager on the phone

*Owner's decision, 2026-12-23.* Applies to the **CNC workspace only**
(`WorkspaceProfile.cnc`). The manufacturing workspace is unchanged by everything
here; never branch on the mode in a screen, use profile flags (doc 19).

## 0. What is built versus what this targets

| Piece | State on 2026-12-23 |
|---|---|
| Owner's desktop: pipelines, Production, orders on their line | Built (docs 21, 22). The node panel (Figma screens 6, 7, 12) is **designed, not built**. |
| Phone alerts to the owner (S4) | Built with a phone key; never run on a real phone. |
| Manager's phone app (Figma screens 8–11, 23–24) | **Built 2026-12-27** (`features/manager_phone/`, `ManagerPhoneShell`): shown when `ownerPhoneApp` (CNC), **not** super admin and a phone-sized screen; no new role (reports still need `orders.update`). Orders by client without Time up (alerts stay owner-only); one order = a rail per part (`JobJournal(layout: rail)`) with the Update panel beside the node picked; a Done report also moves its pieces on. The owner's cards and one order show `PipelineAcross` circles (screens 25–26). **Never run on a real phone.** |
| Pieces and kg on a node | **Not built.** Only scrap weight exists (`work_order_scrap.weight_mg`). |
| Owner's phone app (Figma Mumbai screens 13–22, three scenario sections) | **Built 2026-12-26, option A bottom tabs** (`features/owner_phone/`, `OwnerPhoneShell`): Today, Production, one order read only with one Add a note, Alerts, This week. Shown only when `ownerPhoneApp` (CNC), super admin and a phone-sized screen. Notes: `work_order_node_notes`, `POST /api/work-orders/:id/notes`; week: `GET /api/work-orders/week`. Notes go online, not through the outbox. **Never run on a real phone.** |

Read this table before claiming any of the rules below is enforced.

## 0.5 New direction (owner, 2026-12-26): three places, not two

This **supersedes §1 where they differ**.

- **The PC is the data-entry checkpoint.** Orders, pipelines and every other
  entry are made there, and only there. Whoever sits at it (the owner or office
  staff) enters; the PC is not "the owner's screen" any more.
- **The manager runs production from his phone** and reports on the nodes
  (unchanged).
- **The owner has his own phone app** and need not use the PC at all. It reads
  what is in production, gets the alerts (only the owner gets them), adds a
  **note** on a node of an order, and sees a few plain numbers for the week.
  It never enters orders or pipelines, and never pieces or kg (those come only
  from the manager's report). A note shows on the manager's phone and in the
  PC's What happened.
- Owner phone screens start as copies of the manager's (same cards, same
  colours). Designs: Figma Mumbai page, sections "Owner phone app · Scenario 1–3".

## 1. Two people, one level apart

- **Owner** works on the **desktop app (Windows)**. Everything on the desktop is
  the owner's: building pipelines, taking orders, picking, reading what happened,
  being told on the phone when a node is done or its time is up.
- **Manager** works on the **phone app (Android first; iPhone only if a client
  asks)**. The manager is the one who **reports**: a node started, done, still
  working; its pieces and kg; a note; a photo.
- Operators do not use Linesight. The manager reports for the floor. One level
  of abstraction: owner ← manager ← floor.
- The owner **may also report from the desktop** when the manager is away
  (owner, 2026-12-23). Clicking a node in an order's Parts tab moves Order
  Details left and opens the same report beside it: state, pieces, kg, note,
  photo, and the reports already on that node (Figma Mumbai screen 2b). A
  report from the desktop is stored and shown exactly like one from the phone,
  with who sent it and from where.

## 2. Data flows from the phone to the desktop, not back by default

- **Phone → desktop: always.** Every report the manager sends reaches the
  desktop: the node's state, its pieces and kg, the note, the photo, who and when.
  It appears in the node's panel and in the order's "What happened". The desktop
  learns of it the usual way (SSE id-only event, then re-fetch; memory
  `realtime-sse-id-only-events`).
- **Desktop → phone: only what the manager needs to report.** The orders, their
  client, part, pipeline, nodes, the variant picked and each node's time.
  The owner's own work (pipeline drafts and versions, notify settings,
  owner-side views, filters, marketplace, settings) **does not** have to appear
  on the phone. Do not build phone screens for desktop features by default.
- The phone is offline-first: a report is queued in the outbox and sent when the
  network is back (memory `client-outbox`); the desktop shows it once it arrives,
  with the time it happened (`occurred_at`), not only when it was received
  (`recorded_at`).

## 3. Every node carries pieces and kilograms

- Each report on a node records **pieces** and **weight**, side by side. They are
  independent: Material may be 1 piece weighing 1,000 kg (one ton of raw
  material is one piece). There is **no conversion** between pieces and kg.
- Storage follows the units skill and the CNC precedent: pieces as `INTEGER`,
  weight as **integer milligrams** (`*_mg INTEGER`, as `work_order_scrap.weight_mg`).
  Display in kg (`kilogramsText`); parse typed kg (e.g. `812.5`) to mg at the
  boundary. Never store a `REAL` kg.
- The desktop may show what a node took in and gave out (screen 12: came in
  940 kg, went out 812.5 kg, taken off 127.5 kg). That difference is computed
  from reports, never typed.
- This changes the earlier version-1 rule "no pieces": the owner now wants
  pieces and kg on every node.

## 4. Reports are events

A report is append-only (design philosophy §4): a mistaken report is corrected
by a new one, never edited. Register its event type before writing it; keep the
payload to the facts (node key, state, pieces, weight_mg, note, photo asset id).

## 5. The manager's phone (Figma screens 8–11)

- Orders grouped and **sortable by client** (also: time up first, time left,
  order number, newest first).
- An order shows its nodes with the pieces and kg reported on each, and one big
  "Report on <node>" button for the node that is now.
- The report screen: still working / done, pieces (stepper), weight (kg), note,
  photo, Send report. A full screen, not a pop-up on a pop-up.
- Body text ≥ 14, pills ≥ 13 (memory `no-small-fonts`).

## 6. Checklist before building CNC work

- [ ] Is it the owner's (desktop) or the manager's (phone)? Do not put it on both
      by default.
- [ ] If the manager does it, does the desktop show the result?
- [ ] Does each node record pieces and weight in mg, with no conversion?
- [ ] Is it an append-only event, queued offline on the phone?
- [ ] Does manufacturing stay exactly as it was?
