# Bharat Sangeet at UNC Chapel Hill

Bharat Sangeet's shared digital home for the Carnatic music community at the University of North Carolina at Chapel Hill. The application combines a public club presence with private club-wide and subgroup workspaces for members, executives, and administrators.

## UI styling conventions

Tailwind CSS v4 is the default styling layer for new and substantially changed UI. Shared primitives live in `components/ui` and follow the shadcn/ui approach: small, composable, locally owned components whose variants are expressed with Tailwind utilities rather than a large runtime theme.

- Use `components/ui` primitives such as `Button`, `Badge`, and `Dialog` before creating a new control style.
- Use Tailwind utilities for component spacing, responsive grids, typography, states, and overflow behavior.
- Keep `app/globals.css` for product tokens, the existing shell, broad layout rules, and legacy surfaces that have not been migrated yet.
- Every constrained grid child should be allowed to shrink (`min-w-0`, `minmax(0, ...)`); long labels and tags must wrap instead of creating horizontal overflow.
- Keep the Carolina blue, dark navy/ink, ivory, and condensed editorial type system intact while migrating. The current identity is Carolina-led; `--maroon` is a legacy compatibility token and should not be used for new components.

### Migration boundary

The shared primitives are the migration seam. New or substantially changed controls should use `Button`, `Badge`, `Dialog`, `Input`, or `Textarea` and compose Tailwind utilities for layout. The older semantic selectors (`.primary`, `.secondary`, `.modal`, and page-specific shell classes) remain only where replacing them would change an existing surface without a visual review; do not extend those selectors for new UI. When a legacy surface is next touched, migrate its controls first, then remove its unused selectors from `app/globals.css`.

## Living roadmap

Last updated: **November 29, 2026**

This README is the project's source of truth for product direction. Update the checkboxes and decision log whenever a roadmap item is shipped or the club changes direction.

Legend: ✅ shipped · 🚧 in progress · 📌 planned · 💡 future idea

The portal does not handle money. Finances, reimbursements and funding claims were removed on 29 Nov 2026 (see the decision log); the current focus is the club's everyday functionality and test coverage.

## Product model

- **Public site:** Club information and selected concert recordings for anyone.
- **Club workspace:** Announcements, dates, members, recordings and resources shared across Bharat Sangeet.
- **Subgroup workspaces:** A member can belong to several subgroups, each with its own roster, dates, recordings, resources and attendance.
- **Permissions:** A new Google sign-in waits for approval by an executive before it becomes a member. Group managers run their own group; executives run club operations and every subgroup; administrators also manage identities and permissions.

## Current capabilities

- [x] Google sign-in, with new accounts held as pending until an executive approves them (Sign-up requests)
- [x] Member directory with names and contact information; members edit their own profile
- [x] Public club page with a curated concert archive
- [x] Club-wide overview, calendar and announcements, with pinning and club or group visibility
- [x] Subgroup workspaces with open, approval-based or invitation-only enrollment, join requests, waitlists and group managers
- [x] Recordings: an in-browser studio, drafts and publishing, notation files and text notes, and the club concert archive
- [x] Resources library with folders, links, file uploads and previews, executives-only files, archive and restore
- [x] Self-service attendance: meetings with a rotating check-in code, marks and corrections, absence forms with proof, thresholds and per-member summaries
- [x] Administrator tools for role changes, deactivation and reactivation, member removal, announcements and audit history
- [x] Audit trails for administrator actions and for content changes
- [x] Automatic production deployments from `main` and preview deployments from other Git branches

## Roadmap

### 1. Functionality

- [x] Let an executive open a time-limited attendance session with a short check-in code
- [x] Prevent members outside a subgroup from checking into its session
- [x] Close sessions explicitly, let executives mark excused absences and correct exceptional cases
- [x] Flag members after a configurable number of absences
- [x] Make the workspace selector the way to move between the whole club and a member's subgroups
- [x] Add an enrollment-request queue for executives and subgroup managers, with join, pending, waitlisted and invitation-only states
- [x] Add subgroup-level leadership permissions without granting full executive access
- [x] Let administrators edit member details and assign subgroups in one workflow; filter the roster by subgroup
- [x] Hold new sign-ups for executive approval
- [ ] Notify relevant executives about attendance flags while keeping attendance private from other members
- [ ] Close the open items of `docs/KNOWN_GAPS.md`

### 2. Test coverage

- [x] Unit and component tests for every screen against a fake Supabase client (`npm test`)
- [x] SQL suites, a permissions snapshot and two-session concurrency tests on a replay of every migration (`npm run test:db`)
- [x] Contract check of every table, column, RPC and bucket the frontend uses, and drift check of the generated types
- [x] API-level end-to-end suite and a real-browser suite against the test Supabase project
- [ ] Measure line and branch coverage of `lib/` and `features/` and publish the numbers in CI
- [ ] Add tests where that measurement shows untested paths, starting with the attendance and groups screens
- [ ] Run the end-to-end and browser suites on a schedule against the test project

### 3. UI, reliability and accessibility

- [x] Loading, disabled, success and error states on every mutation; confirm destructive actions (`docs/UI_PATTERNS.md`)
- [ ] Replace remaining native-looking controls with accessible components that match the Carolina/classical visual system
- [ ] Improve mobile layouts, keyboard navigation, focus states and screen-reader labels
- [ ] Add friendly empty states and first-use guidance for new members and executives
- [ ] Add monitoring for failed uploads, database errors and failed production deployments (`docs/ops-templates/`)

## Future ideas

- [ ] Email or in-app notifications for announcements, approvals, attendance flags and upcoming dates
- [ ] Calendar subscription or Google Calendar synchronization
- [ ] Concert planning checklists and event-specific workspaces
- [ ] Semester rollover and archived seasons
- [ ] Member participation summaries that respect privacy

## Technical guardrails

- Authorization must be enforced in the database, not only by hiding UI controls.
- All database changes should be captured as versioned migrations in `supabase/migrations/`. A migration that has been applied anywhere is never edited; a change is a new migration (`docs/RELEASE_ORDER.md` says when each one is applied).
- Administrative actions and content changes need an audit trail.
- Private subgroup content must require an active subgroup membership or an appropriate management role.
- Public concert recordings must be explicitly marked public; internal files remain private by default.
- Every asynchronous action needs visible feedback and a recoverable failure state.
- Every change keeps the gates green: tests, types, lint ratchet, import boundaries, knip, the SQL suites and the contract check.

## Decision log

| Date | Decision |
| --- | --- |
| 2026-08-12 | Organize the member experience around club-wide and subgroup workspaces rather than disconnected resource pages. |
| 2026-08-12 | Allow members to belong to multiple subgroups and support open, approval-based, and invitation-only enrollment. |
| 2026-08-12 | Model attendance as real sessions; a canceled rehearsal creates no absence-producing session. |
| 2026-08-12 | Deploy `main` automatically to production and use other branches for Vercel previews. |
| 2026-08-24 | Store external club links separately from uploaded files while presenting both together in the club-wide Resources page. |
| 2026-08-24 | Let executives and administrators correct link titles, descriptions, and destinations after posting without changing authorship metadata. |
| 2026-11-29 | Remove finances, reimbursements and funding claims from the portal. The screens, API module and tests are gone, and `20261129000000_remove_finance.sql` drops the finance tables, functions and storage policies (export the records first: `docs/RUNBOOK.md`, section 12). Focus on functionality and test coverage. |

## Updating this roadmap

When a change is made:

1. Mark completed roadmap items with `[x]`.
2. Add newly discovered work beneath the appropriate phase.
3. Record consequential product or architecture choices in the decision log.
4. Keep roadmap entries focused on user outcomes rather than implementation details.
5. Commit the README update with the related feature whenever possible.

## Local development

Requirements: Node.js `>=22.13.0` and a configured Supabase project.

```bash
npm install
npm run dev
npm run build
npm run report:bundle   # per-route bundle sizes of that build; --compare docs/bundle-baseline.json (docs/BUNDLE_BASELINE.md)
npm test                # pure-logic tests, then the component tests against a fake Supabase client (tests/README.md)
npm run lint:ratchet    # ESLint against lint-baseline.json (counts may only fall) and the import rules below
npm run lint:boundaries # which folder may import which, and no import cycle (scripts/check-boundaries.mjs)
npm run knip            # no unused file, export, type or dependency (knip.jsonc says what is kept on purpose)
npm run test:contract   # every table, column, RPC and bucket the frontend uses exists in the migrated database (docs/CONTRACT_CHECK.md)
npm run test:types-drift # lib/database.types.ts still matches the migrated database
npm run test:db         # replay every migration on a throwaway PostgreSQL 16 and run the SQL suites (supabase/tests/README.md)
```

The suites that need real Supabase Auth and Storage run against the test project, never production: `node scripts/e2e/run.mjs` (`scripts/e2e/README.md`) and `npm run test:browser` (`tests/browser/README.md`). `docs/RUNBOOK.md`, section 7, lists every check and what it proves.

The code is organised as `app/` (routing) over `features/<area>/` (screens, hooks) over `components/ui/` and `lib/` (including `lib/api/`, the only code that calls Supabase). Where things live, the import rules and how to add a screen: `docs/ARCHITECTURE.md`.

Create `.env.local` with:

```text
NEXT_PUBLIC_SUPABASE_URL=
NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY=
NEXT_PUBLIC_SITE_URL=http://localhost:3000
```

Google authentication uses this Supabase callback URL:

```text
https://zykujvpioxkktqppeqpu.supabase.co/auth/v1/callback
```

Production: [bharat-sangeet-club.vercel.app](https://bharat-sangeet-club.vercel.app/)
