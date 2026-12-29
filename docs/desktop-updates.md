# Desktop updates (in-app, admin-approved)

The desktop till (Tauri 2, NSIS, per-user install) finds new versions by itself and offers them to
owners and managers. Nothing updates without a person pressing **Update now**, and updating never
touches the database or the till's saved data.

## How it works

1. **You cut a release** with `pnpm release patch|minor|major` (see [Release steps](#release-steps)).
   This bumps the version, commits, tags `vX.Y.Z` and pushes. Pushes to `main` alone never
   produce an update.
2. **CI builds it** (`.github/workflows/release.yml`, only on tags `vX.Y.Z`) on `windows-latest`:
   the NSIS installer, its updater signature (`.sig`) and `latest.json`. It uploads them to a
   **draft** release in the public releases repository.
3. **You test the draft** installer on a spare PC, then press **Publish release**. Only a
   published release is "latest", so only then do tills see it.
4. **Tills check** 30 seconds after start and every 6 hours:
   `https://github.com/Tharun007-TK/annamithra-pos-releases/releases/latest/download/latest.json`.
   A failed check (offline, DNS, GitHub down) is silent: no message, no retry storm.
5. **An owner or manager** who opens the app or signs in sees **Update available** (version and
   release notes), with **Update now** and **Later** (asks again after 24 hours). The download
   shows progress. The app stops its local server, runs the installer in passive mode (progress
   bar only, no questions, no admin rights) and restarts on the new version.
6. **Cashiers** never get an install button. They see a small, dismissible "Ask your admin to
   update this till" banner only when a release is marked mandatory.

### Where releases live

`Tharun007-TK/restaurant-pos` is private, and the updater must read releases without a token
(a token in the app would be readable by anyone with the installer). So releases go to a
separate **public** repository, `Tharun007-TK/annamithra-pos-releases`, that holds only
releases. Its installer can be downloaded by anyone who finds it. It contains the compiled app
and the public `NEXT_PUBLIC_*` addresses, and no secrets: each till keeps its own settings file
(`.env`), which the installer never carries.

The endpoint and the repository are configurable: repository variables `RELEASES_REPO`
(`owner/name`) and, optionally, `UPDATER_ENDPOINT` (a full `latest.json` URL, for example your own
storage). `scripts/desktop/release-config.mjs` writes them into the release build's config.

### Signing

Update packages are signed with the Tauri updater key (minisign). The **public** key is baked
into each build (repository variable `TAURI_UPDATER_PUBKEY`). The **private** key lives only in
the GitHub secret `TAURI_SIGNING_PRIVATE_KEY` (with `TAURI_SIGNING_PRIVATE_KEY_PASSWORD`) and in
your offline backup. It is never committed.

- The till refuses a package whose signature does not verify against its baked-in public key.
- `requireSignedVersion` is on: the signature must name the same version that `latest.json`
  announces (`tauri build` binds it). A tampered `latest.json` cannot pair a new version number
  with an older, genuinely signed package.
- **Losing the private key means existing installs can never update again.** They would need a
  manual reinstall of a build carrying a new public key.

### Config (verified against the installed Tauri 2.13 CLI schema and `tauri-plugin-updater` 2.14.1)

`src-tauri/tauri.conf.json` stays without the updater, so local `pnpm tauri:build` works without
a signing key. Release builds add `src-tauri/tauri.release.conf.json` (merged with `--config`):

| Key                                           | Value                                         |
| --------------------------------------------- | --------------------------------------------- |
| `bundle.createUpdaterArtifacts`               | `true` (v2 format: the `.exe` and its `.sig`) |
| `plugins.updater.endpoints`                   | the releases repo's `latest.json` URL         |
| `plugins.updater.pubkey`                      | from `TAURI_UPDATER_PUBKEY` at build time     |
| `plugins.updater.windows.installMode`         | `passive`                                     |
| `plugins.updater.requireSignedVersion`        | `true`                                        |
| `bundle.windows.nsis.installMode` (unchanged) | `currentUser`: no admin rights                |

A build without `plugins.updater.pubkey` (any local build) has updates turned off: the shell does
not load the plugin and the till shows nothing.

## The shell (Rust, `src-tauri/src/update.rs`)

- Checks 30 s after start, then every 6 hours. Every failure is logged quietly to
  `logs\update.log` in the install folder and never shown.
- Commands, and only these two, are granted to the till's origin through
  `src-tauri/capabilities/updates.json` (remote `http://127.0.0.1:*`, the `main` window only):
  - `update_status`: `{ enabled, available, version, currentVersion, notes, mandatory,
requiredSchema, liveSchema, compatible, installing }`.
  - `update_install`: downloads with progress on a Tauri `Channel` (no event permission needed),
    verifies the signature, stops the local server, runs the installer and exits. Refuses when
    no compatible update is pending or one is already installing.
- **Stopping the sidecar.** On Windows the updater ends the app with `process::exit`, so the
  normal exit hook never runs. The `on_before_exit` hook stops the Node sidecar and waits (up to
  10 s) until the process is gone, so no `node.exe` or `resources\server` file is locked. As a
  backstop, the installer's `NSIS_HOOK_PREINSTALL` asks the Windows Restart Manager to close any
  process holding **this install's** `node.exe` (never other Node processes on the PC).
- Who may press Install is decided by the UI (owners and managers). The command itself only
  installs a release that you published and signed, so it cannot be used to install anything
  else.

## The UI (`src/components/staff/desktop-update.tsx`)

- Desktop only: it runs only when the Tauri bridge is present (`isTauri()`); the web build never
  renders it.
- Owners and managers: **Update available** dialog (`AppDialog`) with version, notes, **Update
  now** and **Later** (24 hours, per version). **Update now** is disabled, with the reason in
  words, while:
  - a payment (checkout) is open,
  - a bill or KOT is printing,
  - this cashier's carts hold items that are not billed yet.
- While downloading: a progress bar with the amount downloaded. Then "Installing…": the app
  closes and comes back on the new version.
- Cashiers (and every other role): no install button. A dismissible banner "Ask your admin to
  update this till" appears only for a mandatory release.
- An update whose required database schema is newer than the live database is never offered.

## Database compatibility

New app code can need a newer schema. Migrations were not tracked before, so:

- `app.schema_version_log(version, migration, applied_at)` records schema versions, and
  `app.schema_version()` returns the highest one (0 when empty). Migration
  `20261214100000_schema_version.sql` records version **1**.
- `REQUIRED_SCHEMA` in `src/lib/schema-version.ts` is baked into each build.
  `src/lib/schema-version.test.ts` fails if it differs from the highest version recorded in
  `db/migrations`, so the two move together.
- **The local server checks at startup** (`instrumentation.ts`), and the staff layout re-checks
  at most once a minute. If the database is older than the app needs, no staff screen runs:
  owners and managers see **Server update pending** with both numbers; others see "This till is
  waiting for a server update. Ask your admin." When the database cannot be reached the check
  says nothing (the till's offline mode keeps working).
- `/api/schema` answers `{ schema, required }` (two integers, no other data). The shell uses it
  to decide `compatible`.
- **Each release's `latest.json` carries `requiredSchema`** (and `mandatory`). The updater keeps
  unknown fields in `Update::raw_json`, so no companion file is needed. CI adds both fields after
  `tauri-action` writes the file. A till offers the update only when
  `requiredSchema <= schema_version()` of the live database. When the till cannot read the
  live schema (Neon unreachable), a release with `requiredSchema` above 0 is **not** offered
  (no dialog, and `update_install` refuses it); the next status poll, every 10 minutes, asks
  again. The server log says `[schema] could not read the database schema` in that case.

### Adding a migration the app depends on

1. End the migration with
   `insert into app.schema_version_log (version, migration) values (N, '<file name>') on conflict do nothing;`
2. Set `REQUIRED_SCHEMA = N` in `src/lib/schema-version.ts` in the same commit.

A migration the app does not depend on (for example, a new report function that old builds
never call) needs neither.

### Release order

1. Apply **backward-compatible** migrations to production first (`psql` on
   `DATABASE_URL_UNPOOLED`, then `pnpm db:types` and the Data API schema refresh). Old tills keep
   working because they do not use the new objects.
2. Then publish the release. Tills accept it only now, because `requiredSchema` is satisfied.

**Breaking migrations** (dropping or renaming something old builds use) need a maintenance
window: stop billing, apply the migration, update every till, then resume. Old builds may fail
in between, and the schema check only protects new builds from an old database, not the other
way round.

Updating never runs migrations. Migrations are applied by you, from your machine or CI, never by
a till.

## Data safety

The installer and the updater never modify, move or delete:

| What                                                              | Where                                               |
| ----------------------------------------------------------------- | --------------------------------------------------- |
| Saved settings (`.env`, `printer.json`, `dns-last-good.json`)     | `%APPDATA%\com.annamithra.pos`                      |
| WebView2 profile (localStorage carts, IndexedDB, cookies)         | `%LOCALAPPDATA%\com.annamithra.pos\EBWebView`       |
| Logs (`desktop-error.log`, `logs\`)                               | the install folder, `%LOCALAPPDATA%\Annamithra POS` |
| A settings file next to the `.exe` (`.env`, `annamithra-pos.env`) | the install folder                                  |

### Audit of the installer (Tauri 2.13 NSIS template + `src-tauri/windows/hooks.nsh`)

Read from the template that the CLI used for this build (`installer.nsi`, `pages/reinstall.nsh`,
`process.nsh` at tag `tauri-cli-v2.13.0`):

- **The updater runs the installer with `/P /UPDATE /R`.** In update mode the reinstall page
  always goes straight to installing (`${If} $UpdateMode = 1` → "proceeds without
  uninstalling"): the old uninstaller never runs.
- **The only code that deletes `%APPDATA%\com.annamithra.pos` and
  `%LOCALAPPDATA%\com.annamithra.pos`** is in the uninstaller, guarded by
  `${If} $DeleteAppDataCheckboxState = 1 ${AndIf} $UpdateMode <> 1`. It never runs during an
  install or an update.
- **The install section** writes the main `.exe`, the resources, `node.exe`, `uninstall.exe`,
  shortcuts and registry keys. It deletes only an old main binary with a different name (ours
  has not changed). It does not touch `.env`, `desktop-error.log` or `logs\`.
- **Our hook** (`NSIS_HOOK_PREINSTALL`) does two things, both inside `$INSTDIR`:
  1. Closes any process holding `$INSTDIR\node.exe` (Restart Manager), so the copy cannot fail
     on a locked file.
  2. `RMDir /r "$INSTDIR\resources\server"`. Builds up to 0.5.2 wrote `next-server.log` and
     `next-server.previous.log` inside that folder, so before removing it the hook moves those two
     logs to `$INSTDIR\logs\legacy-next-server.log` and `legacy-next-server.previous.log`. The
     move is skipped when a file of that name already exists, so no log is overwritten. From this
     version on the shell writes the server log to `$INSTDIR\logs\` (outside `resources`).

### Manual test (before publishing every release with installer changes)

On a spare PC, never on a till in service.

1. Install version A (the draft or previous release) with its setup `.exe`.
2. Start it, paste the settings on the setup screen, sign in as the owner.
3. Settings > Restaurant > Printer: choose a bill printer and a kitchen printer. Sign out.
4. Sign in as a cashier. On the POS add three items to an order and leave it unbilled; open a
   second order tab with one item. Sign out (confirm "Sign out with open orders").
5. Record fingerprints (PowerShell):

   ```powershell
   $cfg = "$env:APPDATA\com.annamithra.pos"
   $logs = "$env:LOCALAPPDATA\Annamithra POS\logs"
   Get-ChildItem $cfg -File | Get-FileHash | Format-Table Path, Hash > "$env:USERPROFILE\Desktop\before.txt"
   Get-ChildItem $logs -File | Format-Table Name, Length >> "$env:USERPROFILE\Desktop\before.txt"
   Get-ChildItem "$env:LOCALAPPDATA\com.annamithra.pos\EBWebView" -Recurse | Measure-Object -Property Length -Sum >> "$env:USERPROFILE\Desktop\before.txt"
   ```

6. Publish version B (or point a test build at a test endpoint). Leave the app **running** and
   sign in as the owner. **Update available** appears (or restart the app and wait 30 seconds).
7. Check the blocks: press **Later**, add an item on the POS, restart the app and sign in again:
   **Update now** is disabled and says the cart has items not billed yet. Clear that item. Open
   the checkout on another order: disabled again, "a payment is open". Close it.
8. Press **Update now**. Watch the progress bar. The app closes, a passive installer bar
   appears, the app restarts on version B.
9. Run step 5 again into `after.txt` and compare:

   ```powershell
   Compare-Object (Get-Content "$env:USERPROFILE\Desktop\before.txt") (Get-Content "$env:USERPROFILE\Desktop\after.txt")
   ```

   The config file hashes must be identical. The log folder may have grown (new lines), never
   lost a file. The WebView2 folder is still there.

10. In the app: the owner is still signed in (no sign-in screen), Settings > Restaurant >
    Printer shows the same printers, Settings > Restaurant > Connection shows the new version.
11. Sign out and sign in as the cashier from step 4: both order tabs and their items are there,
    and there is no install button anywhere.

### Result of the local run (2026-12-11, Windows 10, Tauri 2.13)

Two test builds with their own identifier (`com.annamithra.pos.updatetest`, so the real install
was never touched), signed with a throwaway key, a feed served on `127.0.0.1`:

- 0.5.90 found 0.5.91 30 seconds after start (`logs\update.log`: "update 0.5.91 is available").
- From the till page, `save_env` was refused ("not allowed by ACL"): the update capability
  grants only the two update commands.
- With the database unreachable from that PC, the release with `requiredSchema: 1` was
  reported `compatible: false` and not installable. Served with `requiredSchema: 0`, it was.
- `update_install` downloaded, verified, stopped the sidecar, closed the app, ran the passive
  installer and restarted on 0.5.91 with a fresh sidecar.
- `.env` and a marker file in `%APPDATA%\<identifier>` were byte-identical afterwards, a marker
  file in `logs\` was kept, the previous server log was rotated to `next-server.previous.log`,
  and a `localStorage` marker in the WebView2 profile survived.

Not covered by that run: signing in, carts and printers (the test PC could not reach Neon).
Do steps 1 to 11 above on a spare PC with the first real draft.

## First updater-enabled build: one manual reinstall

Versions up to **0.5.2** have no updater, so they can never find an update. Each till needs
**one** manual install of the first updater-enabled release (0.6.0): close the app, run
`Annamithra POS_0.6.0_x64-setup.exe`, keep the defaults. Settings, sign-in and carts survive
(same per-user install folder, same data folders). From then on updates arrive in the app. The
release notes of 0.6.0 say this (`pnpm release` adds it automatically when the version being
replaced is below 0.6.0).

## Release steps

One-time setup is in [Checklist](#one-time-checklist). For each release:

1. Make sure `main` is green and your tree is clean (`git status` shows nothing: commit or
   remove stray files first; the script refuses otherwise).
2. If the release needs a migration: apply it to production first (see
   [Release order](#release-order)).
3. Run, with notes staff can read:

   ```sh
   pnpm release patch --notes "Faster bill printing. Fixes the Non-AC report total."
   # a release every till must take:
   pnpm release minor --mandatory --notes-file docs/release-notes/0.6.0.md
   ```

   It checks the tree and the branch, runs lint, typecheck, unit tests and the shell's Rust
   tests, bumps `package.json`, `src-tauri/Cargo.toml` (and `Cargo.lock`) and
   `src-tauri/tauri.conf.json`, commits `desktop: version X.Y.Z`, creates the annotated tag
   `vX.Y.Z` (the notes are its message) and pushes both to `main`.

4. Watch **Actions > release** in the private repo. It fails early if the tag and the three
   versions differ, if the tagged commit is not on `main`, or if a variable or secret is missing.
5. In `annamithra-pos-releases` > Releases, open the draft `vX.Y.Z`: it holds
   `Annamithra POS_X.Y.Z_x64-setup.exe`, its `.sig` and `latest.json` (check `version`,
   `requiredSchema`, `mandatory`).
6. Install the draft on the spare PC (the manual test above when the installer changed).
7. Press **Publish release**. Tills offer it within 6 hours, or 30 seconds after the next start.

To withdraw a bad release: mark the previous good release as **latest** (edit it > "Set as the
latest release") or delete the bad one. Tills that already updated stay on it; ship a fixed
patch.

## One-time checklist

Done by you; nothing here can be done from the repository.

1. **Signing key**, on your own PC, outside the repo:

   ```sh
   pnpm tauri signer generate -w "%USERPROFILE%\.tauri\annamithra-pos-updater.key"
   ```

   Set a password. Back up the `.key` file and the password offline (two places). Losing them
   means installed tills can never update again.

2. **Releases repo**: create the **public** repository `Tharun007-TK/annamithra-pos-releases`
   with a README (it needs one commit; `main` is the branch the release tags are created on).
3. **Token**: a fine-grained personal access token with access to **only**
   `annamithra-pos-releases`, permission **Contents: Read and write**.
4. **Secrets** in `restaurant-pos` > Settings > Secrets and variables > Actions > Secrets:
   - `TAURI_SIGNING_PRIVATE_KEY`: the contents of the `.key` file
   - `TAURI_SIGNING_PRIVATE_KEY_PASSWORD`: its password
   - `RELEASES_REPO_TOKEN`: the token from step 3
5. **Variables** (same page, Variables):
   - `TAURI_UPDATER_PUBKEY`: the contents of `annamithra-pos-updater.key.pub`
   - `RELEASES_REPO`: `Tharun007-TK/annamithra-pos-releases`
   - `NEXT_PUBLIC_APP_URL`: the public guest-menu address (https://…)
   - `NEXT_PUBLIC_NEON_DATA_API_URL`, `NEXT_PUBLIC_NEON_REALTIME_URL`,
     `NEXT_PUBLIC_NEON_STORAGE_URL`: the same public URLs as in `.env`
   - optional `UPDATER_ENDPOINT`: only to serve `latest.json` from elsewhere

   Never add `DATABASE_URL`, Neon Auth admin credentials, storage keys or any other server
   secret: the release build does not need them and the installer must not carry them.

6. **Migration**: `20261214100000_schema_version.sql` is applied to production with this change.
7. **First release**:

   ```sh
   git status            # must be empty
   pnpm release minor --notes "In-app updates. Install this version once by hand on every till; later versions arrive in the app."
   ```

   Then steps 4–7 of [Release steps](#release-steps), and install 0.6.0 by hand on each till.
