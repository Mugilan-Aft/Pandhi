# Annamithra POS desktop (Tauri 2)

## Audit (stack found in this repo)

| Area           | Finding                                                                                                                              |
| -------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| Web framework  | Next.js **16.4.6** App Router + React 19 + TypeScript + Astryx                                                                       |
| Build          | `pnpm build` → `.next/` (not a static `out/` or Vite `dist/`)                                                                        |
| Server surface | Many `"use server"` modules under `src/lib/*/actions.ts` (auth, POS, billing, kitchen, floor, menu, inventory, reports, …)           |
| API routes     | `/api/auth/[...path]`, `/api/print/receipt`, `/api/live`, `/api/health`, `/api/cron/*`, `/api/webhooks/*`                            |
| Data / auth    | Neon Postgres + Neon Auth + Data API + Realtime + Object Storage (same as web). Secrets stay server-side.                            |
| Printing today | Slip → `POST /api/print/receipt` → Win32 `WritePrinter` RAW ESC/POS (`src/lib/pos/silent-print.ts`). Not `Out-Printer`. No Electron. |
| Live QR orders | Kitchen / Tables / Requests use Neon Realtime plus short polls; arrival KOT printer dedupes via `kots.printed_at`.                   |
| QR menu site   | `qr-menu-web/` — **not** packaged in this shell.                                                                                     |

Static export (`output: 'export'`) would drop server actions and API routes, so it is **not** used.

## Frontend strategy

**Next.js `output: 'standalone'` + bundled Node sidecar inside Tauri 2.**

Why: rewriting every server action into Tauri commands would change business logic and auth. The WebView loads `http://127.0.0.1:47613/` against the bundled Next server. The port stays the same between launches because open carts live in `localStorage`, which belongs to one origin (see [The local port](#the-local-port)).

Trade-off: larger installer (Node runtime + standalone tree) and a short local loopback server while the till is open.

- **Dev** (`pnpm tauri:dev`): WebView opens `http://localhost:3000` while `pnpm dev` runs. No sidecar.
- **Release** (`pnpm tauri:build`): `DESKTOP_BUILD=1` builds standalone, stages it under `src-tauri/resources/server` (including `assets/fonts` for Tamil rasters), downloads a pinned Node binary to `src-tauri/binaries/`, NSIS packages the shell.
- **Staging** (`scripts/desktop/stage-standalone.mjs`): pnpm's standalone tree is symlinks into `node_modules/.pnpm`, and NSIS copies symlinks as plain folders, which cut packages off from their dependencies (`Cannot find module 'pg-types'`). Staging writes an npm-style hoisted `node_modules` with no symlinks, nesting a copy only where a package needs another version, and fails the build if any symlink or unresolved dependency is left.
- **Service worker** (`scripts/desktop/build-sw.mjs`): `/serwist/[path]` bundles `src/sw.ts` with esbuild on first request, and the install has neither. The script runs that route once at package time and writes `public/serwist/sw.js` (+ map), which Next serves ahead of the route; the desktop build adds the `Service-Worker-Allowed: /` header the route used to set.
- **Installer** (`src-tauri/windows/hooks.nsh`): clears `resources\server` before copying. Builds up to 0.2.1 replaced `node_modules` entries with junctions at first launch, and copying over those dead links lost `next`.
  - **What the hook touches**, all inside the install folder: it closes a still-running `node.exe` of this install (Windows Restart Manager, this path only), moves the server logs that builds up to 0.5.2 kept in `resources\server` to `logs\legacy-next-server*.log` (never overwriting), then runs `RMDir /r "$INSTDIR\resources\server"`. It never touches `%APPDATA%\com.annamithra.pos` (the saved `.env`, `printer.json`, `dns-last-good.json`), the WebView2 profile, the `.env` next to the `.exe`, `desktop-error.log` or `logs\`. The full audit is in [desktop-updates.md](desktop-updates.md#data-safety).
  - **Tauri's own template** (checked in the generated `installer.nsi`, 0.3.0) does not touch `%APPDATA%` on install or update either. The **uninstaller** has an optional, unticked "Delete the application data" box, and the `/DELETEAPPDATA` switch does the same. Either removes `%APPDATA%\com.annamithra.pos` and `%LOCALAPPDATA%\com.annamithra.pos` (WebView data, including open carts). That code never runs during an update. Leave the box unticked unless the PC is leaving service.
- **WebView2** (`bundle.windows.webviewInstallMode`: `offlineInstaller`): the installer carries the full WebView2 runtime installer and runs it silently when the PC has no runtime. A new till therefore installs without internet, and without depending on Edge's runtime being present.

  Measured on the 0.3.0 build:

  | `webviewInstallMode`            | `Annamithra POS_0.3.0_x64-setup.exe` |
  | ------------------------------- | ------------------------------------ |
  | `downloadBootstrapper` (before) | 37,537,374 B (35.80 MiB)             |
  | `offlineInstaller` (now)        | 336,091,881 B (320.52 MiB)           |
  | Increase                        | +298,554,507 B (+284.72 MiB, ~9×)    |

  Almost all of the increase is Microsoft's `MicrosoftEdgeWebView2RuntimeInstallerX64.exe` (294,666,976 B), which does not compress further. On a PC that already has the runtime, the embedded installer is not run.

  If the size ever matters more than offline installs, `embedBootstrapper` adds only about 1.8 MB, but it needs internet on the first install.

## The local port

The till always serves on `http://127.0.0.1:47613`. This matters for two things:

- **Open carts.** They are kept in the WebView's `localStorage`, which belongs to one origin, and the port is part of the origin. On another port the till starts with no open orders (the old ones are still stored under the old port).
- **The service worker**, which is also registered per origin.

The port does **not** matter for sign-in:

- Cookies ignore the port.
- Neon Auth checks the request's `Origin`. The `/api/auth` proxy forwards the WebView's origin (`http://127.0.0.1:<port>`).
- Tested against this project's Neon Auth (December 2026): `127.0.0.1` and `localhost` were accepted on 47613, 47614 and 51234; a foreign origin got `403 INVALID_ORIGIN`. So the till relies on Neon Auth's allowance for localhost origins, which covers any port. If that allowance is ever turned off in Neon Auth, add `http://127.0.0.1:47613` as a trusted origin.

So the shell never switches ports by itself:

- **Port 47613 is busy:** it stops with a message. When the program holding the port answers like the till, the message says Annamithra POS is already open (or still closing). Otherwise it names "another program".
- **Another program must keep 47613:** set `POS_PORT=<free port, 1024–65535>` in the settings file. It is used on every launch, so carts stay put from then on. Orders left open under 47613 stay with 47613.

## Env for the .exe

The built app does **not** embed `DATABASE_URL` or auth secrets in the frontend bundle or the installer. Each till keeps its own settings file. The shell checks, in order:

- `<install-dir>/.env` (default install folder: `%LOCALAPPDATA%\Annamithra POS`)
- `<install-dir>/annamithra-pos.env`
- `%APPDATA%\com.annamithra.pos\.env`
- `%APPDATA%\com.annamithra.pos\annamithra-pos.env`

The first file that passes the check below is used. A file that fails is skipped and named in `desktop-error.log`, so an old broken file next to the `.exe` does not block a good one in `%APPDATA%`.

### First run

When no usable file exists, the app does not exit. It opens the **Set up Annamithra POS** screen (`desktop/ui/setup.html`): paste the `.env` contents or press **Choose .env file**, then **Save and start**. The shell checks the text, writes it to `%APPDATA%\com.annamithra.pos\.env`, starts the local server and opens the till. If a file was found but failed the check, the screen lists its path and the problem keys. The installer never touches `%APPDATA%`, so updates keep the saved settings.

### The check

The required keys are the ones the server refuses to boot without: `serverEnvSchema` in `src/lib/env.server.ts`, parsed by `src/instrumentation.ts`. The Rust copy lives in `src-tauri/src/env_config.rs` (`REQUIRED_KEYS`), and `src/lib/env.server.test.ts` fails if the two lists drift. The check rejects:

- a required key that is missing, empty, or an alias whose target is not set (`NEXT_PUBLIC_NEON_DATA_API_URL=$NEON_DATA_API_URL` without `NEON_DATA_API_URL`)
- any value still holding the `.env.example` placeholder `replace_me`
- `NEON_AUTH_COOKIE_SECRET` shorter than 32 characters
- a URL key (`NEON_AUTH_BASE_URL`, `AWS_ENDPOINT_URL_S3`, `NEXT_PUBLIC_NEON_*_URL`) that does not start with `https://`, `http://`, `wss://` or `ws://`

Optional keys (`NEON_AUTH_ADMIN_EMAIL` / `NEON_AUTH_ADMIN_PASSWORD` for adding people and resetting passwords, Razorpay, WhatsApp, `CRON_SECRET`, …) are not required, but a placeholder in any of them is still rejected. Messages on screen and in `desktop-error.log` name **keys only, never values**.

### File format

Same names as [.env.example](../.env.example). The shell's parser accepts:

- UTF-8 with or without BOM, and UTF-16 with BOM (Notepad "Unicode"); CRLF or LF line ends
- `export KEY=value`
- `"double"` or `'single'` quoted values; anything after the closing quote is ignored
- an inline comment after an unquoted value when `#` follows whitespace (`KEY=value # note`); `abc#def` keeps its `#`
- one-level aliases: a value that is exactly `$OTHER` or `${OTHER}` takes `OTHER`'s value, so `NEXT_PUBLIC_NEON_DATA_API_URL=$NEON_DATA_API_URL` works. Single-quoted values are not expanded.

You can also pre-expand with:

```sh
node scripts/desktop/expand-env.mjs .env path/to/annamithra-pos.env
```

Set `NEXT_PUBLIC_*` in the environment **before** `pnpm tauri:build` when they must be baked into the client bundle.

### Errors

If the local server stops while starting or does not answer within 90 seconds, the app shows a message with the settings path and the last lines of `logs\next-server.log` (in the install folder; `resources\server\next-server.log` up to 0.5.2), writes the same text to `desktop-error.log` next to the `.exe`, and exits. After a save from the setup screen, the same error appears on that screen instead, and Save can be tried again. The server log starts fresh on each launch. The local server starts on a background thread, so the window stays responsive on "Starting the counter…".

### Permissions

`src-tauri/capabilities/default.json` grants the `main` window's **bundled local pages only** two commands: `desktop_status` and `save_env` (permissions generated per command in `src-tauri/build.rs`). There is no `core:default` and no shell permission: the Node sidecar is spawned from Rust, which the ACL does not gate. The till itself loads from `http://127.0.0.1:<port>`. `src-tauri/capabilities/updates.json` gives that origin exactly two commands, `update_status` and `update_install` ([desktop-updates.md](desktop-updates.md)), and nothing else.

## Network: DNS fallback and self-test

Some till networks cannot resolve `*.neon.tech`, or block UDP port 53, so the local server cannot reach Neon and staff see "Reconnecting... You are still signed in." The desktop server handles this in `src/lib/dns-fallback.ts`:

- **On by default.** When the settings file does not set `DNS_FALLBACK_SERVERS` (or sets it blank), the shell passes `1.1.1.1,8.8.8.8,9.9.9.9`. `DNS_FALLBACK_SERVERS=off` turns the fallback off; any other list replaces the default. The web app is unchanged: Vercel does not set it.
- **Tier 1, UDP.** A lookup the PC's own DNS fails (or has not answered in 1.5 s) is retried through those resolvers on UDP 53, 1.5 s each, single try.
- **Tier 2, DNS-over-HTTPS.** If they fail too, the server asks `https://1.1.1.1/dns-query?name=<host>&type=A` (`accept: application/dns-json`), then `https://8.8.8.8/resolve?…`. Both URLs are IP literals, so DoH needs no DNS and cannot loop back into the lookup; their certificates are issued for the IPs, so TLS is still verified. Both were checked to answer JSON on port 443 (Quad9 serves JSON only on 5053, so it is not a DoH endpoint here). Once DoH has answered, later fallback lookups ask it first. The log says `[dns] fallback lookups now go to DNS-over-HTTPS first`.
- **Tier 3, last-known-good.** Every IPv4 answer for the four Neon hosts is saved with a timestamp in `%APPDATA%\com.annamithra.pos\dns-last-good.json` (the shell passes the path as `DNS_LAST_GOOD_FILE`; the file can set its own). These are used **only when every resolver fails**, only if under 30 days old, and each use is logged (at most once a minute per host): `[dns] every resolver failed for <host>; using last-known-good <ips> saved <age> ago (<time>)`.

Using a saved address does not renew its date. (In 0.3.0 it did, so the 30-day limit never took effect.)

**What counts as a failed lookup.** Any resolver error, not only "not found", and, for the Neon hosts, an answer that is not a public address: filters often reply `0.0.0.0`. If the name resolves but the address fails the connection or the certificate check, the self-test tries the DNS-over-HTTPS address and, only when that one passes the same checks, uses it for that host until the app closes (`ok (via DNS-over-HTTPS)` in the log).

**Staleness risk.** Neon's addresses rarely change, but they can (a region migration, a load-balancer change). Stored addresses that have moved make the till connect to the wrong place until DNS works again; TLS checks the host name, so this fails safely (a TLS error), never by talking to someone else. If the log shows last-known-good addresses in use for long, fix the network's DNS; delete `dns-last-good.json` to forget them.

### The browser side

The steps above cover what the local **server** does. The till's WebView2 resolves names through Windows DNS, so in the desktop build it goes through the server instead:

- Data API calls: `/api/data`.
- Menu photos and the logo: `/api/storage/menu/…` (read-only, public `menu` bucket only).
- Live updates: the websocket still goes direct. While it is down, the browser asks `/api/live` for changes every 15 seconds.

The reproduction and the options tried are in [desktop-network.md](desktop-network.md).

### The connection screen

**Settings > Restaurant > Connection** shows each service in words, with **Test again** and **Copy report**. The report holds host names, ports, error codes and the app version, and no credentials. The same screen opens from the sign-in page and from the Reconnecting page ("Check this PC's connection"), because a PC with this problem cannot sign in.

The server log of the previous launch is kept as `next-server.previous.log`, next to `next-server.log` in `logs\`.

### Start-up self-test

When the fallback is on, the server checks the path to each host from `DATABASE_URL`, `NEON_AUTH_BASE_URL`, `NEON_DATA_API_URL` and `NEON_REALTIME_URL`: lookup (through the fallback), TCP connect, then the TLS handshake (Postgres asks for TLS with an SSLRequest first). Each host gets one result, the first step that failed:

| Result     | Meaning                                                 |
| ---------- | ------------------------------------------------------- |
| `dns`      | No resolver, DoH or stored address found the host       |
| `tcp_443`  | HTTPS port blocked or timing out (auth, Data API, live) |
| `tcp_5432` | Database port blocked or timing out                     |
| `tls`      | Handshake failed: firewall/antivirus TLS inspection     |
| `ok`       | Reached and verified                                    |

The results go to `logs\next-server.log` in the install folder, host, port and error code only (no user, password, path or query):

```
[network-self-test] database ep-….aws.neon.tech:5432 ok 428ms
[network-self-test] auth ep-….neonauth….aws.neon.tech:443 tcp_443 (ETIMEDOUT) 5004ms
[network-self-test] result=tcp_443 at 2026-12-06T11:50:40.485Z
```

When Neon Auth cannot be reached, the "Reconnecting" banner describes the most basic failure found (`dns`, then `tcp_443`, `tcp_5432`, `tls`) instead of the general text, for example "This network is blocking the database port (5432) to Neon…". A result older than a minute is re-checked in the background while the banner shows. This only changes the banner's text; sign-in and billing behave as before.

## Printing / offline / updates

- **Printing**: local Next → `/api/print/receipt` → the shell `.exe`'s native `--pos-print` helper (RAW `WritePrinter`) → the bill printer chosen in Settings > Restaurant > Printer (`printer.json` in the app config folder), else the Windows default. See [desktop-printing.md](desktop-printing.md). KOTs go to the kitchen printer: see [kitchen-printing.md](kitchen-printing.md).
- **Offline**: the till opens signed in and shows the last menu and tables for up to 7 days. See [desktop-offline.md](desktop-offline.md).
- **Updates**: in the app, approved by an owner or manager. Releases are cut with `pnpm release`, built as drafts by CI and offered to tills once published. Versions up to 0.5.2 need one manual install of 0.6.0. See [desktop-updates.md](desktop-updates.md).

## Saving files (QR codes, reports, exports)

In the 0.3.0 shell, WebView2 saved the **first** download of a session and silently dropped the later ones (tested with the app's own download code). Pop-ups are blocked too, so "Print QR card" could never open its window, in the app or in a browser.

- Every export now goes through `saveFile` (`src/lib/files/save-file.ts`). In a browser it is an ordinary download. On the till it posts to `/api/files/save`, and the local server writes the file into the Windows user's Downloads folder (`POS_DOWNLOADS_DIR`, set by the shell). The app then says "Saved … to Downloads".
- The route needs a signed-in staff member, accepts only export file types (PNG, ZIP, CSV, JSON, XLSX) up to 25 MB, and never replaces an existing file.
- Cards print from a hidden frame, with no pop-up.
- After a table QR is saved, **Show in folder** opens Windows Explorer with the file selected (`/api/files/show`). The browser sends only the file name. The route needs a signed-in staff member, and the name must be an exported file that is in Downloads. Nothing is added to the shell's IPC.
- A table QR that would open only on this computer is refused instead of saved.
- The public menu address is fixed into the app when it is built. A desktop build with `NEXT_PUBLIC_APP_URL` missing, or pointing at this computer, **stops with an error** (`next.config.ts`).

| Table QR, "Download QR" | Chrome     | 0.3.0 app                         | Now in the app                      |
| ----------------------- | ---------- | --------------------------------- | ----------------------------------- |
| First one after opening | Downloaded | Saved                             | Saved, with its name and the folder |
| The next ones           | Downloaded | Nothing happened, and no message  | Saved, with its name and the folder |
| "Print QR card"         | Blocked    | Nothing happened (pop-up blocked) | Prints from a hidden frame          |

## Identifier / icon notes

- Bundle id: `com.annamithra.pos` (no prior company id in the repo).
- Icons generated from `public/icons/icon-512.png` (app PWA mark). Replace `src-tauri/icons/` when a dedicated Annamithra brand icon is ready — do **not** use Tesign artwork.

## New PC checklist

Do these in order on each new till PC. Keep the old till running until the new one has printed a real bill.

1. **Install.**
   - Run `Annamithra POS_0.5.2_x64-setup.exe` as the cashier's Windows user (installing needs no admin). The installer includes the WebView2 runtime, so it works offline and on PCs without Edge's runtime.
   - Approve the SmartScreen prompt if it appears (the build is not code-signed).
2. **First-run settings.**
   - Open Annamithra POS. On the **Set up Annamithra POS** screen, paste the till's `.env` (same keys as the web app) or press **Choose .env file**, then **Save and start**.
   - If it lists keys, fix exactly those and save again. Values are never shown.
   - The file is saved to `%APPDATA%\com.annamithra.pos\.env`. Reinstalls and updates keep it.
3. **Sign in** with a staff account and check that the POS screen loads with today's menu.
4. **Choose the printer.**
   - Connect and switch on the 80 mm printer, and install its Windows driver.
   - In **Settings > Restaurant > Printer**, pick it under **Bill printer** and press **Save printer**. PDF, XPS, OneNote and Fax printers cannot be chosen.
5. **Test the printers.**
   - Press **Test bill printer**, and **Test kitchen printer** if there is one. Each slip says which printer it is. Count the ruler digits on the first line, then set and save **Characters per line** (48 is typical for 80 mm).
   - Then settle a small real bill, and check the Tamil footer and the cut.
   - Settle once with the printer switched off: the bill must still settle, with a clear print error. Then use **Reprint (R)**, or **Reports > Bills > Reprint bill**, to print it.
6. **Test on a second network** (a phone hotspot, say).
   - Restart the app and sign in.
   - Check `logs\next-server.log` (in the install folder) for `[network-self-test] result=ok`.
   - Place an order, settle it, and reload the Tables screen. If the banner shows a network cause (DNS, a blocked port, TLS), fix that network before relying on it. See [desktop-network.md](desktop-network.md) for what still needs Windows DNS.
7. **Keep a copy** of the till's `.env` somewhere safe (not on the till's desktop). Write down which PC has which bill printer.

## The POS logo

The app's own logo is in `assets/logo`. `logo-mark.png` is the source for every icon:

```sh
node scripts/generate-icons.mjs
pnpm tauri icon src-tauri/icons/app-icon-1024.png
```

The first command writes the browser, phone and page icons, the second the Windows ones. Delete the `android` and `ios` folders and the `Square…` and `StoreLogo` files that the second one also makes; Windows does not use them here.

It is not the restaurant's logo. That one is uploaded in Settings > Restaurant and is the only logo on bills, QR cards and the guest menu.

**Windows still shows the old icon after an update?** It keeps icons in a cache. Remove the shortcut from the taskbar or desktop and add it again, or sign out of Windows and back in.
