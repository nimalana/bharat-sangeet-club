# UI refactor plan

Status: draft 2, 15 Dec 2026, against `dev` at `47e9e24`. Built from a read of the code (every stylesheet, every component in
`components/ui` and `features/*/components`) and from the browser audit run from `TESTING_PLAN.md`: 38 issues (4 S1, 11 S2, 18 S3,
5 S4), logged in `/mnt/project-files/ui-audit/ISSUES.md` with screenshots. Every issue is mapped to a work item in section 3.1. Nothing
in the app is changed by this document.

Contents: 1 Summary · 2 Why the UI looks the way it does · 3 Issue groups and priorities · 4 The design system · 5 Shared components
and their contracts · 6 Working with 21st.dev · 7 Roadmap · 8 The 75 / 25 split · 9 Definition of done · 10 Risks · Appendices

---

## 1. Summary

The portal works and is well tested, but it looks like several redesigns stacked on top of each other, because it is. Four things cause
almost every visible problem:

1. **The styles fight each other.** The area stylesheets are global and unlayered, so they beat the Tailwind classes of the shared
   components, and a handful of `!important` rules on every `input`, `select`, `textarea`, `button` and `a` override whatever a screen
   sets. That is where the double borders around the dropdowns and search boxes come from, and why checkboxes look bloated.
2. **There are no shared form controls.** 32 native `<select>`s, 48 raw `<input>`s (checkboxes, radios, files and date pickers among
   them) and 7 raw `<textarea>`s, each styled by its area. There is no `Select`, `Checkbox`, `Field`, `DatePicker` or file picker.
3. **Every area built its own version of the same thing.** 5 tab bars, 7 empty states, 5 dialog looks, 3 button families (40 distinct button looks on screen), 2 page header
   patterns, 3 dropdown menus, and a hand-made row layout for every list.
4. **There are no scales.** 169 hex colours, 21 breakpoints, about 30 font sizes in 3 font families, spacing picked by hand per rule,
   and two layers that share a `z-index`.

The fix, in order: make the cascade predictable and put one set of tokens under everything (Phase 0); build the missing shared components
with a fixed API (Phase 1); move every screen onto them (Phase 2); redesign the screens that need more than a swap, with 21st.dev
(Phase 3); then lock it in with checks so it cannot drift back (Phase 4).

**Fix first, before the refactor:** four bugs stop people from doing things today, and the redesign of those screens is weeks away, so
they get small in-place fixes in the first days (item A-00): the landing and sign-in pages are blank white between 801 and 900 px wide
(UI-PUB-001); toolbars push Calendar's "Add important date" and Members' controls off screen between 600 and 760 px (UI-GLOBAL-001);
the Check in button is cut off between 821 and 900 px (UI-ATT-001); the admin member list breaks names one letter per line between
1024 and 1180 px (UI-ADM-001). The first two, and the broken sidebar at the same widths (UI-SHELL-001), all come from one global rule,
`nav { position: fixed }` at `styles/shared.css:43`.

The work is split about **75 % Nimalan / 25 % Aditya** (section 8). Nimalan takes everything that benefits from 21st.dev generation: the
new interactive components and the screen redesigns. Aditya takes the foundation, the CSS cleanup and the mechanical swaps. Aditya's
items never wait for 21st.dev output: every component he needs ships first as a plain version with its final API (a "v1"), and Nimalan
later replaces its insides without touching a single call site.

**Decided (Nimalan, 15 Dec):** keep and unify the current look. 21st.dev output is themed to it (section 4.2); screens are fixed and
made consistent, not restyled.

---

## 2. Why the UI looks the way it does (root causes)

| # | Cause | Evidence | What it produces |
|---|---|---|---|
| R1 | **Cascade war.** Tailwind v4 puts utilities in a cascade layer; every area stylesheet is unlayered, so any area rule beats any utility class. On top, global element rules use `!important`. | `app/globals.css` (imports), `styles/shared.css:92` (`button,a,input,select,textarea{border-radius:0!important}`), `styles/shared.css:105` (`input,select,textarea{...border...!important;background...!important}`) | Double borders inside wrappers (Resources search and dropdowns, scope pickers, Members search); checkboxes, radios, file and range inputs with 44 px height, padding and a border; `Input` and `Dialog` sizes that differ from their own classes |
| R2 | **Redesigns layered, never removed.** The shell has three generations of the top bar and sidebar in one file; `:root` is declared twice; the old maroon theme's warm greys and Georgia serif survive next to the new Carolina, Barlow and Inter. | `features/shell/shell.css` (topbar, then portal navigation, then the 238 px sidebar), `app/globals.css` and `styles/shared.css` (`:root`), 56 Georgia rules, `#655d56`, `#746b64`, `#817870`, `#80685f`, `#7b7066`; `styles/late.css` (49 rules that exist only to win ties) | Mixed fonts on one screen, brownish greys next to slate greys, rules nobody can change safely |
| R3 | **No shared form controls.** | 32 `select`, 48 `input`, 7 `textarea` outside `components/ui`; only `Input` and `Textarea` exist, used in 11 files | OS-default dropdowns and date pickers, "No file chosen" file inputs, labels and fields laid out differently in every dialog |
| R4 | **Three styling systems.** Global class CSS (most screens), a CSS module with its own token set (`--resource-*` in `features/resources/components/resources.module.css`), and Tailwind with hard-coded hex values (newer dialogs: `text-[#4c5f6b]` 21 times) | as listed | The same blue, border and grey written three ways; fixes in one system do not reach the others |
| R5 | **Per-area copies of shared patterns.** | Tabs: `attendance-tabs.tsx`, `recordings/tab-list.tsx`, `group-tabs.tsx`, resources `ResourceTabs` (`aria-pressed` buttons in a `<nav>`), studio mode tabs. Empty states: 7 class families. Dialogs: five looks (legacy `.modal`, `FormDialog`/`ConfirmDialog`, the Resources side panel, the Georgia attendance thresholds dialog, the recording studio). Buttons: `Button`, legacy `.primary/.secondary`, resources module buttons. Menus: page menu, account menu, resource composer menu. Headers: `PageTitle` (6 screens) vs hand-made `<h1>` (5). | Screens that feel like different products; every fix done five times |
| R6 | **No scales.** | 169 distinct hex colours, 21 `@media` widths (430 to 1180 px), about 30 font sizes, an 8 px label (`styles/late.css:92`), fixed-pixel grid columns in every list, negative margins to pull text up, toast and dialog both at `z-index: 60` | Uneven spacing, near-miss alignment, rows that cramp between 820 and 1180 px, a toast that can sit under a dialog |

---

## 3. Issue groups and priorities

P0 is foundation and the four blockers, P1 is what a member notices on every visit, P2 is consistency, P3 is polish. "Item" points to
the work item in section 8. Issue ids are rows of the audit log (`ISSUES.md`); "H" ids are the code hypotheses of `TESTING_PLAN.md`.

| Pri | Group | What is wrong (audit evidence) | Fix | Item |
|---|---|---|---|---|
| P0 | Blockers | Blank landing and sign-in at 801 to 900 px (UI-PUB-001); toolbars off screen at 600 to 760 px (UI-GLOBAL-001); Check in cut off at 821 to 900 px (UI-ATT-001); admin member list one letter per line at 1024 to 1180 px (UI-ADM-001) | Small in-place fixes now; the components replace them later | A-00 |
| P0 | Cascade and global overrides (R1) | The global `nav` rule (`styles/shared.css:43`) behind UI-PUB-001 and UI-SHELL-001; `!important` control rule (`styles/shared.css:105`) behind the double borders (UI-GLOBAL-002) and 44 px-tall, 422 px-wide checkboxes (UI-GLOBAL-003); `.modal` overriding `Dialog`'s own width (H4 confirmed) | Layer the legacy CSS under the utilities, remove the `!important` element rules, delete dead rules | A-00, A-02 |
| P0 | Tokens (R6) | 40 text colours and 40 font sizes on screen; 169 hex values in CSS; 21 breakpoints; 3 font families (Inter 19,104 text nodes, Georgia 3,814, Barlow 2,211) | One token file, mapped into Tailwind's theme (section 4) | A-01 |
| P1 | Raw dropdowns and controls (R3) | 15 distinct native controls on screen, OS arrows on every select except Resources (UI-GLOBAL-003); 8 px VIEW/TERM labels (UI-GLOBAL-004); role changes through a bare select | `Select`, `Combobox`, `SegmentedControl`, `Checkbox`, `RadioGroup`, `DateField`, `FileDrop`, `Menu` + confirm for roles | A-03, A-04, A-06, N-02, N-03, N-05, N-06, N-07 |
| P1 | Double borders (R1) | Every search field and scope picker (UI-GLOBAL-002, UI-ADM-002) | Falls out of A-02; then `SearchField` and `ScopePicker` | A-02, N-10 |
| P1 | Responsive breakage | Fixed-pixel grids (H9 confirmed: UI-ADM-001, UI-ATT-001, UI-ATT-002); toolbars and headers that do not wrap (UI-GLOBAL-001, UI-ATT-004, UI-HOME-001, UI-REC-002); calendar horizontal scroll was **not** found (H10 rejected) | `Toolbar` and `PageHeader` with wrapping action slots; `DataRow` stacks by container width | A-00, N-09, N-10, N-11, N-16 |
| P1 | Overlap | Glyph buttons over calendar event chips (UI-CAL-001); Manage button laid over the resource row, which also breaks 3 smoke tests (UI-RES-002); long group names into Open (UI-GRP-001); account menu over the nav at short heights (UI-SHELL-004) | `DataRow` action slot; event chip; collision-aware `Menu` | N-04, N-16, N-21, A-09 |
| P1 | Accessibility | Phone page-menu button has no name (UI-SHELL-002, axe critical); contrast below AA on 96 screen states (UI-GLOBAL-005); focus ring clipped in the sidebar (UI-SHELL-003); tap targets under 44 px (UI-GLOBAL-010) | Name now; `--text-subtle` that passes; sidebar padding; button and tab sizes | A-00, A-08, N-15, A-07, N-14 |
| P2 | Five dialog looks | `.modal`, `FormDialog`, Resources side panel, Georgia thresholds dialog, studio (UI-DLG-001); close glyph over the title (UI-DLG-002) | `Dialog` sizes and `DialogHeader`/`DialogBody`/`DialogFooter`; every dialog on them | A-05, A-06, N-13 |
| P2 | Typography | Georgia next to Barlow and Inter (UI-GLOBAL-006); 9.6 px audit metadata (UI-ADM-003); letter-spaced serif check-in code wrapping (UI-ATT-002) | Two families and one type scale; 12 px floor | A-08, A-00 |
| P2 | Colour | ~20 slate greys, warm leftovers (UI-GLOBAL-012), status colours defined twice | Colour and status tokens | A-08, N-08 |
| P2 | Duplicate components | 40 button looks (UI-GLOBAL-009); 4 empty-state looks and 2 error-state looks on screen (UI-GLOBAL-007, UI-GLOBAL-008); 5 tab bars; 3 menus; 2 header patterns | One of each | A-07, N-12, N-14, N-04, N-09 |
| P2 | Spacing | Sign-in card with no padding (UI-PUB-002); a screen-high gap in Recordings (UI-REC-001); follow-up rows with no gap (UI-ATT-003); view toggle that looks like an empty field (UI-RES-001). Negative margins (H11) were **not** seen to cause overlap: cleanup only | Spacing tokens; `Card`; `DataRow`; `SegmentedControl` | N-25, N-26, A-09, N-16, N-07 |
| P3 | Small things | 20 text glyph icons; long names that wrap seven lines in the account block (UI-SHELL-005); initials with punctuation (UI-GRP-002); toast over the page bottom on phones (UI-GLOBAL-011, H7 rejected as a blocker) | lucide icons; `AccountChip` and `Avatar`; toast placement | A-07, N-15, N-26, N-12 |

### 3.1 Every audit issue and the item that fixes it

An issue with two items gets a quick fix from the first and its lasting fix from the second.

| Issue | Sev | What | Item |
|---|---|---|---|
| UI-PUB-001 | S1 | Landing and sign-in blank at 801 to 900 px (global `nav` rule) | A-00, then A-02 |
| UI-GLOBAL-001 | S1 | Toolbars do not wrap at 600 to 760 px; Calendar and Members controls off screen | A-00, then N-10 |
| UI-ATT-001 | S1 | Check in button and TERM picker cut off at 821 to 900 px | A-00, then N-18 |
| UI-ADM-001 | S1 | Admin member list one letter per line at 1024 to 1180 px | A-00, then N-16, N-24 |
| UI-SHELL-001 | S2 | Sidebar nav turns into a white spread-out box at 821 to 900 px (global `nav` rule) | A-00, then N-15 |
| UI-PUB-002 | S2 | Sign-in card has no padding | N-26, N-25 |
| UI-GLOBAL-002 | S2 | Double borders in search fields and dropdowns | A-02, then N-10 |
| UI-GLOBAL-003 | S2 | Raw native dropdowns, date-time pickers, checkboxes | A-03, A-04, A-06, N-02, N-05 |
| UI-GLOBAL-004 | S2 | 8 px scope-picker labels | A-00, then N-10 |
| UI-SHELL-002 | S2 | Phone page-menu button without a name | A-00, then N-15 |
| UI-GLOBAL-005 | S2 | Contrast below AA on muted text | A-08 |
| UI-REC-001 | S2 | Screen-high gap before the club archive | A-09, then N-19 |
| UI-GRP-001 | S2 | Long group name runs into Open | A-09, then N-16 |
| UI-CAL-001 | S2 | Edit and delete glyphs over event chips | N-21 (A-07 swaps the glyphs) |
| UI-ADM-002 | S2 | Admin search shrinks to a square at 821 to 1100 px | A-00, then N-10 |
| UI-DLG-001 | S3 | Five dialog looks | A-05, A-06, N-13 |
| UI-GLOBAL-006 | S3 | Georgia, Barlow and Inter mixed | A-08 |
| UI-GLOBAL-007 | S3 | Two error-state looks | N-12 |
| UI-GLOBAL-008 | S3 | Four empty-state looks | N-12 |
| UI-GLOBAL-009 | S3 | 40 button looks | A-07 |
| UI-SHELL-003 | S3 | Sidebar focus ring clipped | N-15 |
| UI-GLOBAL-010 | S3 | Tap targets under 44 px | A-07, N-14 |
| UI-ATT-002 | S3 | Live-meeting card cramped, code wraps | N-18 |
| UI-ATT-003 | S3 | Follow-up rows crowded on phones | N-16, N-18 |
| UI-ATT-004 | S3 | Attendance header squeezed at 768 to 1100 px | N-09 |
| UI-RES-001 | S3 | View toggle looks like an empty field under 760 px | N-07, N-10 |
| UI-RES-002 | S3 | Manage button laid over the row (and 3 smoke tests fail) | A-00 (test locators), then N-16 |
| UI-REC-002 | S3 | Recordings tabs wrap, search placeholder cut | N-14, N-10 |
| UI-MEM-001 | S3 | Emails break mid-word on member cards | A-09, then N-23 |
| UI-CAL-002 | S3 | Calendar helper text one word per line | N-21, A-08 |
| UI-SHELL-004 | S3 | Account menu over the nav at short heights | N-04, N-15 |
| UI-HOME-001 | S3 | Primary buttons wrap to two lines on phones | N-09 |
| UI-ADM-003 | S3 | 9.6 px audit metadata | A-00 |
| UI-DLG-002 | S4 | Close glyph overlaps the title | A-05, A-06 |
| UI-GLOBAL-011 | S4 | Toast over the page bottom on phones | A-02 (z-index), N-12 |
| UI-GLOBAL-012 | S4 | Warm greys left from the old theme | A-08 |
| UI-SHELL-005 | S4 | Long name grows the account block | N-15, N-26 |
| UI-GRP-002 | S4 | Initials with punctuation | N-26 |

Not covered yet: stage 4 of the testing plan (the deployed site in a real macOS browser) has not run. It can only add rows about native
control rendering, served fonts and the Google sign-in flow; any it adds go to A-00 if S1, otherwise to the component item that owns them.

---

## 4. The design system

### 4.1 Direction

Keep the identity the redesign already chose and the product brief asks for (`PRODUCT.md`, "Brand Commitments"; `app/layout.tsx`
comment): Carolina blue on navy and ivory, square corners, condensed uppercase display type, Inter for reading, thin ink rules, restraint.
The work is to make every screen speak it consistently, not to restyle it.

Nimalan chose this direction on 15 Dec 2026 (keep and unify, over a fresh 21st.dev look). Because every component reads tokens, a later
visual refresh would change token values, not components.

### 4.2 Tokens (`styles/tokens.css`, mapped in `app/globals.css` `@theme`)

Values are consolidated from what the code already uses, so Phase 0 changes how things are written, not how they look (except where two
values that should have been one are merged).

**Colour**

| Token | Value | Replaces / notes |
|---|---|---|
| `--ink` | `#13294b` | also the misnamed `--maroon` (kept as an alias until A-08 removes its uses) |
| `--navy` | `#071a33` | `--maroon-dark` (alias kept) |
| `--carolina` | `#4b9cd3` | |
| `--carolina-pale` | `#e6f2f9` | |
| `--sky` | `#7bafd4` | `--brass` (alias kept) |
| `--ivory` / `--paper` | `#f5f8fa` / `#ffffff` | page / surfaces |
| `--line` | `#b8d3e5` | borders; `--line-strong` = `--ink` for the editorial rules |
| `--text` | `#13294b` | 13.6:1 on ivory |
| `--text-muted` | `#4c5f6b` | 6.2:1 on ivory; replaces `#526774`, `#4f5f6b`, `#4e5d65`, `#4f5e66`, `#52667a`, ... |
| `--text-subtle` | `#5f6e79` | 4.9:1 on ivory (4.6:1 on pale blue, the floor); replaces `#617682`, `#62717b`, `#5f7381`, `#687985`, `#70818d`, `#71818d`, `#75858f`, `#7a8993`, the warm `#655d56`, `#746b64`, `#7b7066`, `#817870`, ... (those under 4.5:1 get darker, which is a fix) |
| `--success` / `-bg` / `-line` | `#2f5d3a` / `#e1eee5` / `#a9cab1` | 6.4:1 fg on bg |
| `--danger` / `-bg` / `-line` | `#8b2832` / `#f5e5e6` / `#d8a3a8` | 7.0:1 |
| `--warning` / `-bg` / `-line` | `#78551e` / `#f4ead2` / `#c89545` | 5.6:1 |
| `--info` / `-bg` / `-line` | `#174672` / `#dcecf7` / `--carolina` | 8.1:1 |
| `--neutral` / `-bg` | `#4c5f6b` / `#eef1f2` | 5.9:1 |

**shadcn aliases (so 21st.dev output is on-brand with no edits).** 21st.dev's builder writes shadcn/ui code that uses semantic classes
(`bg-background`, `text-muted-foreground`, `bg-primary`, `border-input`, `ring-ring`, `bg-popover`, `bg-destructive`, `rounded-md`). Define
those names on top of the tokens:

```css
--background: var(--ivory);        --foreground: var(--ink);
--card: var(--paper);              --card-foreground: var(--ink);
--popover: var(--paper);           --popover-foreground: var(--ink);
--primary: var(--ink);             --primary-foreground: var(--paper);
--secondary: var(--carolina-pale);  --secondary-foreground: var(--ink);
--muted: var(--neutral-bg);        --muted-foreground: var(--text-muted);
--accent: var(--carolina-pale);    --accent-foreground: var(--ink);
--destructive: var(--danger);      --destructive-foreground: var(--paper);
--border: var(--line);  --input: var(--line);  --ring: var(--ink);
```

and in `@theme inline` the matching `--color-background: var(--background)` and so on, plus **`--radius-xs` to `--radius-4xl` set to `0`**,
so every generated `rounded-md` comes out square (the brand) while `rounded-full` stays round for avatars, counts and status pills.

**Type**

| Token | Value | Use |
|---|---|---|
| `--font-ui` | `"Inter Variable", Inter, sans-serif` | everything that is read |
| `--font-display` | `"Barlow Condensed", sans-serif` | page titles, dialog titles, section titles, big numbers (uppercase, weight 600) |
| Scale | 12 · 14 · 15 (body) · 18 · 20 · 24 · 30 · 36 px, display `clamp(44px, 5vw, 70px)` | Tailwind's default scale with `--text-base: 15px` and a `--text-display` step. 12 px is the floor (`a11y-base.test.tsx`). |
| Label style | 12 px, weight 700, uppercase, tracking .08em | field labels, kickers, table heads: one class, not 20 |

Georgia goes. (It was the old theme's voice; the redesign moved to Barlow and Inter and never finished the move.)

**Space, size, shape**

| Token | Value | Notes |
|---|---|---|
| Spacing | Tailwind's 4 px scale (`--spacing: .25rem`) | gaps and paddings come from it; no more 7, 9, 11, 13, 15, 25, 27 px |
| `--page-x` | `clamp(20px, 4.5vw, 72px)` | already in `late.css`; becomes the one page gutter |
| `--page-top` / `--page-bottom` | `56px` / `88px` (phone `40px` / `64px`) | |
| `--stack` | `16px` | default gap between fields and between cards |
| `--section` | `48px` | between page sections |
| `--control-h` | `44px` (sm `36px` on wide screens only) | buttons, inputs, selects |
| Radius | `0`, `9999px` for pills and avatars | |
| `--shadow-pop` | `0 18px 45px rgba(7,26,51,.18)` | menus, popovers (already used twice) |
| `--shadow-dialog` | `14px 18px 40px rgba(23,37,47,.2)` | dialogs (already used) |
| z-index | `--z-sticky: 20`, `--z-sidebar: 40`, `--z-popover: 50`, `--z-dialog: 60`, `--z-toast: 70` | the toast moves above the dialog: a failure toast must stay readable over the dialog it belongs to (`docs/UI_PATTERNS.md` section 1) |
| Breakpoints | `sm 520`, `md 820` (sidebar becomes the top bar), `lg 1100` (narrow sidebar), `xl 1280` | replaces 21 widths; the 700 px tap-target switch moves to `md` |
| Motion | `150ms ease-out` for colour and border; nothing else moves without a reason | reduced-motion rule unchanged |

### 4.3 CSS architecture

1. **Layers.** `app/globals.css` declares `@layer theme, base, legacy, components, utilities;`. Every existing area stylesheet is imported
   into `legacy` (`@import "../features/x/x.css" layer(legacy);`), keeping today's import order inside it. New component styles are Tailwind
   utilities in the component (and, if needed, `@layer components`). Result: a utility on a component always beats a legacy area rule,
   which is what everybody already assumes.
2. **No `!important` in a layer.** Inside cascade layers `!important` inverts: an important rule in `legacy` would beat an important rule
   in `utilities`. So the `!important`s go first (57 today), then the layer move. The only survivors are the focus ring, the dialog
   panel's no-ring rule and the reduced-motion rule (9 declarations), which move to `base`.
3. **Global element rules only in `base`** and only for what is truly global (box sizing, font inheritance, the focus ring, `.sr-only`,
   reduced motion). No borders, heights or backgrounds on bare `input`, `select`, `button`, `nav`.
4. **`cn()` becomes `clsx` + `tailwind-merge`** so `className` passed to a component replaces the default it conflicts with instead of
   racing it (today `Dialog`'s `max-w-[700px]` and a caller's `max-w-[460px]` both apply). `class-variance-authority` for variants, as
   shadcn output expects.
5. **Area CSS shrinks to layout only**, and disappears area by area as screens move onto components. `styles/late.css` is deleted at the
   end of Phase 2 (its 49 rules exist only to win ties that layers make unnecessary). `resources.module.css` keeps its layout but reads
   the global tokens instead of `--resource-*`.
6. `docs/ARCHITECTURE.md` "CSS" and `docs/UI_PATTERNS.md` are updated in the same PRs.

---

## 5. Shared components and their contracts

`components/ui/` is the only place they live (the import rules already allow every area to use it). Each contract below is the **final
public API**. A "v1" is a plain implementation of that API that needs no generated UI; a "v2" replaces the inside (usually with
21st.dev output) without changing the API, so call sites migrated against v1 never change again.

| Component | Today | Replaces | v1 (Aditya) | v2 (Nimalan, 21st.dev) |
|---|---|---|---|---|
| `Field` | none | `<label>Text<input/></label>` patterns, `.modal label`, `.form-pair` | label, help, error, required mark; gives its control `id`, `aria-describedby`, `aria-invalid` through context | restyle only if needed |
| `Input`, `Textarea` | exist | raw inputs and textareas | restyle to tokens, read `Field` context | n/a |
| `Checkbox`, `RadioGroup` | none | 7 checkboxes, 2 radios | native input, `appearance:none`, tokens, 44 px hit area | n/a |
| `Select` | none | 32 native selects | styled native `<select>` (`appearance:none`, lucide chevron) | custom listbox (Radix Select via 21st.dev) |
| `Combobox` | none | long or searchable lists (add member, move to folder, many groups) | uses `Select` v1 | searchable listbox |
| `SegmentedControl` | none | attendance marking per row, list/grid toggle, sign-in/join switch, notation Text/File radios | (Nimalan) | 21st.dev |
| `DateField` | none | 5 `date`/`datetime-local` inputs | native input restyled | calendar popover with typed entry |
| `FileDrop` | `react-dropzone` used in resources only | 5 `type=file` inputs | (Nimalan) | 21st.dev, on `react-dropzone` |
| `Tabs` | 3 ARIA copies + 2 others | 5 tab bars | (Nimalan) | 21st.dev look, today's keyboard behaviour and tests |
| `Menu`, `Popover` | page menu, account menu, composer menu | 3 hand-made menus, row "more" actions | (Nimalan) | Radix Dropdown Menu / Popover via 21st.dev |
| `Dialog` + `DialogHeader`/`DialogBody`/`DialogFooter`, `size` | `Dialog` exists (keep its behaviour and tests) | `.modal`, `.modal-close`, 6 panel widths | slots and sizes (`sm` 460, `md` 560, `lg` 720) | one visual language (refiner) |
| `Button`, `IconButton` | exist | legacy `.primary/.secondary`, resources module buttons, glyph icons | add `link` variant if needed, lucide icons | n/a |
| `PageHeader` | `PageTitle` | `PageTitle` + 5 hand-made headers | (Nimalan) | kicker, title, description, scope, actions, tabs slot |
| `Toolbar`, `SearchField`, `ScopePicker` | `.toolbar`, `.search`, `.scope-picker`, resources toolbar | 4 filter bars | (Nimalan) | 21st.dev |
| `DataList` / `DataRow` | none | per-area grid rows (members, admin, roster, recordings, resources, meetings, sign-ups) | (Nimalan) | 21st.dev; collapses to a card under `md` |
| `Badge`, `StatusPill`, `Stat` | `Badge` (2 variants) | `attendance-status`, `enrollment-status`, `content-scope`, `scope-badge`, `nav-count`, `group-tab-count`, stat tiles | (Nimalan) | 21st.dev |
| `EmptyState`, `Skeleton`, `ErrorBlock`, `Toast` | exist | 7 empty-state styles | (Nimalan) | restyle insides, migrate call sites |
| App shell | `features/shell` | 3 layered layouts in `shell.css` | (Nimalan) | 21st.dev sidebar + mobile top bar + page menu |

### Contracts

```ts
// Select: works inside a <form> (FormData) and controlled.
type SelectOption<V extends string = string> = { value: V; label: string; description?: string; disabled?: boolean; group?: string };
type SelectProps<V extends string = string> = {
  options: SelectOption<V>[];
  name?: string;                                   // submitted with the form (v2 renders a hidden native select)
  value?: V; defaultValue?: V; onValueChange?: (value: V) => void;
  placeholder?: string; disabled?: boolean; required?: boolean;
  size?: "default" | "sm";
  id?: string; "aria-label"?: string;              // or a surrounding <Field>
  ref?: Ref<HTMLElement>;                          // dialogs use it as initialFocus
  className?: string;
};
// '' is a real value today ("Whole club"); v2 must map it to an internal sentinel (Radix refuses '' as an item value).
// Inside an open Dialog, v2 renders its list inside the dialog panel (Radix Portal `container`), so the dialog's focus trap,
// Escape handling and `inert` isolation keep working (components/ui/dialog.tsx). Both are acceptance tests for N-02.

// Field
<Field label="Audience" help="Who sees this date" error={errors.audience} required>{control}</Field>

// Checkbox, RadioGroup, SegmentedControl
<Checkbox name="is_pinned" label="Pin to the top" description?="..." defaultChecked? checked? onCheckedChange? disabled? />
<RadioGroup name="kind" label="Notation" options={[{ value: "text", label: "Text" }, { value: "file", label: "File" }]} value? defaultValue? onValueChange? />
<SegmentedControl label="Mark" options={...} value onValueChange size?="sm" />     // a radiogroup underneath

// DateField: the value is the same string a native input gives, so FormData code does not change.
<DateField name="starts_at" withTime defaultValue="2026-12-15T18:30" min? max? required? />

// FileDrop: keeps a hidden <input type="file" name> so FormData still has the file.
<FileDrop name="proof" accept="image/*" maxSize={8_000_000} multiple={false} label="Proof image" help="JPG, PNG, HEIC up to 8 MB" onFiles? />

// Tabs (keyboard as today: arrows, Home, End, roving tabindex; `locked` as in recordings)
<Tabs label="Attendance sections" idPrefix="attendance" value={tab} onValueChange={setTab}
      items={[{ id: "overview", label: "Overview" }, { id: "excuses", label: "Absence forms", count: 3 }]} locked? />
<TabPanel idPrefix="attendance" value={tab}>...</TabPanel>

// Menu
<Menu label="Account" trigger={<button ...>} align?="start" items={[
  { label: "My profile", onSelect: openProfile, icon?: User },
  { type: "separator" },
  { label: "Sign out", onSelect: signOut, tone?: "danger" },
]} />

// Dialog slots
<Dialog open onClose={close} size="md" dismissible={!saving} closeOnBackdrop={false}>
  <DialogHeader title="Create a group" description?="..." onClose={close} closeDisabled={saving} />
  <DialogBody>...fields...</DialogBody>
  <DialogFooter><Button variant="secondary" onClick={close}>Cancel</Button><Button type="submit" pending={saving}>Create group</Button></DialogFooter>
</Dialog>

// PageHeader, DataRow, Badge
<PageHeader kicker="Club library" title="Resources" description="..." scope="Club-wide" actions={<Button>Add resource</Button>} tabs={<Tabs .../>} />
<DataList label="Members"><DataRow leading={<Avatar/>} title="Asha" meta="Vocal · 2027" status={<StatusPill tone="success">Active</StatusPill>} actions={...} onOpen? /></DataList>
<Badge tone="neutral|info|success|warning|danger|subgroup">Club-wide</Badge>   <StatusPill tone="success">Present</StatusPill>
```

Every component follows `docs/UI_PATTERNS.md` (focus ring from `base`, 44 px targets under `md`, 12 px text floor, reduced motion, names)
and ships with a component test in `tests/component/`.

---

## 6. Working with 21st.dev

The 21st.dev Magic MCP has four tools: **inspiration** (finds existing components and previews, writes no code), **builder** (`/ui`,
generates one new component into the project), **refiner** (improves a component that exists) and a logo search we do not need. Its
output assumes shadcn/ui, Tailwind and Radix. `components.json` (shadcn config, `@/` aliases) is already in the repository, which helps.

**Setup (N-01).** Tokens and shadcn aliases from 4.2 in place; `clsx`, `tailwind-merge`, `class-variance-authority`, `lucide-react` installed
(A-01); a dev-only page (`app/ui-lab/page.tsx`, `notFound()` in production) to look at components in isolation.

**House prompt** (paste at the start of every builder or refiner call):

> React + TypeScript component for a Next.js 16 app with Tailwind v4 and shadcn/ui tokens. Use only the semantic colour classes
> (`bg-background`, `text-foreground`, `bg-primary`, `text-muted-foreground`, `border-input`, `bg-popover`, `bg-destructive`), no hex values.
> Square corners (the theme sets radius to 0; do not add rounded classes except `rounded-full` for avatars and pills). Inter for text,
> `font-display` uppercase for titles. Icons from lucide-react. No custom focus ring classes (the app draws a global one). Controls at least
> 44 px tall. Respect `prefers-reduced-motion`. One component only. Props: <paste the contract from section 5>.

**Order per component:** inspiration first (cheap, no code) to pick a reference, builder once with the house prompt and the contract,
then refiner for changes instead of a second builder call. One component per call; multi-component layouts come out poorly.

**After generation, before the PR** (the reviewer checks the same list):

- [ ] It implements the contract exactly (types match section 5; call sites migrated against v1 compile unchanged).
- [ ] No hex colours, no `rounded-*` except `rounded-full`, no `focus-visible:ring*` or `outline-none` classes.
- [ ] Only the Radix packages it needs were added; `npm run report:bundle` compared with `docs/BUNDLE_BASELINE.md` and the growth
      written in the PR (budget below).
- [ ] Unused exports removed (`npm run knip`), imports follow `npm run lint:boundaries`, `npm run lint:ratchet` passes.
- [ ] No inline `<style>` elements or `style` attributes in server markup (CSP, `next.config.ts`); framer-motion only through the
      existing `LazyMotion` pattern if at all.
- [ ] Component test: keyboard, name, states, and for anything that opens a layer, the "inside a Dialog" case.
- [ ] axe clean in its test; checked at 390 px in the UI lab.

**Bundle budget.** The project treats "no route bigger than before" as part of done (`docs/BUNDLE_BASELINE.md`). Radix primitives share
their positioning, focus and portal code, so the first one costs the most. Budget for Phase 1: **+20 kB gzip** on `/` in total for
`Select`, `Menu`, `Popover`, `Tabs`, `Checkbox` and icons, measured per PR; `DateField` v2 and `FileDrop` load with the dialogs that use
them, not on first load. If a PR goes over, the reviewer decides between lazy loading and accepting it, and the baseline file is updated in
the same PR so the new number is on record.

**Usage.** Rough count of generations: about 2 to 4 per component (14 components) and 4 to 8 per redesigned screen (9 screens), so
roughly 70 to 120 in total, front-loaded in Phase 1. Inspiration calls before builder calls keep the count down.

---

## 7. Roadmap

Weeks are a rough order, not a commitment; points are in section 8.

| Phase | When | Goal | Exit check |
|---|---|---|---|
| 0 Foundation | week 1 | The four blockers fixed (A-00); tokens, dependencies, cascade layers, global overrides gone, 21st.dev set up | Screenshot compare shows only intended changes (double borders gone, checkboxes normal); `!important` count from 57 to 9 (focus ring, dialog panel, reduced motion); tokens in use by the primitives |
| 1 Shared components | weeks 1 to 3 | Every component in section 5 exists at least as v1; v2 of `Select`, `Menu`, `Tabs`, `Dialog` look | UI lab shows all of them; component tests and axe pass; bundle within budget |
| 2 Migration | weeks 2 to 5 | No raw `select`, `input` (outside primitives), `textarea`, `.modal`, glyph icon, legacy button or local tab bar left; colours and type on tokens | `inventory.json` counts at zero for those rows; `styles/late.css` deleted |
| 3 Screen redesigns | weeks 4 to 8 | Each screen rebuilt from the kit where a swap is not enough (dashboard, attendance, recordings, resources, calendar, groups, members, admin, public) | Audit detectors clean for the screen at every viewport; before and after screenshots in the PR |
| 4 Lock-in | week 8 | Checks that stop the drift | CI ratchet fails on a new raw `select`, hex colour in a component, `!important`, Georgia; fresh visual baseline committed; docs updated |

Phase 2 and Phase 3 run as a pipeline by area: Aditya migrates an area's forms and dialogs first, then Nimalan redesigns that area, so
the two never edit the same files in the same week. Suggested area order for both: groups, calendar, members, admin and sign-ups,
announcements, resources, recordings, attendance (the largest last). Nimalan's first redesigns are the dashboard and the public site,
which have almost no forms, so he is never waiting either.

---

## 8. The 75 / 25 split

**This split is a proposal for Nimalan to adjust.** It assumes "75 / 25 of the work by effort". Points: 1 is about half a day to a day
of focused work; 2 is one to two days; 3 is three to four days; 5 is about a week.

Rules it follows:

- **Nimalan** takes every item where 21st.dev generation saves real time: new interactive components (custom listbox, menus, date
  picker, file drop, tabs, data rows, badges, page header, toolbar, app shell) and the screen redesigns. He also owns the look (reviews
  token values) and the final visual pass.
- **Aditya** takes the items that need little or no generated UI: tokens, the cascade fix, plain v1 components with the final API, the
  mechanical swaps of raw elements to shared components, and the CSS cleanup.
- **Aditya never waits for 21st.dev.** His items depend only on his own earlier items. Where he migrates to a component that Nimalan
  will generate (`Select`), he migrates to the v1 he built himself; Nimalan's v2 replaces it later with no call-site change.
- **One PR per item** (or per area for the migration items), branched from `dev`, reviewed by the other person, with before and after
  screenshots at 1280 and 390 px.

### Aditya (about 25 %)

| Id | Item | Pts | Phase | Depends on |
|---|---|---:|---|---|
| A-00 | Audit hotfixes, first days, in place (the components replace them later): delete or scope the global `nav` rule (UI-PUB-001, UI-SHELL-001); let `.toolbar` and the attendance check-in row and title actions wrap (UI-GLOBAL-001, UI-ATT-001); give the admin member grid a usable name column and wrapping search (UI-ADM-001, UI-ADM-002); `aria-label` on the page-menu trigger (UI-SHELL-002); 12 px floor for the scope-picker labels and audit metadata (UI-GLOBAL-004, UI-ADM-003); `exact` locators in `tests/browser/support/screens.mjs` and `specs/csp.spec.mjs:245` so the smoke suite passes again (UI-RES-002 note) | 2 | 0 | none |
| A-01 | Tokens file and `@theme` mapping (4.2, including shadcn aliases, radius 0, z-index, breakpoints); install `clsx`, `tailwind-merge`, `class-variance-authority`, `lucide-react`; new `cn()` | 2 | 0 | none |
| A-02 | Cascade fix (4.3): remove the 48 avoidable `!important`s (and the `!text-*` modifiers in `Button`, there only to win the same fight), move area CSS into `@layer legacy`, delete dead rules and the `.eyebrow` markup, scope or delete the global `nav` rule, fix the toast/dialog z-index; prove it with `npm run test:browser:compare` | 3 | 0 | A-01 |
| A-03 | `Field`, `Checkbox`, `RadioGroup`; `Input` and `Textarea` restyled to tokens and reading `Field` | 2 | 1 | A-01 |
| A-04 | `Select` v1: the section 5 API on a styled native select | 1 | 1 | A-01 |
| A-05 | `Dialog` sizes and `DialogHeader`/`DialogBody`/`DialogFooter` (layout only; `dialog.tsx` behaviour untouched) | 2 | 1 | A-01 |
| A-06 | Migrate forms and dialogs, area by area: every raw `select`, `input`, `textarea`, checkbox and radio to `Field`/`Select`/`Input`/`Textarea`/`Checkbox`/`RadioGroup`, and every `.modal` dialog to the slots; then delete `.modal*` CSS. Date and file inputs stay native here (N-05, N-06 swap them). | 5 | 2 | A-03, A-04, A-05 |
| A-07 | Buttons and icons: 9 legacy `.primary/.secondary` and the resources module buttons to `Button`; 20 glyphs to lucide icons in `IconButton` | 2 | 2 | A-01 |
| A-08 | Type and colour: Georgia out, type scale in, 169 hex values to tokens (`--maroon` uses renamed), status colour duplicates merged | 2 | 2 | A-01, A-02 |
| A-09 | The remaining small layout fixes in areas whose redesign is not next: Recordings section gap (UI-REC-001), long group names (UI-GRP-001), member-card emails (UI-MEM-001); breakpoints consolidated to 4 | 1 | 2 | A-02 |
| A-10 | Lock-in: CI ratchet (grep-based, like `lint:ratchet`) for raw `select`/`input`/`textarea` outside `components/ui`, hex in `.tsx`, `!important`, Georgia; update `a11y-base.test.tsx`, `ARCHITECTURE.md` "CSS", `UI_PATTERNS.md` | 2 | 4 | A-06, A-08 |
| | **Total** | **24** | | |

### Nimalan (about 75 %)

| Id | Item | Pts | Phase | Depends on |
|---|---|---:|---|---|
| N-01 | 21st.dev setup: house prompt, shadcn config check, UI lab page; review A-01 token values | 2 | 0 | (A-01 in parallel) |
| N-02 | `Select` v2: custom listbox, same API, renders inside an open dialog, '' value mapping, mobile | 3 | 1 | A-04 |
| N-03 | `Combobox` (searchable) for long lists | 2 | 1 | N-02 |
| N-04 | `Menu` + `Popover`; replace the page menu, account menu and resource composer menu, keeping the keyboard behaviour their tests pin | 3 | 1 | A-02 |
| N-05 | `DateField` (date and date-time) and swap the 5 native date inputs | 3 | 1 | A-03 |
| N-06 | `FileDrop` on `react-dropzone`, styled with `UploadProgress`; swap the 5 file inputs | 2 | 1 | A-03 |
| N-07 | `SegmentedControl`; use it for attendance marking rows, the list/grid toggle, sign-in/join, notation kind | 2 | 1 | A-01 |
| N-08 | `Badge`, `StatusPill`, `Stat` on the status tokens; replace the 7 badge-like classes and the stat tiles | 2 | 1 | A-01 |
| N-09 | `PageHeader`; move `PageTitle`'s 6 users and the 5 hand-made headers onto it | 2 | 1 | A-01 |
| N-10 | `Toolbar`, `SearchField`, `ScopePicker`; replace the 4 filter bars | 2 | 1 | N-02 |
| N-11 | `DataList` / `DataRow` (responsive row, card under `md`) | 3 | 1 | N-08 |
| N-12 | `EmptyState`, `Skeleton`, `ErrorBlock`, `Toast` restyled; move the 7 empty-state styles onto `EmptyState` | 2 | 1 | A-01 |
| N-13 | Dialog look (refiner over A-05's slots): one title style, one footer, one close button for all five current looks, including the Resources side panel and the studio (UI-DLG-001) | 2 | 1 | A-05 |
| N-14 | `Tabs` (21st.dev look, today's keyboard model and tests); replace the 5 tab bars | 3 | 1 | A-01 |
| N-15 | App shell: sidebar, mobile top bar, page menu on `Menu`; one layout instead of three; `100dvh` | 3 | 1 | N-04 |
| N-16 | Move the list screens onto `DataRow`: members, admin members, sign-ups, group roster, attendance meetings and roster, recordings, resources | 3 | 2 | N-11 |
| N-17 | Redesign: Overview dashboard | 3 | 3 | Phase 1 |
| N-18 | Redesign: Attendance (check-in card, live session, overview, meetings, absence forms, roster marking) | 5 | 3 | A-06 for attendance |
| N-19 | Redesign: Recordings (list, detail, studio, manage, sruthi companion, waveform controls) | 3 | 3 | A-06 for recordings |
| N-20 | Redesign: Resources (onto global tokens and the kit; retire `--resource-*`) | 2 | 3 | A-06 for resources |
| N-21 | Redesign: Calendar (month grid, agenda on phones, event chips, detail) | 3 | 3 | A-06 for calendar |
| N-22 | Redesign: Groups (list, discover, detail tabs, people, spaces) | 3 | 3 | A-06 for groups |
| N-23 | Redesign: Members directory and profile dialogs | 2 | 3 | A-06 for members |
| N-24 | Redesign: Admin console and Sign-up requests (role change through a `Menu` plus a confirm, as `UI_PATTERNS.md` section 3 asks) | 2 | 3 | A-06 for admin |
| N-25 | Redesign: Public landing page and sign-in (sign-in card padding, UI-PUB-002) | 3 | 3 | Phase 1 |
| N-26 | `Card`/`Panel`, `Avatar` (initials from letters only) and `AccountChip` (line clamp) (UI-PUB-002, UI-GRP-002, UI-SHELL-005) | 2 | 1 | A-01 |
| | **Total** | **67** | | |

**Overall: 91 points, Nimalan 67 (74 %), Aditya 24 (26 %).** The audit added the blocker fixes (A-00) and two components (N-26), made the dialog work larger (N-13), and made A-09 smaller, because most of the issues it would have handled are fixed by components.

What Aditya can start on day one: A-00 (the blockers), then A-01, then A-02 to A-05 in any order. What Nimalan can start on day one: N-01 and inspiration research
for N-02, N-04, N-14, N-15; generation starts as soon as A-01 is merged (a day or two). The only cross-dependencies are deliberate and
early: Nimalan's v2s build on Aditya's v1 APIs (which removes any wait for Aditya), and Nimalan's redesigns of an area start after Aditya's
migration of that area (the pipeline in section 7).

Ways to shift the balance if it is off: move N-09 or N-12 (header and feedback restyles, light generation) to Aditya for about 4 points;
or move A-09 and A-10 to Nimalan (about 3 points) if Aditya has less time than expected.

---

## 9. Definition of done (every PR)

- Before and after screenshots at 1280 and 390 px in the PR; for Phase 0 and 2 PRs, `npm run test:browser:compare` on the same data.
  **The repository is public:** screenshots may show only the `[e2e]` fixture accounts and rows. Mask or crop out any real member's
  name or email (the test project holds the club's own accounts too), and keep full sweeps in project files, not in git.
- `npm test`, `npm run lint:ratchet`, `npm run lint:boundaries`, `npm run knip`, `npm run report:bundle` (growth written in the PR).
- New or changed components: component test with axe and keyboard; the patterns in `docs/UI_PATTERNS.md` kept (pending buttons, forms that
  keep their values on failure, dialogs that cannot close while saving).
- The audit detectors (`E2E_SUITE=ui-audit`) clean for the screens the PR touches, once that spec exists.
- No change to behaviour, data or permissions. A UI PR that needs one is split.
- Merged to `dev`, checked on https://bharat-sangeet-test.vercel.app. Nothing goes to `main` from this plan without the usual release step.

---

## 10. Risks

| Risk | Mitigation |
|---|---|
| The cascade fix (A-02) changes how many things look at once | Do it before anything else, alone, with the screenshot compare; accept only intended differences; revert is one PR |
| Radix layers (Select, Menu) inside the custom `Dialog` fight its focus trap, Escape handling and `inert` isolation | Portal into the dialog panel; the "inside a Dialog" test is an acceptance criterion of N-02 and N-04 |
| Generated code drifts from the brand or the a11y rules | Token aliases make the default output on-brand; the post-generation checklist; review by Aditya |
| Bundle growth | Per-PR measurement and the Phase 1 budget; date picker and file drop loaded with their dialogs |
| Aditya and Nimalan edit the same files | The area pipeline; one area at a time per person; small PRs |
| Fixing CSS a redesign will replace | A-09 only touches areas whose redesign is not next; S3/S4 issues in a redesign area are left to the redesign |
| Screenshots with real member names or emails end up in the public repository | Only `[e2e]` data in committed shots (section 9); add real-account rows to the `MASKS` of `tests/browser/support/shots.mjs` |
| A visual refresh is wanted later | Token names and component APIs stay; only token values and some Phase 3 effort change |

---

## Appendix A: native selects and what replaces them

| File:line | What it picks | Target |
|---|---|---|
| `attendance/components/attendance-header.tsx:25,26` | view scope, term | `ScopePicker` (Select) |
| `attendance/components/new-meeting-dialog.tsx:27,29` | audience, code duration | Select |
| `attendance/components/absence-form-dialog.tsx:30,31` | meeting, reason | Select (Combobox if meetings are many) |
| `attendance/components/session-roster.tsx:37` | a member's mark, in each row | SegmentedControl |
| `recordings/components/studio-form.tsx:24` (2) | subgroup, kind | Select |
| `recordings/components/shruthi-companion.tsx:36` (2) | tonic, sound | Select (sm) |
| `recordings/components/waveform-player.tsx:40` | playback speed | Select (sm) or Menu |
| `recordings/components/recording-list.tsx:26` | filter | `ScopePicker` |
| `recordings/components/recording-manage.tsx:88` | kind | Select |
| `recordings/components/club-archive-manager.tsx:119` | access | Select |
| `recordings/components/archive-modal.tsx:73` | access | Select |
| `resources/components/resource-toolbar.tsx:29,30` | scope, sort | `ScopePicker`, Select |
| `resources/components/resource-composer.tsx:22,27` | space, visibility | Select |
| `resources/components/resource-upload-panel.tsx:26` | visibility | Select |
| `resources/components/resource-actions.tsx:188` | move to folder | Combobox |
| `groups/components/create-group-dialog.tsx:15` | enrollment mode | RadioGroup (3 options with explanations) or Select |
| `groups/components/group-settings-dialog.tsx:24` | enrollment mode | same as above |
| `groups/components/roster-list.tsx:17` | a member's group role, in each row | Menu + confirm |
| `calendar/components/event-modal.tsx:49` | audience | Select |
| `calendar/components/scope-filter-bar.tsx:7` | scope filter | `ScopePicker` |
| `members/components/members-page.tsx:55` | directory filter | `ScopePicker` |
| `admin/components/admin-members-panel.tsx:51` | a member's club role (applies at once today) | Menu + confirm |
| `admin/components/admin-announcements-panel.tsx:21` | audience | Select |
| `announcements/components/announcement-actions.tsx:58` | audience | Select |
| `components/ui/form-dialog.tsx:39` | any select field of a `FormDialog` | Select |

## Appendix B: dialogs and their current look

The audit found five looks (UI-DLG-001), measured at 1280 px:

| Look | Where | Measured |
|---|---|---|
| Legacy `.modal` | create group, group update, add a date, event detail, contact / own profile / complete profile, new meeting, absence form, attendance edit dialogs, member summary, add to archive | 500 px (the panel's own `max-w-[700px]` loses to `.modal`), 38 px padding, Barlow 40 px uppercase title, uppercase labels, glyph close, full-width submit |
| `FormDialog` / `ConfirmDialog` and Tailwind `Dialog`s | every confirm, admin member editor, member access, add member, group settings, announcement editor, recording edit and notation, archive edit, resource edit, preview | 460 to 900 px, 36 px padding, Inter 24 px title, Cancel and Save on the right |
| Resources side panel | resource composer, detail panel | 470 px slide-in, 42 px padding, Barlow 36 px sentence case |
| Attendance thresholds | Change thresholds | Georgia 27 px title |
| Recording studio | studio dialog | 1120 px |

Primary buttons differ between them too: "Add to calendar" is carolina blue, "Save changes" navy, "Save profile" full-width uppercase.
Target: `sm` 460 (confirmations), `md` 560 (forms), `lg` 720 (editors, preview); the side panel and the studio keep their shape but use
the same header, footer and type (N-13).

## Appendix C: how the audit feeds this plan

Done for stages 2, 3 and 5 of the testing plan (15 Dec): every row of `ISSUES.md` is in section 3.1 with the item that fixes it. When
stage 4 runs, an S1 row goes to A-00 and any other row to the component or screen item that owns it. Severity orders work inside a phase;
it does not move work across the split.

The audit's own spec (`tests/browser/specs/ui-audit.spec.mjs`, `E2E_SUITE=ui-audit`) and its detectors become the "audit detectors
clean" check in section 9, and the counts in its inventory are the baseline that Phase 4 measures against.
