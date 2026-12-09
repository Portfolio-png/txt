# 17 · Dark mode

Paper gets a dark look in which text and background change together. Every
colour in the palette has a light value and a dark value, chosen as a pair, so
text on its surface stays readable in both.

Start here after a context loss. This file holds the plan, the checklist, how
the work went, and the bugs found along the way.

## Where colour comes from today (2026-12-07)

| Source | Count | In dark mode |
|---|---|---|
| `SoftErpTheme.<token>` (textPrimary, cardSurface, border, …) | 4,197 refs | follows the palette after step 1 |
| `Color(0xFF…)` literals | 2,878 in 169 files | stay fixed: step 2 |
| `Colors.white` / `Colors.black` | 745, ~300 of them backgrounds | stay fixed: step 2 |

## Plan

1. **Switchable palette.** `SoftErpPalette` holds one value per colour token,
   with a `light` palette (today's values, unchanged) and a `dark` one.
   `SoftErpTheme.<token>` becomes a getter that reads the current palette.
   Wherever the analyzer refuses a `const` that is no longer constant, the
   `const` comes out; default parameters become nullable and resolve at build
   time. `PaperThemeMode` (core_erp) picks the palette and redraws every element
   without remounting, so typed input survives. `MaterialApp`'s `ThemeData` is
   built from the live palette.
   **Rollout guard:** the app stays light unless `--dart-define=PAPER_THEME=dark`
   (or `system`) is set. Client Macs see no change until step 3.
2. **Fixed colours to tokens.** The biggest files go first (inventory, pipeline
   builder, items, PM item master, orders…). White backgrounds become surface
   tokens and dark text becomes text tokens.
3. **Setting.** System / Light / Dark in settings, saved in SharedPreferences
   under `paper.themeMode`, default System.
4. **Screen pass.** Go through every screen in dark mode. Fix leftover white
   panels, low contrast, and painters that ignore colour in `shouldRepaint`.

## Checklist

### Step 1
- [x] Analyzer baseline recorded (root: 132 errors, all pre-existing: challan_mobile tests, prototypes, bin; core_erp: 0)
- [x] `SoftErpPalette` light + dark; tokens are getters; light values identical
- [x] `const` removed where refused (1,687 keywords, 150 files, by script); analyzer back to baseline: 0 new errors
- [x] Default parameters made nullable (soft_primitives, company_documents_box, band_form_animation, …)
- [x] `PaperThemeMode` + state-keeping redraw
- [x] `ThemeData` built from the live palette (`lib/main.dart`)
- [x] Palette test (`packages/core_erp/test/theme/soft_erp_palette_test.dart`, 7 tests): light values unchanged, contrast ≥ 4.5 text pairs, ≥ 3 muted
- [x] Existing suites: core_erp 1,523 pass. Root 249 pass / 77 fail, the SAME 77 as on HEAD (checked on a clean worktree): pre-existing, not this change
- [x] Visual check with `PAPER_THEME=dark` via the e2e mirror (never the repo's macOS build; the user's bundle inode was unchanged). Item sheet: dark and readable. Shell, dashboard, inventory: fixed light colours (see below)

### Step 2: fixed colours to tokens
Rule: a literal becomes the token with the same light value. When a new
recurring role appears, it gets a new token. A near-white one-off maps to the
nearest token only when the light shift can't be seen (each one listed here).

- [x] **Shell** (2026-12-07): `app_shell.dart` background gradient → canvas → canvasAlt
  (dark canvasAlt quietened to `#252B48`), logo centre `#F3F5FE` → shellSurface (`#F8F9FD`),
  edge buttons white → cardSurface. `app_sidebar.dart` panel white → cardSurface,
  tiles `#EFEFF2` → **navTile**, drawer tabs white → **navTileRaised**, chevron chip
  → **navTileChip**, settings button `#FDFDFF` → cardSurface. `_SidebarTile.inactiveColor`
  is nullable, resolved at build. `app_topbar.dart` search fill → **glassFill**, account
  chip → **glassChip** / **glassBorder**, avatar → **avatarSurface**, selected chip
  `#EAF8EE` → successBg (same value), its border → **successBorder**.
- [x] **AppButton** (shared, core_erp): secondary `#FDFDFF` → cardSurface, border
  `#E7E8F2` → border (`#E6E8F4`). This fixes every secondary button (Open Scan,
  Create, Stock Actions, …).
- [x] Contrast test extended to the new surfaces. It caught dark tiles too light for
  accent and muted text (D4), which were retuned.
- [ ] Dashboard: maintenance status pills are white
- [x] **`SoftErpTheme.adapt(color)`** for the long tail (2026-12-07). Screens hold
  ~150 one-off literals each (Tailwind slates and tints), so a token for each would
  not scale. Light: returns the colour unchanged (pixel-identical). Dark: flips
  HSL lightness along a tuned falling curve, keeps hue, and drops most saturation
  from pale tints so pale blue panels don't turn vivid navy. Translucent (alpha
  < 0.88) is left alone. Cached per colour. Tests: light identity, translucent
  untouched, order kept, and every adapted text colour on every adapted surface
  ≥ 3:1 (slate body text ≥ 4.5).
- [x] **Inventory** (`inventory_screen.dart`): 19 exact token matches, 323 `adapt()`,
  3 translucent kept, 23 white surfaces → cardSurface, 7 white-on-colour kept.
  68 refused consts removed. The tool for the next screens is
  `scratchpad/dm/adapt_file.py FILE --keep-white LINES` + `strip_const.py`.
- [x] **Segmented control** (Groups / Items / Sets tabs): both copies,
  `core_erp/core/widgets/pm_segmented_control.dart` and
  `lib/features/pm/…/pm_segmented_control_section.dart`, via `adapt()`. Text on the
  gradient stays white.
- [x] **Fill / ink / line roles** (2026-12-07). Flipping every literal broke two
  cases: a deliberately dark card in the light look (its fill turned light under
  white text) and light ink on such a card (it turned dark). There are now three
  functions. `adaptFill` changes only LIGHT fills (L ≥ 0.65); dark cards and strong
  mid-tone buttons and badges stay, so white text on them keeps reading.
  `adaptInk` changes only dark and mid-tone ink (L ≤ 0.7); light ink stays. `adapt`
  flips lines and colours whose role is unknown. The converter takes the role from
  where the colour sits: `BoxDecoration`/`Container`/`backgroundColor`/gradient →
  fill; `TextStyle`/`Icon`/`foregroundColor`/`*Style(` helpers → ink;
  `Border`/`BorderSide` → line; variable names (`fg`, `bg`, …) as a fallback. The same
  rule decides `Colors.white`: ink stays white, fill or line → cardSurface. Unclear
  ones are listed for a person to decide. On Inventory it reproduced the hand
  review exactly.
- [x] **Batch 1** (10 screens + Inventory and the segmented controls re-classified):
  pipeline builder, items, PM item master detail, orders, inventory set editor,
  units, pipeline canvas, structured group editor, delivery challans, existing-part
  conflict dialog. 663 consts removed; one default parameter made nullable
  (`_TinyIconButton.color`); 13 statics frozen by the conversion turned into
  getters (`_FlowStagePalette` stage colours, pipeline-canvas status colours, panel
  label styles, …).
- [x] Batch 1 checked: analyzer 0 new errors; core_erp 1,530 pass; root unchanged
  (same 77 as HEAD); palette tests 15 (adaptFill/adaptInk added). Dark screenshots:
  Orders, Challans and Production runs dark and readable.
- [x] **Batch 2: the rest of the desktop app** (2026-12-08). 158 files under `lib/`
  and `packages/core_erp/lib/` (production runs, dashboard / maintenance, dies,
  machines, jobs, finance aging, PM, clients, sheet widgets, drawings, …): 104
  token matches, 505 fills, 815 ink, 980 other, 139 white surfaces, 110 white kept.
  510 consts removed. 3 default parameters made nullable (`AppCard`,
  `BoardingPassCard.accent`, `FloorViewScreen.tokens`). 48 newly frozen statics
  made getters (drawing palettes, `FloorOpsTokens.factoryMap`, status bar…).
  **Left out on purpose:** `apps/` (phone app and the small apps keep their light
  theme for now), and every file that builds PDF or Excel output
  (`job_card_printer`, `order_report_dialog`, `challan_invoice_reconciliation_screen`,
  `challan_template_mapping_screen`; `delivery_challan_screen` was converted in
  batch 1 and its Pdf colours checked untouched). The converter's patterns are
  word-anchored so `PdfColor(0x…)` / `PdfColors.white` can never match.
- [x] **Barcodes pinned** (D10): `SoftErpTheme.barcodeInk` (fixed `#111827`),
  `barcodePaper` (white), `barcodeBackground` (null in light, white in dark). All 11
  `BarcodeWidget`s use them. Test: they never follow the palette.
- [x] **Roles from names** (D11): a colour assigned to a declaration or getter takes
  its role from the name (`_barFill` → fill, `_barText` → ink, `_barRule` → line).
  All 160 converted files re-classified with it; no kept white changed.
- [ ] Screenshot the Items master: the batch-1 shot tapped the Items tile in the
  Masters drawer but landed on a settings dialog (dark and readable itself).

### Steps 3 and 4
- [x] **Step 3: setting** (2026-12-08). Settings › Appearance, the first pane:
  Light / Dark / Same as this Mac. Kept per computer in SharedPreferences
  `paper.themeMode`, restored in `main()` before the first frame. **Default
  Light** (owner's pick: nobody's app changes on update; switch to System
  after step 4). `PAPER_THEME` still overrides for developer builds and is not
  saved. Picking always notifies (the tick moves even when colours stay).
  Tests: 4 in `soft_erp_palette_test.dart`.
- [x] D12 fixed: `GroupTypeStyle` getters built a new style per read, so
  identity checks failed (3 core_erp tests). One cached style per palette.
- [x] **Step 4: screen pass** (2026-12-08). A dark screenshot sweep of all 22
  sidebar screens plus the item sheet (mirror build, seeded demo data), fixes,
  then a second sweep:
  - **Accent split** (D2/D6): `accentInk` / `accentDarkInk`, the same colour as
    `accent` / `accentDark` in light, `#A99CFF` / `#9D90F7` in dark (≥ 5:1 on
    every dark surface). 238 text/icon uses switched by role; fills and borders
    keep `accent`.
  - **Coloured ink floor** (D13): `adaptInk` never ends below lightness 0.75.
    The curve turned mid-tone violet/blue ink DARKER (the vivid-blue empty-state
    icons on Jobs, Action Center, Employees, Machines, Dies).
  - **Toolbar ring** (D14): `SoftMasterToolbar` was half white, a grey band on a
    dark page. New `veil` token (light `0x80FFFFFF`, dark `0x0AFFFFFF`).
  - **Material swatches** (D15): `Colors.grey.shade200`, `Colors.red` … were
    never converted (only hex and `Colors.white` were). ~158 wrapped by role;
    a pale shade (≤ 300) with no role is a fill, anything else ink.
  - **Near-opaque white fills** (D16): `Colors.white.withValues(alpha: ≥ 0.5)`
    as a fill (pipeline rows, factories, units, materials …) → `adaptFill(white)`
    with the same alpha. Fainter whites are highlights on colour and stay.
  - **Painters** (D17): the mode switch also marks every render object for
    paint, so a CustomPainter whose `shouldRepaint` ignores colour repaints.
  - Production run badge (COMPLETED no longer white), pending stage dots and
    connectors (`textMuted` / `borderStrong` in dark), order status pills
    (server-configured colours through `adaptInk`).
  - **Default is now System** (as agreed at step 3): nothing saved follows the
    computer; the default itself is not saved, so a later change of default
    still reaches people who never picked.
  - Not dark-mode: Floor Pipelines' Run button overflows by 53 px at the
    1600-px test window (only `const` keywords changed on those lines).
  - Left as is: the PM playground hero (a light gradient by design), the
    vivid "New Order" button (a mid-tone fill under white text, reads fine).
- [x] **Blueprint drawings** (2026-12-09, owner: "for dark mode, can we have
  this blue thing?" with a blueprint picture). The raw material planning
  drawings — THE SHEET (`SheetDimensionFigure`) and the strip / coil / roll
  (`BandFormAnimation`) — are a blueprint in dark mode: Prussian-blue paper
  (`#1F62AE` → `#164C8C`), a 10-px grid with a heavier line every fifth, an
  inset white frame, and every line, measurement and face in white at a few
  strengths. Light mode is untouched (each helper returns the light value).
  One helper, `core/theme/blueprint.dart`: `Blueprint.sheet` wraps a drawing's
  panel (light: the same box, laid out exactly as the Container it replaced —
  tested), plus `white/text/pencil` for the painters, so another drawing can
  opt in. Bands: a colour washed over blue
  mixes to grey (clay read as slate), so on blueprint a band's wash is white,
  neighbours a step apart, and its hue is a solid tab along its leading edge
  plus its cut lines — what the legend matches. Painters keep a `blueprint`
  flag in `shouldRepaint`. Checked by rendering both modes to PNG; test
  `test/theme/blueprint_test.dart`.

## How it went

```mermaid
flowchart TD
  A[Survey: 4,197 token refs, 2,878 hex, 745 white/black] --> B[Plan approved: 4 steps, light by default]
  B --> C[Step 1: switchable palette]
  C --> C1[Tokens to getters + dark palette]
  C1 --> C2[Analyzer: 1,708 const errors]
  C2 --> C3[Script strips const, 3 passes; D1 found and fixed]
  C3 --> C4[Nullable colour params; PaperThemeMode; ThemeData from palette]
  C4 --> C5[Contrast test; D2 accent trade-off]
  C5 --> C6[Suites: no new failures]
  C --> D[Step 2: fixed colours]
  D --> D1[Shell + AppButton to tokens; 8 new tokens]
  D1 --> D2[Contrast test caught D4; tiles retuned]
  D2 --> D3[adapt for the long tail; inventory converted]
  D3 --> D3b[Found D5: frozen static styles from step 1, made getters]
  D3b --> D4[Fill / ink / line roles; adaptFill, adaptInk]
  D4 --> D5[Batch 1: D8 swallowed brackets, rebuilt from HEAD; D9 frozen statics]
  D5 --> D6[Batch 2: rest of desktop; PDF/Excel and apps left out]
  D6 --> D7[D10 barcodes pinned; D11 roles from names, all re-classified]
  D --> E[Step 3: setting]
  E --> E1[Appearance pane; saved paper.themeMode; default Light]
  E1 --> E2[D12 group styles cached per palette]
  E --> F[Step 4: screen pass]
  F --> F1[Sweep 22 screens dark]
  F1 --> F2[accentInk split; ink floor; veil; swatches; white fills; repaint]
  F2 --> F3[Second sweep; default System]
```

## Bugs found

| # | What | Where | Status |
|---|---|---|---|
| D1 | Stripping `const` from a local `const x = TextStyle(...)` left `x = ...` (undeclared). Six lines; restored as `final` by comparing with HEAD | phone_settings_sheet, orders_screen, master_data_dialog | fixed |
| D2 | One `accent` cannot be both a fill under white text and a text colour on dark cards at 4.5 contrast. Balanced at about 3.8–4.0 (3:1 UI bar met); split into `accentText` / `onAccent` in step 4 | soft_erp_theme | fixed (accentInk / accentDarkInk) |
| D3 | `full_journey` e2e stops at "add a person at the company": `deal_person_0_tick` not found (full_journey_test.dart:287). Same failure on HEAD in light mode, so it is not dark mode: test drift | integration_test/full_journey_test.dart | open, not this work |
| D4 | First dark navTile `#2A2E3A` / navTileRaised `#343947` put accent at 3.41 / 2.90 and muted at 2.42: below the bar. Retuned to `#262A35` / `#282C38` | soft_erp_theme | fixed |
| D5 | Step 1's script turned `static const TextStyle label = TextStyle(color: token)` into `static TextStyle label = …`: a plain field, set once, never following the palette. The analyzer accepts it, so the step-1 check could not see it. 21 declarations, including every `SheetStyle` text style, plus top-level / static finals. All are getters now; a test pins `SheetStyle` following the palette | sheet_style.dart, min_max_length_field, items_screen, … | fixed |
| D6 | Inventory's "N items" pill: `accentDark` text on `accentSoft` is faint in dark, because accentDark is a fill colour there. Same root cause as D2; fixed by the accent split | inventory_screen.dart ~6102 | fixed (accentDarkInk) |
| D7 | Two more cases of D1: the strip script dropped `const` from a local `const gradient = …`. The script now turns any `const name =` into `final` | pm_segmented_control (both copies) | fixed |
| D8 | The first role-aware converter's literal pattern ended in an optional `)` for the wrapper form, so a bare `Color(0x…)` followed by the caller's own `)` swallowed it: 157 syntax errors over 13 files. Rebuilt from HEAD with the fixed pattern (wrapper and bare forms are separate alternatives, with a self-test on the bad case); step 1's changes to those files were only mechanical and were regenerated | batch 1 files | fixed |
| D9 | Turning a colour inside `static const _x = _FlowStagePalette(...)` into a token makes it `static final`, which is frozen (D5 again). `frozen.py --fix` now runs after every batch | pipeline_builder, pipeline_canvas | fixed |
| D10 | Step 1 left 7 barcodes drawn in `SoftErpTheme.textPrimary`, which is near-white in dark: light bars on a dark ground, which many scanners cannot read. Pinned to fixed ink on white | machine list, orders, employee dialogs, barcode inspector, freelancer listener | fixed |
| D11 | Colours in named declarations (`final Color _barFill = …`) got no role and were flipped, so the sheet's deliberately dark status bar would have turned light. The converter now reads the declaration name | status_bar.dart, drawings | fixed |
| D12 | Batch 2 turned `GroupTypeStyle.hierarchical/component/combination` into getters that build a new style each read; three tests compare with `same()`. Cached one style per palette | group_type_style.dart | fixed |
| D13 | `adaptInk` used the fill curve: a mid-tone violet/blue (lightness ~0.6) came out at ~0.3, darker than it went in, so coloured icons sank into the dark card | app_empty_state and every adaptInk mid tone | fixed: ink floor 0.75 |
| D14 | `SoftMasterToolbar` filled with `0x80FFFFFF`; adapt leaves translucent colours alone, so in dark it was a grey band round every master toolbar | soft_master_data.dart | fixed: `veil` token |
| D15 | Material swatch colours (`Colors.grey.shade200`, `Colors.red`, `Colors.grey[600]`) were outside the converter's patterns, so they stayed light | 124 files | fixed: wrapped by role |
| D16 | `Colors.white.withValues(alpha: 0.92)` row fills stayed white in dark under light text (Floor Pipelines unreadable) | pipelines, factories, units, materials, shop floors … (23) | fixed |
| D17 | A painter that reads tokens in `paint` and compares only its own fields in `shouldRepaint` kept the old colours after a switch | any CustomPainter | fixed: markNeedsPaint on every render object |

## Left for step 2 (white panels seen in dark)

From the step 1 screenshots (2026-12-07). Text now follows the palette and
turns light, but these surfaces are still fixed light colours, so their text
nearly disappears. Fix these first:

1. **App background gradient**: `lib/app/shell/app_shell.dart:187`
   `[Color(0xFFE8E8F0), Color(0xFFA7B9F9)]` = canvas → canvasAlt; use the tokens.
2. **Sidebar**: `lib/app/shell/app_sidebar.dart` (26 hex, 9 `Colors.white`).
   Tile backgrounds are white, so the labels are white on white.
3. **Top bar**: `lib/app/shell/app_topbar.dart` (6 hex). The scan button and avatar
   chip are white.
4. **Dashboard title**: light text on the light gradient (goes away with 1).
5. **Inventory groups table**: light row fills and filter chips
   (`inventory_screen.dart`, 337 hex: the biggest file).
6. **Item sheet**: fine. Disabled "Refresh" / "Save Part" buttons are light grey
   blocks; Material's disabled colours can be tuned in step 4.
