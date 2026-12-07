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
3. **The version bar** above the open part's line, whenever saved parts share
   its group and name: `‹  No. 2 — adding  ›` and a pill per version.
   - ‹ › and the pills **flip**: the line shows that version **read-only**,
     with every field that differs from the part being added **highlighted**.
   - **Edit No. 1** opens that version's line for changes right there, with
     **Save No. 1** and **Discard changes**. It is a sheet of its own (one
     row), written by a second binding that carries **no deal**: the
     Developed For and companies on screen are the open part's and never land
     on the old one. Changes are kept per version until saved or discarded —
     flipping away or to another tab keeps them (its pill reads
     `No. 1 · changing`), and leaving the screen asks about them. Column
     menus (edit/delete a property column) are not on that line.
   - **Open in Item Master** for the rest of it (photos, dies,
     machines, its deal). The sheet still never loads a saved part as a row
     of its own (owner, 2026-12-04).
   - Back to the part being added: its own pill, or ›.
   - The bar is one row: no line of text under it saying what is shown — the
     bar turns amber and the shown version's pill is filled (owner, 2026-12-07:
     "remove subtext … we need to save space").
   - A new line matching a family with no properties typed yet: **Take
     properties from No. N** (the newest) fills them.
4. Nothing typed is lost by flipping: the line being added stays a row of the
   sheet; only what is drawn changes.

## Flow

```mermaid
flowchart TD
  A[Saved part open on the sheet] -->|New version| B[New tab: Group, Type, Name, properties copied]
  C[New line: Group, Type, Name typed] -->|matches saved parts| D[Version bar appears]
  B --> D
  D -->|‹ or a pill| E[Older version shown read-only, differences highlighted]
  E -->|Edit No. N| I[Its line opens: change it]
  I -->|Save No. N| E
  I -->|Discard| E
  E -->|Open in Item Master| F[Item Master editor for that part]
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

## Bug log

| # | Found | State |
|---|---|---|
