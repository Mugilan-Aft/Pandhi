# Pandhi

PANDHI is a modern restaurant management and POS platform inspired by traditional Tamil dining culture. It simplifies restaurant operations through seamless billing, order management, inventory tracking, and business insights — bringing tradition and technology together.

Stack: Next.js 16 (App Router) · React 19 · TypeScript · Astryx (staff UI) ·
Neon (Postgres with RLS, Neon Auth, Data API, Realtime, Object Storage).
Money is integer paise, computed only in Postgres functions. Project rules are
in [AGENTS.md](AGENTS.md).

## Setup

Requirements: Node 22+, pnpm 10, `psql`, and the [`neon` CLI](https://neon.com/docs/reference/neon-cli)
for database work.

```sh
pnpm install
neon link                 # links this folder to the Neon project
neon env pull             # writes the Neon variables into .env
```

Then add the app's own values to `.env`; [.env.example](.env.example) lists
every name:

- `NEON_AUTH_COOKIE_SECRET` (`openssl rand -base64 32`)
- the `NEXT_PUBLIC_NEON_*` aliases
- `NEON_AUTH_ADMIN_EMAIL` / `NEON_AUTH_ADMIN_PASSWORD`
- `CRON_SECRET`

```sh
pnpm dev                  # http://localhost:3000
```

There is no local database. Development uses the hosted Neon project; never
reset or truncate the `production` branch.

## Database

- Migrations live in `db/migrations`. Apply them with
  `psql "$DATABASE_URL_UNPOOLED" -v ON_ERROR_STOP=1 -f db/migrations/<file>.sql`,
  then regenerate types with `pnpm db:types`.
- `pnpm db:test` runs the pgTAP tests in `db/tests` on a throwaway Neon branch.
- Use the pooled `DATABASE_URL` for the app and the direct `DATABASE_URL_UNPOOLED`
  for migrations, dumps and psql.

## Checks

```sh
pnpm lint && pnpm typecheck && pnpm test   # ESLint + Prettier, tsc, Vitest
pnpm db:test                                # pgTAP on a Neon branch
pnpm test:e2e                               # Playwright; needs .env.e2e
```

End-to-end tests need a seeded Neon test branch; see
[docs/neon-migration.md](docs/neon-migration.md#migrations-and-tests).

## Deploy

Vercel. Environment variable names, the admin login setup and the production
origin steps are in [docs/neon-migration.md](docs/neon-migration.md#environment).

Table QR codes encode `NEXT_PUBLIC_APP_URL` (for example
`https://annamithra.vercel.app`). Set that variable in Vercel with the other
database and auth variables, then deploy. Open a table in Floor & Tables,
download the QR, and scan it on a phone that is not on the same Wi-Fi.
Changing the domain later means downloading and printing the QR codes again;
the generator reads the base URL from that variable and does not hardcode a host.

## Bill printer (Windows till)

The counter till must run the Next.js server on the **same Windows PC** as the
80 mm thermal printer (`pnpm start` or the packaged desktop app). Cloud
hosts cannot reach a local USB/serial printer.

Printing goes `formatReceiptSlip` → `POST /api/print/receipt` → raw ESC/POS
via Win32 `WritePrinter` (datatype `RAW`). It does **not** use
`Out-Printer` or the browser print dialog, so A4/Letter page size in the
Windows driver cannot wrap a 48-character slip into a page-long sheet.

1. Set the 80 mm roll printer as the Windows **default** printer (not PDF,
   XPS, OneNote, or Fax).
2. Prefer a generic / ESC/POS or the maker's thermal driver. If the printer
   only works through a Windows GDI driver, still leave it as default — RAW
   jobs bypass page layout.
3. In **Settings → Printer**, tap **Printer test**, count how many digits of
   the top ruler fit on one physical line, enter that number (typical **48**
   for 80 mm Font A, **32** for 58 mm), and save.
4. Pull the latest build on the till and restart the POS process before
   judging a reprint — an old process still embeds `TAX INVOICE` /
   FreshTrack / KOTs on the customer bill.

## Desktop shell (Windows .exe)

Packaging uses **Tauri 2** with a bundled Next.js standalone server (not
Electron, not a static export). Details: [docs/desktop.md](docs/desktop.md).

Prerequisites to **build** the installer on a developer PC: Rust (stable via
rustup), Node 22+, pnpm 10, and WebView2 Runtime (already on Windows 10/11).
The counter PC only needs WebView2 — not Node or Rust.

```sh
pnpm install
pnpm tauri:dev     # WebView → http://localhost:3000 (pnpm dev)
pnpm tauri:build   # NSIS installer under src-tauri/target/release/bundle/nsis/
```

After install, copy a dotenv file next to the `.exe` (or into
`%APPDATA%\com.annamithra.pos\`) using the same keys as `.env.example`. Do
not paste secrets into frontend source. Stop the old Annamithra POS process
before replacing the installer, and keep a copy of the previous `.exe` until
the new one is proven on the till.

## Seed scripts (dev only)

`scripts/seed-100k-bills.mjs` and `db/seed/*.sql` are **dev/test only**.
Never run them against the production Neon branch the till uses.
