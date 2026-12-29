# Sign-in sessions

Why cashiers were being signed out, what changed, and what to check in Neon.

## What was signing people out

There is no idle timer in the app. Staff were sent to `/login?reason=expired`
by network blips, not by expired sessions:

1. **Neon Auth's middleware.** With a session cookie present it calls Neon
   Auth's `get-session` whenever its signed cookie cache (5 minutes) is due.
   If that call fails (timeout, DNS, connection reset, 5xx) it treats the
   browser as signed out and redirects to the sign-in page.
2. **`requireStaff`.** The staff row was read through the Data API, which needs
   a fresh Data API token. When the token fetch failed, the read ran as the
   anonymous role, found no row, and the cashier was redirected as
   "inactive".
3. **`getSessionUser`.** Any error from `getSession()` counted as expired.

## What changed

- `src/lib/auth/resilience.ts` tells a transient failure (network codes,
  timeouts, 408, 429, 5xx) from a real sign-out (no session, 401, 403).
- **Proxy.** When Neon Auth redirects a browser that has a session cookie, the
  proxy asks Neon Auth directly (`probeSession`). Only "no session" or 401/403
  redirects to `/login?reason=expired`. If Neon Auth answers that the session
  is fine, or cannot be reached, the request goes through. When unreachable,
  it is marked `x-auth-degraded`.
- **Pages.** `getSessionUser` falls back to Neon Auth's signed session cache
  (signed with `NEON_AUTH_COOKIE_SECRET`) when Neon Auth cannot be reached. It
  accepts the cache for as long as the session itself lasts (7 days), and never past the
  session's own expiry. In practice the browser deletes that cookie after 5
  minutes, so this covers only short outages. The desktop till has its own
  record for longer ones: see [desktop-offline.md](desktop-offline.md). The staff row is read over the server's database
  connection, keyed by the verified user id.
- **Reconnecting.** A degraded page shows "Reconnecting... You are still
  signed in." If nothing can be verified at all, the staff error page says the
  same and retries every 5 seconds, six times, instead of signing out.
- **Logging.** Every auth decision is logged as JSON with its cause, for
  example `{"scope":"auth","event":"redirect","reason":"session_expired","cause":"session_not_found"}`
  or `{"event":"kept","reason":"auth_unreachable","cause":"NETWORK_TIMEOUT"}`.
  To count logouts by cause:
  `grep '"scope":"auth"' <log> | grep -o '"cause":"[^"]*"' | sort | uniq -c`.
- **Fewer session checks.** The proxy no longer runs for link prefetches
  (`next-router-prefetch`, `purpose: prefetch`), `/api/health`, the service
  worker, the manifest or static files.
- **Tabs.** A tab tells the others on the same computer when a different user
  signs in or someone signs out (`BroadcastChannel`
  `auth-changed`). They reload and pick up the new session instead of
  refreshing the old one.

## Changing the cashier

Everybody signs in with an email and a password. There is no PIN. To change the cashier, sign out and let the next person sign in. The sign-in page remembers the last email on that computer (only the email), so the next person often types only a password.

Orders that are not billed yet stay on the computer for the cashier who made them, and are there after that person's next sign-in. The next cashier does not see them, and sign-out says so first. Bills that are saved and not paid are under **Unpaid bills** for everybody.

## Owner screens ask for the password again

A till stays signed in, so an owner's account can be left open at the counter. The owner-only screens, **Team** and **Restaurant settings**, therefore ask for the owner's own password when they have not been used for **15 minutes**. Billing and every other screen never ask.

- Signing in opens them, without typing the password a second time.
- Using them keeps them open (at most one renewal a minute). A screen left open closes by itself. What was typed and not saved on it is lost.
- The proof is a signed, HTTP-only cookie for that user that ends after 15 minutes (`src/lib/auth/owner-seal.ts`). The pages and every action on them check it on the server, not only in the browser.
- Neon Auth checks the password (`/verify-password`, `src/lib/auth/own-password.ts`). This neither replaces nor ends the session, also when the password is wrong. After 5 wrong ones in 10 minutes it has to wait (`app.password_check`). The password is never logged or stored.
- **Password forgotten:** another owner resets it on the Team screen.

This protects a till that is left alone for a while. It is not a wall against somebody who can read the computer's files or use developer tools in a signed-in browser.

## How long a sign-in lasts, and can it be longer?

7 days from the last use. Neon Auth does not offer a setting for it: the `neon` CLI has none, and the value comes from Better Auth's default. On the till it is renewed with each opened page, so a till that is used once a week never signs out ([desktop-offline.md](desktop-offline.md)).

## Refresh collisions

Neon Auth (Better Auth) does not rotate the session token when it renews a
session. Two tabs, the proxy and the browser's Data API token fetch
(`/api/auth/token`) can renew at the same time without invalidating each
other. There is no refresh-token reuse to collide on, unlike Supabase.

## Settings to check

Neon Auth runs on Better Auth defaults; the `neon` CLI does not expose session
settings. What the database shows today (`neon_auth.session`):

| Setting                       | Value                  | Note                                            |
| ----------------------------- | ---------------------- | ----------------------------------------------- |
| Session length                | 7 days                 | Renewed while the cashier keeps using the app   |
| Inactivity timeout            | none beyond the 7 days | The app has no idle timer                       |
| Sessions per user             | many                   | A cashier can be signed in on several computers |
| Cookie cache (`session_data`) | 5 minutes              | Signed with `NEON_AUTH_COOKIE_SECRET`           |
| Data API JWT                  | about 15 minutes       | Fetched by the proxy and the browser as needed  |

Keep `NEON_AUTH_COOKIE_SECRET` the same on every Vercel instance. Changing it
makes every cached session unreadable, which forces one extra `get-session`
call per browser; it does not sign anyone out.
