# Project notes — Cafe App v2 (POS)

## Fingerprint (2026-11-30)

- Next 16.4.6 + React 19 + TS, pnpm 10.12.1; Astryx 0.7.17 staff UI; hosted Neon (Postgres, Neon Auth, Data API, Realtime, Object Storage) via `.env` since 2026-12-03 (no local containers, per AGENTS.md). See docs/neon-migration.md.
- Working tree holds a large in-progress payment-experience feature (register.tsx +494 lines, uncommitted), printer settings page, and a new migration `20261130170000_pos_payment_experience.sql`.

## Fixed (2026-11-30)

- Hydration warning on /pos: caused by browser extensions (Liner etc. injecting `data-be-installed`/`data-liner-extension-version`/`onreset`) — NOT an app bug. Fix: `suppressHydrationWarning` on `<html>`/`<body>` in `src/app/layout.tsx`.
- register.tsx: restored missing `cashAmountRef` (`useRef<HTMLInputElement>`) declaration; added missing `paymentMethods` import from `@/lib/billing/schema`.
- Hosted DB schema drift (on the previous host): 2 migrations were never pushed. Applied `20261130162000_fix_record_aggregator_event_var.sql` + `20261130170000_pos_payment_experience.sql` via a direct pg connection. `app.get_upi_confirmation_setting` + `restaurants.require_upi_confirmation` now exist; PostgREST cache reloaded. DB now 43/43 migrations.
- Fonts: switched from `next/font/google` to self-hosted `next/font/local` (16 woff2 from @fontsource in `src/app/fonts/`). Machine cannot reach fonts.googleapis.com.

## Payment flow note

- `Take payment` → `takePayment()` → `placeRegister` (new orders) → `settleBill` RPC → on success `loadReceipt` opens the receipt **Dialog** (print / New order). There is NO page navigation by design (HEAD had none either). If the flow appears stuck, the settle RPC returned an error shown in the register area (behind the pay dialog) — check the hosted DB migrations first.

## Known WIP lint debt (pre-existing, deliberately not fixed)

- `react-hooks/set-state-in-effect` errors: register.tsx 531, 749, 776, 889 and admin/printer/printer-settings.tsx:17. Behavioral code from the in-progress feature — fix only with user confirmation.
- 23 warnings (unused vars, `<img>` usage, exhaustive-deps) across staff screens.

## Verification baseline

- `pnpm typecheck` ✅ · `pnpm build` ✅ · `pnpm test` ✅ 155/155 (2026-11-30)

## Dev-server hygiene (2026-11-30 — incident + lesson)

- Root cause of recurring `cashAmountRef is not defined` + "missing import paymentMethods" runtime errors: a `pnpm build` was run **while `next dev` was live**. Next 16 dev+prod share the same `.next` dir → the dev bundle got poisoned (stale modules, source maps pointing at wrong lines — e.g. error "2327/2330" while those lines were an SGST row; stack frames naming `menu-item-card.tsx` for `PrimaryAction`).
- The source was always correct: the `cashAmountRef` declaration + `paymentMethods` import are committed in HEAD (3474b29 and earlier).
- Fix applied: killed the dev tree (npm→next→start-server PIDs), `rm -rf .next`, restart `pnpm dev`.
- RULE for this repo: never run `pnpm build` while the dev server is running. Run it only after stopping dev (or accept that dev must be restarted with a clean `.next`). A "runtime ReferenceError whose stack lines don't match the file" = stale bundle, not a code bug.
