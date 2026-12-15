# UI audit: testing plan

Status: ready to execute. Owner of execution: a separate thread (this plan is the brief). Written 15 Dec 2026 against `dev` at `47e9e24`.

The goal is a complete, evidence-backed list of UI problems in the portal and public site: raw or unstyled native controls (dropdowns
first), uneven spacing and alignment, overlapping or clipped elements, inconsistent components, and responsive breakage. The list feeds
`docs/ui-audit/REFACTOR_PLAN.md`, so every issue must name where it is in the code and which shared component would fix it.

## Ground rules

- Work against the `dev` branch and the **test** Supabase project only (`bldytniesexkwbtyinsi`). Never production, never `main`.
- The deployed dev site is https://bharat-sangeet-test.vercel.app. The cloud container cannot reach `*.vercel.app` (network allowlist),
  so the automated track builds `dev` locally against the test project; the deployed site is checked from the person's own browser (Track B).
- This is an audit. Do not change app code. New files are limited to the audit spec, its helpers and the issue log.
- Log first, judge later: record everything that looks wrong, then set severity in the triage stage.

## Stages at a glance

| Stage | What | Where | Output |
|---|---|---|---|
| 0 | Setup: build `dev`, accounts, fresh baseline | cloud container | a running local build, a fresh screenshot baseline |
| 1 | Code scan: confirm the static findings below and count every raw control | cloud container | `inventory.json` + issues tagged `source: code` |
| 2 | Automated sweep: every screen x role x viewport, with detectors | cloud container, Playwright | screenshots + issues tagged `source: detector` |
| 3 | Interactive walk: dialogs, menus, forms, states, long text, keyboard | cloud container, Playwright | screenshots + issues tagged `source: walk` |
| 4 | Real-browser pass on the deployed dev site | person's computer, built-in browser | screenshots + issues tagged `source: device` |
| 5 | Triage: dedupe, severity, map to shared component | either | final `ISSUES.md` |

Stages 1 and 2 can run in parallel. Stage 4 needs the person's browser and can run whenever it is available.

---

## Stage 0: Setup

1. `git fetch origin dev && git checkout -B <audit branch> origin/dev`, `npm ci`.
2. Test project URL and publishable key: Supabase MCP `get_project_url` and `get_publishable_keys` for `bldytniesexkwbtyinsi`
   (or the env pair `NEXT_PUBLIC_SUPABASE_URL` / `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`). The key is publishable, not secret.
3. Accounts: the harness signs in the synthetic `e2e-*@example.com` accounts (`tests/browser/README.md`, "Roles"). Their passwords live in
   `/tmp/claude-0/e2e/secrets.json`, which a new container does not have, and `scripts/e2e/gen-setup-sql.mjs` skips accounts that already
   exist. If the file is missing: generate a new secrets file, then reset the passwords of the `e2e-%@example.com` rows of `auth.users`
   on the **test** project to match (one `update ... set encrypted_password = crypt(<pw>, gen_salt('bf')) where email = ...` per account).
   Touch no other account. If that is not possible, fall back to Track B for roles and say so in the log.
4. Refresh the baseline before anything else: the committed screenshots in `tests/browser/__screenshots__/` are stale (they still show the
   removed Finances page). `E2E_JOURNEYS=0 E2E_KEEP=1 npm run test:browser:update`, output to `/mnt/project-files/ui-audit/baseline/`.
5. Reuse the harness: `tests/browser/support/test.mjs` (session injection, guard), `fixtures.mjs` (seeded data), `shots.mjs` (masking),
   `screens.mjs` (`expectNoClippedLabels`). Add the audit as `tests/browser/specs/ui-audit.spec.mjs`, selected by `E2E_SUITE=ui-audit`
   the way `timings` is, so it never joins the default run.

## Stage 1: Code scan

Confirm or reject each finding below (they came from reading the code; some are already visible in the old baseline). For each confirmed
one, log an issue with the screenshot that shows it. Then produce `inventory.json` with the raw counts so the refactor can be measured.

### Counts to record (commands are a guide; record file and line for each hit)

| Item | How | Count on 15 Dec |
|---|---|---|
| Native `<select>` | `grep -rn '<select' features components` | 30 in 25 files, no shared Select |
| Raw `<input>` outside `components/ui/input.tsx` | `grep -rn '<input' features` | 46 (incl. 7 checkbox, 2 radio, 5 file, 5 date/datetime, 1 range) |
| Raw `<textarea>` | `grep -rn '<textarea' features` | 7 |
| Raw `<button>` (not `Button` / `IconButton`) | `grep -rn '<button' features` | about 60 in 28 files |
| Legacy `className="primary|secondary"` buttons | grep | 9 (public site, archive modal, contact dialog, calendar, admin announcements) |
| Text-glyph icons (`×`, `→`, `←`, `⌄`, `✓`) | grep | 20 |
| `!important` in CSS | grep per file | 57 (shared 19, recordings 13, late 12) |
| Distinct hex colours in CSS | grep | 169 (about 20 near-identical slate greys, plus warm browns left from the old theme) |
| Distinct `@media` breakpoints | grep | 21 (430 to 1180 px) |
| `font-family` stacks | grep | 3 families in use: Georgia (56 rules), Inter, Barlow Condensed |
| Page header patterns | `PageTitle` vs hand-made `<h1>` | 6 screens use `PageTitle`, 5 hand-make their header |
| Empty-state patterns | class names | 7 (`EmptyState`, `workspace-empty`, `attendance-empty`, `recording-empty-state`, `notation-empty`, `calendar-empty`, `calendar-agenda-empty`) |
| Tab-strip implementations | files | 5 (`attendance-tabs.tsx`, `recordings/tab-list.tsx`, `group-tabs.tsx`, resources `ResourceTabs`, studio mode tabs) |
| Dialog panel classes | `<Dialog className=...>` | 2 looks (`.modal` legacy vs Tailwind panel) and 6 widths (460 to 900 px) |

### Findings to verify (hypotheses)

| Id | What the code says | Where | Expect to see |
|---|---|---|---|
| H1 | A global rule gives every `input`, `select`, `textarea` a border and background with `!important`, so a wrapper that draws its own border gets a second box inside it | `styles/shared.css:105` vs `features/resources/components/resources.module.css:29-34`, `styles/shared.css:28` (`.search input`), `styles/late.css:91-93` (`.scope-picker`) | Double borders on the Resources search and dropdowns (visible in the old baseline), the Attendance and Calendar scope pickers, the Members search |
| H2 | The same rule (44px min-height, 10/12px padding, border) hits checkboxes, radios, range and file inputs; inside `.modal` they are also `display:block; width:100%` | `styles/shared.css:40`, `:105`; only `.attendance-modal .check-label input` is patched (`features/attendance/attendance.css:99`) | Bloated or stretched checkboxes in Group update, Announcement editor (Pin), Admin "Show deactivated", Admin member editor subgroups; radios in Add notation |
| H3 | Native dropdowns and pickers are left to the OS | 30 `select`, 5 `date`/`datetime-local`, 5 `type=file` | OS-default arrows and popups that differ per browser, file inputs showing "No file chosen" |
| H4 | Tailwind v4 utilities live in a cascade layer, the area CSS is unlayered, so area rules beat the primitives' utility classes | `app/globals.css`, `components/ui/*.tsx` | `Input`/`Dialog` sizes and paddings that differ from what their classes say; dialogs with `className="modal"` 500px wide with 38px padding, others 460 to 900px |
| H5 | Two dialog languages: `.modal` (condensed uppercase 40px title, uppercase 12px labels, full-width submit) vs `FormDialog`/`ConfirmDialog` (24px Inter title, sentence-case labels, right-aligned buttons) | `styles/shared.css:36-41`, `styles/late.css` (`.modal h2`), `components/ui/form-dialog.tsx` | Visibly different dialogs side by side (e.g. Calendar "Add a date" vs Attendance "Edit meeting") |
| H6 | Serif (Georgia) still used for menus, stats, empty states and attendance headings next to Barlow Condensed and Inter | 56 rules, mostly `features/attendance/attendance.css`, `features/public/public.css`, `features/shell/shell.css` | Mixed type on one screen (old phone baseline of Attendance shows it) |
| H7 | Toast stack and dialog backdrop share `z-index: 60`; dialogs render in place (no portal) | `components/ui/ui.css:3`, `components/ui/dialog.tsx:166` | A toast under or over a dialog depending on DOM order; a dialog inside a stacking context painted under the fixed sidebar (`z-index:50`, `features/shell/shell.css:66`) |
| H8 | A global `nav { position: fixed; bottom: 0 }` under 900px applies to every `<nav>` | `styles/shared.css:43`; resources patches it (`resources.module.css:143`) | Any `<nav>` without a local fix pinned to the bottom of a phone screen |
| H9 | Fixed-pixel grid columns on list rows | `features/attendance/attendance.css:51,74,136,153`, `features/admin/admin.css:15,32,50,55`, `features/groups/groups.css:52,60`, `features/recordings/recordings.css:14` | Cramped or overflowing rows between 820 and 1180px (sidebar is 238/210px wide there) |
| H10 | Calendar grid has `min-width: 720px` | `features/calendar/calendar.css:31` | Horizontal scroll on phones; check the month controls stay reachable |
| H11 | Negative margins pull text up under titles | `features/groups/groups.css:25`, `features/members/members.css:3`, `features/attendance/attendance.css:95,163` | Text touching or overlapping the title rule or the heading above |
| H12 | Absolutely positioned buttons over row content | `features/calendar/calendar.css:25,62`, `resources.module.css:62` (`.manageButton`), `features/announcements/announcements.css:15` (pin) | Buttons covering long titles; pin label overlapping the card border |
| H13 | Text under the 12px floor | `styles/late.css:92` (`.scope-picker > span` is 8px) | The "VIEW" / "TERM" labels in scope pickers |
| H14 | Sidebar is `height:100vh` with the account menu opening upward | `features/shell/shell.css:66,131` | At short heights (1280x650) the nav list or account menu cut off |
| H15 | Attendance follow-up rows squeeze the "Mark complete" button against wrapped text | `features/attendance/attendance.css` (follow-up block after line 133), `overview-tab.tsx:34` | Old phone baseline shows the buttons crowding the text |
| H16 | Three button looks: `Button`, legacy `.primary/.secondary`, resources module buttons | `components/ui/button.tsx`, `styles/shared.css:12-17`, `resources.module.css:20-22` | Different heights, weights, hover colours between screens |
| H17 | Old warm palette left in places | `#655d56`, `#746b64`, `#817870`, `#80685f`, `#7b7066` in `shared.css`, `shell.css`, `public.css`, `calendar.css`, `ui.css` | Brownish greys next to the slate greys |

## Stage 2: Automated sweep

### Matrix

Roles (accounts in `tests/browser/README.md`): `anon` (visitor), `member`, `manager` (member who manages group A), `executive`, `admin`,
`deactivated`, plus a pending applicant if the setup left one.

Screens, by address (`tests/browser/support/screens.mjs`, `lib/sections.ts`):

| Screen | Address | Roles |
|---|---|---|
| Landing | `/` | anon |
| Sign in / Join | `/?signin=1` (or the Sign in button) | anon |
| Overview (dashboard) | `/` | member, executive, admin |
| My Groups: list, then one group's tabs (People, Dates, Spaces, Requests, Settings) | `/?page=groups` (+ `&group=<id>&tab=...`) | member, manager, executive |
| Calendar: month and agenda | `/?page=calendar` | member, executive |
| Members directory | `/?page=members` | member, executive |
| Attendance: member view; executive Overview, Meetings, Absence forms | `/?page=attendance` (+ `&tab=...`) | member, executive |
| Recordings: list, detail, studio, manage, club archive | `/?page=recordings` | member, executive |
| Resources: list, grid, a folder, archived view | `/?page=documents` (+ `&folder=<id>`) | member, executive |
| Sign-up requests | `/?page=signups` | executive, admin |
| Admin: members, editor, access, announcements, audit | `/?page=admin` | admin |
| Membership screens: pending, deactivated notice | `/` | applicant, deactivated |

Viewports (width x height): 1440x900, 1280x800, 1100x800 and 1099x800 (sidebar width change), 1024x768, 821x1000 and 820x1000 (sidebar
becomes a top bar), 768x1024, 700x900 (tap-target switch), 390x844, 360x740. Add 1280x650 for the short-height check (H14). Rerun the
screens that show a problem at the breakpoints either side of it (1180, 900, 760, 680, 620, 600, 520, 430).

### Detectors (one helper per detector in `tests/browser/support/ui-audit.mjs`)

Each detector returns findings as `{ detector, selector, text, box, detail }`; the spec writes them to
`/mnt/project-files/ui-audit/raw/<role>__<screen>__<viewport>.json` and takes a full-page and a viewport screenshot.

1. **Native controls census.** Every visible `select`, `input[type=date|datetime-local|time|file|checkbox|radio|range]`: selector, label
   text, box. Drives the "raw dropdown" list.
2. **Double border.** A form control with a visible border whose nearest bordered ancestor's border box is within 6px of its own on at
   least three sides (H1).
3. **Overlap.** Pairs of visible elements (buttons, links, inputs, headings, text blocks, badges) whose boxes intersect by more than 2px and
   that are not ancestor and descendant. Report the pair and the overlap area; ignore pairs where one is the dialog backdrop.
4. **Horizontal overflow.** `document.documentElement.scrollWidth > innerWidth`, and every element whose right edge passes the viewport or
   its scroll container (except containers meant to scroll, such as the calendar, which are logged as `info`).
5. **Clipped text.** Extend `expectNoClippedLabels` from buttons to every text element: `scrollWidth > clientWidth + 1` or
   `scrollHeight > clientHeight + 1` without `text-overflow: ellipsis` or a line clamp.
6. **Small text.** Computed `font-size` under 12px on any visible text (H13).
7. **Tap targets.** At widths of 700px and under, interactive elements smaller than 44x44 (text links inside a sentence excepted).
8. **Style census.** Per screen, the distinct computed `font-family`, `font-size`, `color`, `background-color`, `border-color`, and the
   distinct `margin`/`padding`/`gap` values on layout containers. Used for the "uneven spacing" and "inconsistent component" calls, and as
   the before/after metric.
9. **Spacing rhythm.** For each stack of siblings (form fields, cards, list rows, sections), the vertical gaps between them; flag a stack
   whose gaps differ by more than 4px, and any gap that is not on a 4px grid.
10. **Alignment.** Within a row or form, left edges of labels and controls that differ by 1 to 6px (near misses are bugs, big offsets are
    intent).
11. **axe-core** (`axe-core` is already a devDependency) with the `wcag2aa` tags: colour contrast, names, nested interactive.

## Stage 3: Interactive walk (Playwright, scripted, screenshots at 1280x800 and 390x844)

For each item: open it, screenshot, run detectors 2 to 7 inside it, press Tab through it (screenshot the focus ring of each control and
flag one that is invisible or clipped by an `overflow:hidden` parent), then Escape.

- **Dialogs** (all are on `components/ui/dialog.tsx`; list in `docs/UI_PATTERNS.md` section 2): create group, group update, group settings,
  add member, the four group confirms; add/edit date, event detail; contact information, own profile, complete-profile step; new
  meeting, absence form, edit meeting, void meeting, member summary, mark corrections; recording edit, notation, add to archive, archive
  edit, the recording confirms; resource composer, detail panel, edit, visibility/archive/delete confirms, preview (image, PDF, audio);
  admin member editor, deactivate, reactivate, delete account, decline sign-up. Compare their widths, paddings, title styles, label styles
  and button placement side by side (H4, H5).
- **Menus and popovers:** page menu (phone and tablet), account menu (sidebar and top bar), resources "Add resource" composer menu. Check
  position against the viewport edges, overlap with each other, and with the sticky top bar.
- **Every native select opened** (screenshot the open list at 1280 and 390) and every date/file picker focused, for the CTRL list.
- **Toasts:** trigger a success and an error toast with a dialog open and with none (H7); at 390px check they do not cover the primary
  action.
- **States:** for each list screen, the loading skeleton, the empty state, the error block (block the Supabase request with
  `page.route` to force it), a pending button (slow the request), a disabled control. Compare empty states across screens.
- **Long content:** a 120-character title, a long member name, a long email, a group name with no spaces, 40 rows in a list. Use the
  test project's `[e2e]` fixtures or `page.route` responses; never edit real rows.
- **Hover and focus** on buttons, rows, tabs and nav items: record the different hover colours (H16).

## Stage 4: Real-browser pass on the deployed dev site (person's computer)

Purpose: what the cloud build cannot show. Real fonts as served by Vercel, macOS native dropdown and date picker rendering, scroll and
sticky behaviour with a real trackpad, the Google sign-in flow and the signed-in person's own role.

- Open https://bharat-sangeet-test.vercel.app in the built-in browser of the person's computer. Sign in with Google only if the person is
  already signed in or agrees; never type a password.
- Walk the screens of the person's role at the browser's normal width and at about 390px (narrow the pane). Screenshot each, open every
  dropdown and date picker once, open the page and account menus, and one dialog per area.
- Compare against the Stage 2 shots for the same screen. Log only what differs or what Stage 2 could not see.
- If the built-in browser is not available, skip this stage and say so; Stage 2 covers most of it.

## Stage 5: Triage

1. Merge duplicates: one issue per root cause, with every place it shows listed under it (one H1 issue, not 14).
2. Set severity (below). Confirm each S1/S2 with a screenshot a person can read.
3. Fill `fix_with`: the shared component or token that removes it (list in the refactor plan: `Select`, `Field`, `Checkbox`, `Tabs`,
   `Menu`, `Dialog` slots, `PageHeader`, `EmptyState`, `DataRow`, `Badge`, `Toolbar`, spacing/colour/type tokens, cascade fix).
4. Message the refactor-plan thread when the log is final.

## Issue log

File: `/mnt/project-files/ui-audit/ISSUES.md` (a table, one row per issue) and the same rows in `/mnt/project-files/ui-audit/issues.json`.
Screenshots: `/mnt/project-files/ui-audit/shots/<issue id>__<viewport>.jpg` (JPEG, quality 80, crop to the problem plus some context).

| Field | Example |
|---|---|
| `id` | `UI-RES-003` (area code: SHELL, PUB, HOME, GRP, CAL, MEM, ATT, REC, RES, SIGN, ADM, DLG, GLOBAL) |
| `title` | Resources scope dropdown draws a second border inside its frame |
| `category` | `CTRL` raw native control, `SPACE` spacing/alignment, `OVERLAP` overlap/stacking/clipping, `TYPE` typography, `COLOR` colour/contrast, `COMP` inconsistent component, `RESP` responsive/overflow, `STATE` loading/empty/error/pending, `A11Y` focus/targets/names |
| `severity` | `S2` |
| `screen` / `role` / `viewport` / `state` | Resources / executive / 1280x800 / default |
| `evidence` | `shots/UI-RES-003__1280.jpg`, detector output if any |
| `code` | `features/resources/components/resources.module.css:34`, `styles/shared.css:105` |
| `hypothesis` | `H1` (or blank for a new finding) |
| `fix_with` | `Select` component + remove the global `!important` control rule |
| `source` | `code`, `detector`, `walk`, `device` |
| `notes` | Also on Attendance and Calendar scope pickers (see UI-GLOBAL-001) |

Severity:

| | Meaning | Examples |
|---|---|---|
| S1 Blocker | A task cannot be done, or content is hidden or unreadable | A button covered by another element, text with no contrast, a dialog under the sidebar |
| S2 Major | Clearly broken look a member would notice | Double borders, overlapping elements, horizontal scroll on a phone, a raw OS control in a prominent spot |
| S3 Minor | Inconsistency or uneven spacing | Two dialog styles, mixed fonts, a 13px gap next to a 20px gap |
| S4 Polish | Small detail | 1px misalignment, a hover colour off by a shade |

## Done when

- Every screen in the matrix has screenshots at every viewport for every role that can open it, and its detector JSON.
- Every hypothesis H1 to H17 is marked confirmed (with an issue id) or rejected (with the screenshot that shows it is fine).
- `ISSUES.md` is triaged (no duplicates, every row has severity, code location and `fix_with`).
- `inventory.json` holds the counts of Stage 1 so the refactor can be measured against them.
- The test project is cleaned up as `tests/browser/README.md` "Cleaning up" says, and the e2e victim account is reactivated.
