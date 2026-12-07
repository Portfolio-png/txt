# 16 · Part versions on the onboarding sheet

Plan, checklist, flow and bug log. Edited with every change.

## What the client asked (2026-12-07)

When the physical part changes (a new die, other dimensions), he makes a
**new part** that keeps the **Group, Type and Part Name** and takes the next
**Part No** — Part No is the die generation ("part number is like version",
2026-11-25). While adding it he wants **‹ Part No ›** to flip between the
earlier numbers and the one he is adding, to compare them.

His answers:

| Question | Answer |
|---|---|
| Where | The onboarding item sheet only |
| What the new version copies | The properties (Alloy, Thickness, every + column). Everything else blank: he changes it |
| The old version | Stays a normal part. If production or a client needs the old one changed, he updates the old one |
| "Item type" | The sheet's **Type** column (a subgroup under Group) |
| Compare how | Flip one version at a time |
| Change an old one (later, same day) | "Let the user update details in prior versions": on the sheet, where it is flipped to |

## The model: a view, not a new shape

A part's **versions** are the saved parts filed under the **same group**
(the Type when there is one — the part's `group_id`) with the **same name**
(spaces collapsed, case ignored), in **Part No** order. That is exactly the
scope the backend already counts Part Nos in (`nextPartNo`,
`backend/modules/items/part-identity.js`: group + name), so the next version's
number is the one the sheet already previews and the server already stamps.

No new table, no link column, no backend change. A renamed part leaves its
family; that is what renaming means.

## Plan

1. `partVersionsOf(items, groupId, name)` — pure, in
   `features/items/domain/part_versions.dart`. Oldest number first; a part
   with no number after the numbered ones.
2. **New version** on a saved part's line: a new tab with the same Group,
   Type, Part Name and properties copied; Part No left to the sheet (it
   previews the family's next number; the server stamps it). Dies, machines,
   route, raw material, Developed For, photos: blank.
3. **The version bar** above the open part's line, whenever it has another
   version (saved, or a line of the family on the sheet): `‹ No. 1 · No. 2 ·
   No. 3 · adding ›`, one row, bordered arrows.
   - ‹ › and the pills **flip by making that version the sheet's part**
     (revised 2026-12-07, owner: "changing the version doesn't show that real
     data while the raw material stays stuck"). A version on the sheet is
     selected; a saved one that is not is opened as a row of its own,
     **closed** as a loaded record is (`SheetController.addRecord`). So the
     die, machines, routing, **raw material** and Developed For below are
     **that version's own** — the same code that shows any part, nothing
     drawn on the side.
   - Each version's raw material is its own: `item_die_raw_plans` is per
     (part, die), and a version is a part. Nothing is shared or copied.
   - While flipped away from where flipping started (the **anchor**, ringed
     pill), the bar is amber, the line marks what **Differs** from the anchor,
     and **Back to No. N** returns to it. Moving tabs by hand ends it.
   - To change a version: its line's own **Edit**, then Save — the sheet's
     usual save, with that part's own deal. (The first cut's separate
     Edit/Save/Discard copy and deal-less binding are gone.)
   - Flipping is not leaving a line done: the line left is **not saved** for
     it (`_flipping` skips commit-on-leave), so a half-typed new version waits.
   - A row the bar opened is **closed again** when the bar moves on, if it is
     still as saved; one being changed keeps its tab (pill `No. 1 · changing`).
   - Two versions with one Part No (owner keeps duplicates — e.g. a Brass and
     a MildSteel No. 1) read `No. 1 · ADPB23G1FH1` / `No. 1 · ADPM23G1SFH1`.
   - No subtext under the bar (owner: "we need to save space").
   - A new line matching a family with no properties typed yet: **Take
     properties from No. N** (the newest) fills them.
   - The 2026-12-04 rule stands for Part Name picks (they never load a saved
     part); a version pill is a deliberate open, as opening from Items is.
4. Nothing typed is lost by flipping: every line stays a row of the sheet.
5. `SheetController.removeRow` now keeps the cursor on its own row when a row
   above it goes (it kept the index and landed on the next row).

## Flow

```mermaid
flowchart TD
  A[Saved part open on the sheet] -->|New version| B[New tab: Group, Type, Name, properties copied]
  C[New line: Group, Type, Name typed] -->|matches saved parts| D[Version bar appears]
  B --> D
  D -->|‹ or a pill| E[That version becomes the sheet's part: its own die, machines, routing, raw material; differences marked]
  E -->|its line's Edit, Save| F[That version saved, with its own deal]
  E -->|Back to No. N| B
  E -->|› or its own pill| G[Back to the part being added]
  G -->|Save| H[New part, next Part No stamped by the server]
```

## Checklist (design philosophy §6)

- [x] Data shape vs view: a **view** over items (group + name, Part No order).
      No schema change.
- [x] Rules in the backend: the Part No sequence already lives in
      `nextPartNo`; the sheet only previews it.
- [x] Event: a new version is an ordinary `item.created` through the existing
      Track. No new floor event.
- [x] Metric: none new.
- [x] Multi-client: no per-client branch.
- [x] Identifiers: Part No and Part Code as they are.

## Build checklist

- [x] `partVersionsOf` + tests
- [x] New version action
- [x] Version bar, flip, read-only line with differences, Edit in Item Master
- [x] Take properties from the newest version
- [x] Widget test on the sheet
- [x] Mind map (Change 233)
- [x] Edit an earlier version on the sheet: Edit / Save / Discard, no deal
      carried, kept across flips, leave guard (Change 234)
- [x] Widget tests: saved (update goes to No. 1, `deals` not sent), discarded
- [x] Flip = make the version the sheet's part, so raw material / die /
      machines / routing are its own (Change 236); duplicate Part Nos by code
- [x] Widget tests: flip and back (row opened and closed), new version not
      saved by flipping, a changed version keeps its tab, duplicate labels

## Bug log

| # | Found | State |
|---|---|---|
