## Project rules (restaurant POS)
- Product: single-restaurant POS, tenant-ready for more restaurants later. Stack: React 19 + Next.js 16 App Router + TypeScript + Server Actions + TanStack Query + Astryx (staff UI); Neon (Postgres with RLS, Neon Auth, Data API, Realtime, Object Storage). No custom Node API except the print bridge.
- Money: integer paise (bigint) everywhere. Totals, tax, discounts and round-off are computed ONLY in Postgres functions. The UI shows server numbers and calls the quote RPC for previews. Never duplicate money logic in TypeScript.
- Every business table has restaurant_id (not null, indexed). Every RLS policy goes through current_restaurant_id() and role helpers. No ad hoc policies, none using true.
- Multi-step writes are Postgres functions in one transaction. The client mutates bills, payments, stock, shifts and loyalty only through RPCs, never direct table writes.
- Settled bills are immutable. Void and return are new events with reasons. No hard deletes on financial tables.
- Business day = restaurant timezone. Store timestamptz plus business_date.
- Secrets only in env or secret stores. The browser gets URLs only (NEXT_PUBLIC_NEON_*); it reads data through the Data API with the signed-in user's Neon Auth JWT, so RLS applies. The owner connection (DATABASE_URL), the Neon Auth admin login, the realtime secret and the storage keys stay in server-only modules.
- UI: Astryx components first; run `npx @astryxdesign/cli component <Name>` before using one. Tailwind for layout gaps only. Staff screens must work on a 10-inch tablet and a 1366x768 laptop, be fully keyboard operable, and never show status by colour alone.
- Apply migrations in `db/migrations` with psql on DATABASE_URL_UNPOOLED, then run `pnpm db:types`. No `any`.
- Tests: pgTAP for SQL (tax, bill numbers, stock, RLS) via `pnpm db:test` on a throwaway Neon branch, vitest for UI logic, Playwright for flows against a Neon test branch (`.env.e2e`). Build and tests pass before a task is done.
- _reference/ is for reading only. Never import from it and never copy its money, auth or status code.
- Small commits, one prompt per branch.
- Local development uses the hosted Neon project in `.env` (pooled DATABASE_URL for the app, DATABASE_URL_UNPOOLED for migrations and dumps). Do not use Docker or a local database container, and never reset or truncate the production branch.

<!-- BEGIN:nextjs-agent-rules -->

## This is NOT the Next.js you know

This version has breaking changes — APIs, conventions, and file structure may all differ from your training data. Read the relevant guide in `node_modules/next/dist/docs/` (resolved from this file's directory; in monorepos the `next` package may not be visible from the repo root) before writing any code. Heed deprecation notices.

This block is written and re-added by `next dev` — verify at `node_modules/next/dist/server/lib/generate-agent-files.js`. Removing it from a diff only re-creates the uncommitted change; committing it with your work keeps the tree clean.

<!-- END:nextjs-agent-rules -->

<!-- ASTRYX:START -->
Astryx v0.7.17 · 174 components
CLI: run every command as `pnpm exec astryx <cmd>` (shown below as `astryx ...`).

SETUP (once, in app entry e.g. main.tsx) — without these, components render unstyled:
  import "@astryxdesign/core/reset.css";
  import "@astryxdesign/core/astryx.css";

WORKFLOW — start every page from a template, never from scratch:
1. `astryx build "<idea>"` — names the template to scaffold from and the parts it lacks.
2. `astryx template <name> <path>` — scaffold it; keep its frame, gap and padding; replace the content.
3. `astryx component <Name>` to read props before using one; `astryx template <Block>` prints a block example to read for a part it lacks. Astryx names differ from other libraries: buttons, badges, tokens and tabs take their text in `label` (Text, Heading and Link take children), booleans start with `is` or `has` (`isOpen`, `isDisabled`), and every input takes `value` and `onChange`.
Changing an existing page? Keep it: skip step 2 and add components inside its sections; read a block example when it helps.
Before you deliver a build, run `astryx doctor --built <dir>`; don't deliver it if it fails.

RULES:
- No <div> — components handle all layout and spacing.
- Read `astryx docs layout` before changing a template's frame.
- Dense data = rows (Table, List/Item), not Card-wrapped lists. Badge = counts only.
- Style with component props first, then tokens (var(--color-*|--spacing-*|--radius-*)). No raw hex/px. No StyleX/Tailwind compiler here — don't use xstyle/utility classes directly. Some templates use StyleX and need a compiler plugin; see `astryx docs styling-overview`.
- THEMES: palettes and custom colors go through the theme, never :root overrides; so does a denser or roomier app (`editor set <name> spacing tight`), never gap and padding changes page by page. A change to one kind of part (the sidebar, its selected item, the gaps in a form) is a theme change too, not props on one page: `editor how "<ask>"` names the `set … --on <part>` line. No app yet: `astryx experimental theme preview app <dir>` makes a starter app that shows the theme. To make or change a theme (colors, fonts, corners, spacing, a look from a picture), prefer the experimental theme editor over hand-written theme files: `astryx experimental theme editor new <name> --like neutral`, then `editor set <name> <thing> <value>` or `editor how "<what you want>"`; wire it with `astryx theme add <name>`; after each change look at it with `astryx experimental theme editor show <name> --png` (takes pictures of real components) and open the PNGs it writes; a theme change is not done until you have looked at the pictures. In code, extend an imported theme to customize it; `theme eject <slug>` only forks source. See `astryx docs theme`.
- SELF-CHECK: re-read the file; replace any raw <div>/<span>, imported .css/@apply, or hardcoded #hex/px with the component or a token.

`astryx help` lists every command. Key ones beyond the workflow:
  search "<query>"   find any component / hook / doc / template
  discover <words>   integrations you could add
  docs <topic>       getting-started, principles, tokens, theme … (`astryx docs` lists all)
  docs cli           commands and API reference
  docs authoring     build an integration package, and every field it holds
  upgrade --from <old version> --apply   run after a dependency bump
To remove this block, run `astryx init --remove-agents`, which removes it from the agent files at the project root and in the folder you run it in; from any other file it leaves, delete everything from ASTRYX:START to ASTRYX:END.
<!-- ASTRYX:END -->
