# 20 — Part and die codes end in the record's own number

Branch `feat/part-die-codes` (from `main`). Owner's yes, 2026-12-18: "go on, build
that update". The plan the owner approved was put to them on 2026-12-15.

## Why

A code was doing two jobs: being unique, and being something a person reads. It was
built from things that repeat (initials and the Part No), so codes clashed:

- a second part was refused a code, or saved with none, with no message;
- die codes got `-2`, `-3` endings that read like a different die;
- a die shared by two parts was named after only one, so people copied codes.

## The rule

Only the record's own number makes a code unique; the letters are for reading.

| | Before | Now |
|---|---|---|
| Part | `SADP48` | `SADP-1234` (1234 = the part's own number, `items.id`) |
| Part with properties | `SADPB2248` | `SADPB22-1234` |
| Part with no letters | none | `PART-1234` |
| Die | `CDSADP48`, `CDSADP48-2` | `SADP-D48` (48 = the die's own number, `dies.id`) |
| Die with no part | `DIE-<time>` | `DIE-48` |

- Part letters: one per word of the group (the whole lineage, without "Primary
  Group"), the set and the name, at most 12; then each top-level property's code
  (the shop's own Code, else `propertyCodeFor`). The same letters as before.
- Die letters: the part's letters without property codes, so the brass and steel
  versions punched on one tool share one die code.
- **The server gives the code on save**, after the row has its number. Until then the
  app shows `SADP-…` / `SADP-D…`. An offline Mac can't invent a number another one
  also invents.
- **A code is given once and kept.** Renaming, moving or a new Part No does not change
  it. The Part No stays its own field (it carries the dimensions).
- **A code typed by hand is kept as typed** (still unique per group for parts,
  factory-wide for dies).
- **Old codes still find the record.** Every replaced code is kept in
  `item_former_codes` (parts) or `die_former_codes` (dies); search, the scanner,
  reports and the app's own search match it.

### What the server treats as "no code given"

So a Mac still on the old app, which builds codes itself, cannot keep writing old ones:

- blank, or a preview ending in `…` (or `...`);
- an old automatic part code: no `-`, ending in the part's own Part No (and letters);
- an old automatic die code: die-type initials + `D` + one of the part's codes (with
  or without `-N`), `DIE-` followed by a time (10+ digits), or `DIE-NEW-…`;
- the code it already has.

A preview sent on purpose (a variant spawned from `SADP-1234` sends `SADPB22-…`)
keeps its letters: the part is saved as `SADPB22-<its number>`.

A hand-typed part code that happens to end in its own Part No is taken as an old
automatic one. Accepted: it is rare, and the record keeps working.

## Existing parts and dies: renumbered once

When the updated server starts, once (ledger `schema_migrations`, name
`boot/part-die-codes-v1`):

- each part whose code is blank or old-automatic gets the new code; the letters are
  the old code without its Part No (`SADPB2248` → `SADPB22-1234`), or built from the
  names when it had none;
- each die whose code is old-automatic gets its part's letters + `-D` + its number;
  with no part, `DIE-<number>`;
- a die with no linked part (`item_dies` empty) whose old code is
  `<type initials>D<part code>` is matched to that part by the code inside it;
- every old code goes into `item_former_codes` / `die_former_codes`;
- each change is written in that record's history ("Part code SADP48 → SADP-1234").

Dies are not punched yet, so nothing on the floor changes meaning.

## Checklist

- [x] Tracking doc (this file), mind map node (c323)
- [x] Server: `item_former_codes` (items schema) and `die_former_codes` (dies schema), base CREATE, in the registry
- [x] Server: part code on create = letters-id; kept on update; typed kept; old/auto ignored
- [x] Server: die code on create = part letters-D-id / DIE-id; typed kept; old/auto ignored
- [x] Server: one-time renumber at boot, with history rows and former codes
- [x] Server: DTOs carry `formerCodes`; search, scan, reports and die look-up match old codes
- [x] Server: `next-part-identity` previews `SADP-…`
- [x] Server tests: rewritten part identity, die codes, renumber, old-app saves (`part-die-codes.test.js`)
- [x] App: code previews (`part_code.dart`); a new die's code is empty, hint "Given on save"
- [x] App: sheet, item editor, quick entry, variant spawn send no derived code
- [x] App: a Part No change no longer touches the code
- [x] App: held dies found by identity, not their code (`part_die_section.dart`)
- [x] App: local search matches former codes
- [x] App tests
- [x] Full suites: backend `npm test` 607/607; core_erp; root (77 failures, the same 77 as clean `main`)
- [x] Renumber proven on a copy of a real database
- [x] Dies & Tooling says **Die Code**, not Tool Code: the list's column header, the die inspector's fact and the die form's field (owner, 2026-12-18; c327). The stored field stays `tool_code` / `toolCode`; only the words on screen changed. Challan Insights' "Top Tool Code" tile is outside Dies & Tooling and unchanged
- [x] Items list has a **Die Code** column (the part's dies' codes, "D1, D2"; "—" with none) and the dies list a **Die Set** column (`no_of_set`, "—" when not recorded) (owner, 2026-12-18; c328). No server change: the items list already carries each part's dies

## Flow

```mermaid
flowchart TD
  A[Plan approved 2026-12-18] --> B[Server: codes given on save]
  B --> C[Server: renumber once at boot]
  C --> D[Server: old codes searchable]
  D --> E[App: previews, sends no derived code]
  E --> F[App: held dies by identity]
  F --> G[Suites green]
  G --> H[Push branch; main only with the owner's word]
```

## Bugs found on the way

| # | Where | What | Status |
|---|---|---|---|
| 1 | `part_die_section.dart` `_stageDie` | Read `widget.staged.length` after `onStage` had already added the draft to the shared list, so the open index was one past the end: the next hold threw a RangeError. | Fixed: index taken before, then found by identity |
| 2 | Renumber, real snapshot | Die 57 `CDADPB23G1SFH3` had no `item_dies` row, so it had no part and stayed unrenumbered. | Fixed: the part code inside an old die code finds the part |
| 3 | Scanner | A part lettered `DC` gets `DC-12`, which the structured read took as a challan (`DC` prefix). | Fixed: with no check character, an exact stored part or die code (current or former) wins |
| 4 | Quick-entry test | `find.text('Cutting')` hit the held die's tab label as well as the type chip. | Fixed: the test taps the chip |
| 5 | Variant spawn | The app sent `SADPB22-…` and the server dropped the letters, giving `SADP-<id>`. | Fixed: a preview keeps its letters |
| 6 | Known limit | A hand-typed part code in the old shape (no `-`, ending in its own Part No) is read as automatic and replaced. The server previews `PART-…` for a part with no letters; the app shows nothing. | Accepted |

### Renumber trial (copy of `paper-prod-before-local-first-2026-12-08.db`)

Parts 297 `ADPB23G1FH-297`, 298 `ADPM23G1SFH-298`, 300 `ADPB23G1SFH-300`, 301
`ADPM23G1SQH-301`, 305 `ADPM23G2NFH-305`, 306 `RMRBRXXF-306`, 307 `RMRCRXXF-307`,
308 `ADPB23G1SFH-308` (had no code), 309 `ADPB23G1SFH-309`. Die 57 → `ADP-D57`, former
`CDADPB23G1SFH3`. 10 history rows. A second boot changed nothing. The copies were
deleted afterwards.
