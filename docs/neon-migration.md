# Supabase → Neon migration

Date: 2026-12-03. Branch: `feat/neon-migration`.

The app moved from Supabase (Postgres, Auth, PostgREST, Realtime, Storage) to
Neon (Postgres, Neon Auth, Data API, Realtime, Object Storage). Business logic,
prices, tax, flows and screens are unchanged. This is the only file in the repo
that names Supabase; it is the record of the move and the way back.

## What moved where

| Supabase                                     | Neon                                                                   | Code                                                                                         |
| -------------------------------------------- | ---------------------------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| Postgres                                     | Neon Postgres (project `cold-salad-96154985`, branch `production`)     | `src/lib/db/pool.ts` (server-only owner pool)                                                |
| Supabase Auth (email + password)             | Neon Auth (Managed Better Auth), sign-up disabled                      | `src/lib/auth/*`, `src/app/api/auth/[...path]/route.ts`, `src/proxy.ts`                      |
| PostgREST + anon/publishable key             | Data API with the user's Neon Auth JWT (anonymous JWT when signed out) | `src/lib/db/server.ts`, `src/lib/db/client.ts`                                               |
| `service_role` key (server admin client)     | Owner connection on the pooled `DATABASE_URL`                          | `src/lib/db/admin.ts` (`adminRpc`), `src/lib/db/pool.ts`                                     |
| `auth.admin.*` (create user, reset password) | Neon Auth admin endpoints, called as a server-only admin login         | `src/lib/auth/admin.ts`                                                                      |
| Realtime (`supabase_realtime` publication)   | Neon Realtime on `public.live_ticks`, bumped by triggers               | `db/migrations/20261203100000_live_ticks.sql`, `src/lib/live/*`, `src/app/api/live/route.ts` |
| Storage buckets                              | Object Storage buckets (S3 API)                                        | `src/lib/storage/objects.ts`, `neon.ts`                                                      |
| `pg_cron` job `expire-stale-reservations`    | Vercel Cron → `/api/cron/reservations`                                 | `src/app/api/cron/reservations/route.ts`, `vercel.json`                                      |
| `supabase gen types`                         | `pnpm db:types`                                                        | `scripts/gen-db-types.mjs`                                                                   |
| `supabase test db` (local container)         | `pnpm db:test` on a throwaway Neon branch                              | `scripts/db-test.mjs`                                                                        |
| `supabase/` folder                           | `db/` (migrations, seed, tests)                                        |                                                                                              |

## Audit findings (before the move)

- **Auth schema.** `staff.user_id` and other user columns referenced `auth.users`.
  On restore they reference `neon_auth."user"`. Four functions read emails and
  the last sign-in from `auth.users`; `20261203090000_neon_auth_users.sql`
  repoints them.
- **`auth.uid()` in RLS.** Every policy goes through `app.current_restaurant_id()`
  and the role helpers, which call `auth.uid()`. On Neon, `auth.uid()` comes from
  `pg_session_jwt` and reads the Data API's verified JWT. One policy
  (`notifications.tenant_read`) also calls `auth.uid()` directly. It was tested:
  a signed-in user sees their own notifications. No policy is left broken.
- **Roles.** `anon` became `anonymous` (the Data API's signed-out role). Grants to
  `service_role`, `postgres` and `supabase_admin` were dropped. Server code that
  needed `service_role` now uses the owner connection, server-side only.
- **Unprotected tables.** RLS is on for 78 of the 79 tables in `public` and `app`.
  The exception is `public.live_ticks`, a counter table that holds no business
  data. Neon Realtime does not accept RLS tables. Every privilege on it is
  revoked from `public`, `authenticated` and `anonymous`. Browsers read it only
  through a query the server seals for the caller's own restaurant.
- **Extensions.** Supabase had `pg_cron`, `pg_stat_statements`, `pgcrypto`,
  `plpgsql`, `supabase_vault` and `uuid-ossp`. Neon keeps the ones the schema
  uses, `pgcrypto` (PIN hashes), `uuid-ossp` and `plpgsql`, and adds
  `pg_session_jwt` for `auth.uid()`. `supabase_vault` held nothing the app used.
  `pg_stat_statements` is monitoring only. `pg_cron` is covered below. The
  Supabase schemas `auth`, `storage`, `realtime` and `supabase_*` were not
  carried over.
- **Realtime.** The publication was added in five migrations. Those statements
  are gone; eight deferred triggers bump `live_ticks` per restaurant and topic
  (`floor`, `kitchen`, `service`, `notices`).
- **pg_cron.** On Neon, `pg_cron` runs only in the `postgres` database, and the
  app's role cannot create objects there. The one job (expire reservations
  every minute) moved to Vercel Cron. The function is unchanged and also still
  runs on every reservation change.
- **Edge Functions.** None existed.
- **Storage.** Buckets `menu` (public read), `wastage` and `expense-attachments`
  (private). One menu photo existed; it was copied and is served from Neon.
- **Generated types.** These were hand-edited while type generation needed
  Docker. `bill_lines.pre_tax_paise` was typed as not null but declared
  nullable. `20261203110000_bill_lines_pre_tax_not_null.sql` declares it
  NOT NULL. It is a generated column of three NOT NULL columns, so no data
  changed.

## Data

- Full `pg_dump` (custom format) of Supabase, taken before any change:
  `C:\Projectx\Cafe App\backups\supabase-full-20261202-2307.dump`. A
  restore was verified. It stays outside the repo; do not delete it.
- The schema was restored from the dump (not written by hand), with only the
  role and auth changes above, then the data. User ids were kept, so
  `staff.user_id` links to the recreated logins.
- Row counts were compared table by table after the restore: **78 tables,
  901 rows, 0 mismatches.** The Supabase counts are in
  `backups\supabase-rowcounts-20261202-2307.json`.
- Changes on Neon since the restore, none of them by the migration itself:
  - one test checkout (`HC/2026-27/000054`, ₹230 + ₹4.50 CGST + ₹4.50 SGST =
    ₹239.00)
  - realtime tests that touched `updated_at` on one row each of
    `dining_tables`, `kots`, `service_requests` and `notifications`
  - an owner's Settings save on the second tenant (`2222…`) and a sale there
    (`TC/2026-27/000002`) on 2026-12-02 at about 19:55 UTC, made from the app
    on port 3000

## Logins

Neon Auth cannot import Supabase password hashes, and no shared password was
set. Each of the 8 accounts was recreated in Neon Auth with the **same email and
user id** and its own random 24-character password. Those passwords are stored only
in `C:\Projectx\Cafe App\backups\neon-login-passwords.local.json`, outside the
repo. All 8 are fixture accounts on `@example.test`:

| Account              | Staff role           | Action needed                               |
| -------------------- | -------------------- | ------------------------------------------- |
| owner.harbour        | owner                | Owner sets a new password (see below)       |
| manager.harbour      | manager              | Owner resets it from Admin → Staff          |
| cashier.harbour      | cashier              | Owner resets it from Admin → Staff          |
| kitchen.harbour      | kitchen              | Owner resets it from Admin → Staff          |
| owner.test-counter   | owner (2nd tenant)   | Owner resets it, or removes the test tenant |
| cashier.test-counter | cashier (2nd tenant) | As above                                    |
| kitchen.test-counter | kitchen (2nd tenant) | As above                                    |
| spare                | none                 | No staff row; delete it if unused           |

Real staff should get real email addresses: add them in Admin → Staff (which
creates the Neon Auth login with a temporary password), then deactivate the
fixture accounts.

### The admin login (needed for Add staff and Reset password)

Neon Auth's user admin endpoints require a session with the Better Auth
`admin` role. The app signs in as a dedicated admin account, on the server
only. The owner sets it up once:

1. `neon neon-auth user create --email <admin email> --name "POS admin"`, with
   a long random password.
2. `neon neon-auth user set-role <user id> --roles admin`
3. Put the same email and password in `NEON_AUTH_ADMIN_EMAIL` and
   `NEON_AUTH_ADMIN_PASSWORD` (`.env` and Vercel). Use a dedicated account,
   not a staff login.

Until this is done, signing in, POS, reports and everything else work. Only
Add staff and Reset password fail, with a message that
names the two keys. Deleting a person still takes their access away, but leaves
their login, so the email cannot be used again. The till reads its own `.env`,
so it needs the two keys too, if staff are managed there.

### When adding or deleting a person fails

The screen says which of these it was: the email already has a login, the
password was refused, the admin login is missing or refused, or the sign-in
service could not be reached. Anything else shows a reference. The server log
(`next-server.log` on the till) has a line with `"scope":"auth-admin"`, the same
reference and the full cause. It never holds a password, email or cookie.

An email that already has a login is never attached to this restaurant: it may
belong to another one.

### Deleting a person

`app.delete_staff_member` (owner only) decides:

| The person                                          | What happens                                                                                                                                          |
| --------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------- |
| Is named by any record (bill, shift, attendance, …) | **Archived.** Inactive, `archived_at` set, PIN cleared, hidden from Team. The row stays. Login banned, signed out and renamed, which frees the email. |
| Is named by none                                    | **Deleted.** The staff row and the login are removed.                                                                                                 |

Nobody can delete themselves or the last active owner. Both outcomes are in the
Audit log. If the login cannot be closed, the screen warns, and the log has an
`"event":"orphan"` line with the user id. Remove that login in the Neon console
(Auth > Users), or ban and rename it if the person was archived.

Checked on a Neon test branch: `ban-user`, `revoke-user-sessions`,
`update-user` and `remove-user` all exist, a banned login gets `BANNED_USER`,
and a renamed login frees its email.

## Environment

Vercel needs these names (values from `neon env pull` / `.env`):

| Name                            | Notes                                                          |
| ------------------------------- | -------------------------------------------------------------- |
| `DATABASE_URL`                  | **Pooled** string (host has `-pooler`). The app's only DB URL. |
| `NEON_AUTH_BASE_URL`            |                                                                |
| `NEON_AUTH_COOKIE_SECRET`       | 32+ random characters, app-owned                               |
| `NEON_AUTH_ADMIN_EMAIL`         | See "The admin login"                                          |
| `NEON_AUTH_ADMIN_PASSWORD`      | See "The admin login"                                          |
| `NEON_REALTIME_SECRET`          |                                                                |
| `NEXT_PUBLIC_NEON_DATA_API_URL` | Same value as `NEON_DATA_API_URL`                              |
| `NEXT_PUBLIC_NEON_REALTIME_URL` | Same value as `NEON_REALTIME_URL`                              |
| `NEXT_PUBLIC_NEON_STORAGE_URL`  | Same value as `AWS_ENDPOINT_URL_S3`                            |
| `AWS_ACCESS_KEY_ID`             | Object Storage                                                 |
| `AWS_SECRET_ACCESS_KEY`         | Object Storage                                                 |
| `AWS_ENDPOINT_URL_S3`           | Object Storage                                                 |
| `AWS_REGION`                    | Object Storage                                                 |
| `CRON_SECRET`                   | 16+ characters; Vercel Cron sends it to `/api/cron/*`          |

`DATABASE_URL_UNPOOLED` (the direct connection) is for migrations, `pg_dump`,
`psql` and `pnpm db:types` / `pnpm db:test` only; it does not go to Vercel.
Optional integrations keep their names (`RAZORPAY_*`, `WHATSAPP_*`,
`BILL_LINK_*`, `AGGREGATOR_WEBHOOK_SECRET`). Remove every old
`NEXT_PUBLIC_SUPABASE_*` / `SUPABASE_*` variable from Vercel when Neon is live.

Before going live on a real domain:

- Add the production origin to Neon Auth:
  `neon neon-auth domain add https://<your domain>`.
- Allow the same origin for Realtime in the Neon console.
- Vercel Cron: the reservation job runs every minute (`* * * * *`). Vercel's
  Hobby plan only allows daily crons, so this needs Pro. A job every minute
  also keeps the Neon compute awake (no scale-to-zero). Alternative: ask Neon
  support, or use the project settings, to set `cron.database_name = neondb`,
  then schedule `app.expire_stale_reservations()` with `pg_cron` and drop the
  Vercel entry.

## Migrations and tests

- Apply a migration: `psql "$DATABASE_URL_UNPOOLED" -v ON_ERROR_STOP=1 -f db/migrations/<file>.sql`,
  then `pnpm db:types`.
- `pnpm db:test` creates a child branch of `production` (expiring in two
  hours), empties it, loads `db/seed`, runs every `db/tests/*.sql` file with
  pgTAP and deletes the branch. It needs the `neon` CLI signed in and `psql`.
  Last run: 15 files, 685 assertions, all passing.
- **End-to-end tests** change data, so they run only against a Neon test
  branch described in `.env.e2e` (git-ignored). Specs skip without it, and the
  run refuses to start if `.env.e2e` points at the same database as `.env`. To
  set one up:
  1. `neon branches create --name e2e`, then empty it and load `db/seed` (as
     `scripts/db-test.mjs` does).
  2. Enable Neon Auth and the Data API on that branch, and create the
     `@example.test` logins with one random password for the branch
     (`scripts/create-staff-logins.mjs`, with sign-up briefly enabled on that
     branch only).
  3. Write the branch's `DATABASE_URL`, `NEON_AUTH_BASE_URL`,
     `NEXT_PUBLIC_NEON_DATA_API_URL`, the other app variables and
     `E2E_STAFF_PASSWORD` into `.env.e2e`.
  4. `node e2e/with-test-env.mjs pnpm build`, then `pnpm test:e2e`.

  In CI, store `.env.e2e` in the `E2E_ENV` secret. pgTAP needs the
  `NEON_API_KEY` secret and the `NEON_PROJECT_ID` variable.

## Left on Supabase (kept as rollback)

The Supabase project and its data were not changed. Kept:

- The database (all tables and rows as of the dump), including the
  `expire-stale-reservations` pg_cron job, which still runs there.
- Auth users and their password hashes.
- The Storage buckets and the menu photo.
- The old keys and URLs, in `C:\Projectx\Cafe App\backups\env-before-neon.bak`
  (outside the repo), and the old CLI state in `backups\supabase-cli-state\`.

Delete the Supabase project only after Neon is confirmed live. Rotate its keys
if the project is kept longer.

## Rollback

1. Check out `fix/ui-audit-annamithra` at `b04e9b9` (the last Supabase
   version; `feat/neon-migration` starts from it), or revert the merge of
   `feat/neon-migration`.
2. Restore the Supabase variables from `backups\env-before-neon.bak` in `.env`
   and in Vercel; remove the Neon ones.
3. Redeploy. Staff sign in with their old Supabase passwords.
4. Any bills taken on Neon in the meantime have to be re-entered on Supabase or
   copied across. The Neon branch keeps them; take a dump with
   `pg_dump "$DATABASE_URL_UNPOOLED"` first.
