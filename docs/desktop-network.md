# Desktop till: WebView network resilience

The local Next server resolves Neon through the DNS fallback (`src/lib/dns-fallback.ts`, see [desktop.md](desktop.md#network-dns-fallback-and-self-test)). The till's browser side (WebView2) does not: `src/lib/db/client.ts` calls the Data API, `src/lib/live/client.ts` opens the Realtime websocket, and menu photos and the shop logo load from the storage URL, all directly and through Windows DNS. This document records what breaks when Windows DNS is broken, which fixes were tried, and the design chosen.

## Reproduction

**Machine.** Windows 10 Pro 19045, WebView2 runtime 158.0.4370.45. Internet through a USB-tethered phone ("Ethernet 2", DHCP-assigned DNS `10.48.56.135`).

**Method.** An elevated helper set "Ethernet 2" to the unroutable resolver `192.0.2.1` (`Set-DnsClientServerAddress`), flushed the cache, and confirmed `Resolve-DnsName neon.tech` timed out. The helper then restored the DHCP DNS (`-ResetServerAddresses`), with a scheduled task as a 15-minute safety revert. The probes ran during the outage:

- **Server.** The production build (`pnpm build`, `next start -p 3000`) with the desktop defaults: `DNS_FALLBACK_SERVERS=1.1.1.1,8.8.8.8,9.9.9.9` and a `DNS_LAST_GOOD_FILE`. This is Prompt 2's code.
- **Browser.** The Tauri debug shell, a real WebView2 loading `http://localhost:3000`, driven over the DevTools protocol. Inside the page, the probes:
  - fetched the Data API (`/restaurants?select=id&limit=1`, with no JWT, so 401 means reachable);
  - fetched the storage origin (`no-cors`);
  - opened the Realtime websocket (a bare handshake answered `400` means the server was reached);
  - called `/api/auth/token/anonymous`, which the server proxies to Neon Auth, as the server-side control.

  Chromium's network errors were captured from the page.

- **Variants.** Each WebView2 variant was a fresh browser process with its own additional arguments, checked in the `msedgewebview2.exe` command line.

## Results (Windows DNS broken)

| Variant                                                                    | Server → Neon Auth          | Browser → Data API             | Browser → storage  | Browser → Realtime WS               |
| -------------------------------------------------------------------------- | --------------------------- | ------------------------------ | ------------------ | ----------------------------------- |
| Baseline, DNS working                                                      | 200                         | 401 (reached)                  | reached            | reached (handshake 400)             |
| **V0** no extra arguments                                                  | **200** (DNS fallback, DoH) | **fails** (`ERR_FAILED`, 15 s) | **fails**          | **fails** (`ERR_NAME_NOT_RESOLVED`) |
| **V1** `--enable-features=DnsOverHttps:Templates/<1.1.1.1>/Fallback/false` | 200                         | fails                          | fails              | fails                               |
| **V2** same, `Fallback/true`                                               | 200                         | fails                          | fails              | fails                               |
| **V3** `--host-resolver-rules="MAP <host> <ip>,…"` (4 Neon hosts)          | 200                         | **401 (reached)**              | fails (not mapped) | **reached**                         |

What this shows:

- Prompt 2's fallback works for everything the **server** does. The server log showed `[dns] fallback lookups now go to DNS-over-HTTPS first`. The line has no timestamp, so this run does not show whether the switch happened during the outage.
- Every **browser-side** Neon call fails. Pages whose data loads from the browser Data API client (POS register, Tables, Service desk, notifications, floor map) cannot load or refresh. Live updates stop. Photos and the logo do not load.
- WebView2 **ignores Chromium's DNS-over-HTTPS feature parameters**. The flags reached the browser process (checked in its command line) and changed nothing.
- `--host-resolver-rules` works: the mapped Data API and Realtime hosts were reached. But it pins IP addresses for the whole browser session, overriding DNS even when DNS is healthy.

## Options, in the order evaluated

### A. Same-origin Data API proxy on the local server: chosen

The browser sends its Data API requests to `/api/data/…` on the till's own loopback server. That server forwards them with Node `fetch`, so the DNS fallback, DoH and last-known-good addresses apply.

- **Covers:** every browser Data API call: reads, RPCs and mutations, with the user's JWT and RLS unchanged. Storage **uploads** were already covered: they are server actions (`src/lib/storage/objects.ts`, `PutObjectCommand`), so they run in Node.
- **Does not cover: Realtime websockets.** App Router route handlers cannot upgrade a connection to a websocket, and AGENTS.md rules out a custom Node server (other than the print bridge). During a browser DNS outage, live updates stop: new QR orders and other devices' changes appear only on a page load, a local action or a reconnect refresh. The shell keeps showing its Reconnecting state.
- **Does not cover: public image reads.** Menu photos and the logo are `<img>` URLs on the storage host. They fail to load (the layout still works), and the same images are also built server-side for printing. Proxying them would be a separate change to how image URLs are built.

**Security of the proxy:**

- **Off on the web.** It is on only in the desktop build (`DESKTOP_BUILD=1`, or `DATA_API_PROXY=1` at build time). The web build answers 404, so Vercel exposes no proxy.
- **One fixed upstream.** The target is the configured Data API URL (`NEXT_PUBLIC_NEON_DATA_API_URL` from the server env). The request supplies only path segments under that base, and each must match `[A-Za-z0-9_.-]+` and must not be `.` or `..`. The built URL is checked to stay on the same origin and under the base path. Any other host, scheme, port or path escape gets 400, so there is no open proxy and no SSRF.
- **Forwarded upstream:** only the method, the query string, the body (up to 1 MB) and an allowlist of request headers: `authorization` (the user's own Neon Auth JWT, sent by the browser as today), `content-type`, `accept`, `prefer`, `range`, `range-unit`, `accept-profile`, `content-profile`. Cookies are never forwarded, and the server adds no key or secret.
- **Returned to the browser:** the status, the body and an allowlist of response headers (`content-type`, `content-range`, `content-location`, `preference-applied`, `location`). `set-cookie` is never returned.
- **Cross-site requests are refused** (`Sec-Fetch-Site: cross-site`). The server listens on 127.0.0.1 only.
- **Upstream failure** returns 502 with a short JSON message and the network error code; no URL or token is included.

Through loopback, the extra hop costs well under a millisecond on the till.

### B. WebView2 secure DNS / browser arguments: not kept

- **DoH feature flags (V1, V2):** no effect in the reproduction. Dropped.
- **`--host-resolver-rules` (V3):** this works, but it is not used:
  - It is static. The addresses would be fixed when the WebView starts and would override healthy DNS for the whole session, so a Neon load-balancer address change would break a till whose DNS is fine.
  - WebView2 arguments are fixed per browser process, and all of the till's webviews share one. Applying the rules only when DNS fails would mean restarting the WebView after the server has diagnosed the network.

  It remains the one in-app way to reach Realtime during an outage, so it is noted here as possible follow-up work, not shipped.

### C. Consent-based "Fix DNS" button: not implemented

The task asks to implement the first option that passes, and A passes for the Data API. C would also fix Realtime and images, by changing the PC's DNS, elevated, with an explicit consent dialog and a revert. It is left as the follow-up if the remaining gaps matter in practice. The reproduction used exactly that operation (`Set-DnsClientServerAddress` with a reset), so it is known to work on this machine.

## Chosen design

1. **Route:** `src/app/api/data/[...path]/route.ts`. GET, HEAD, POST, PATCH, PUT and DELETE are forwarded through `src/lib/db/data-proxy.ts`. That module holds the URL check and the header allowlists and is unit-tested. The route answers 404 unless the build enabled the proxy.
2. **Client:** `src/lib/db/client.ts` uses `<origin>/api/data` as the Data API URL when `NEXT_PUBLIC_DATA_API_PROXY=1` (inlined by `next.config.ts` for desktop builds), else the Neon URL as today. Nothing else in the client changes: same JWT, same headers.
3. **No change** to auth, billing, RLS or the Realtime client.

## Verification

The reproduction was re-run with the proxy build (`DATA_API_PROXY=1 pnpm build`, the same flag `DESKTOP_BUILD=1` sets through `scripts/desktop/prepare.mjs`). The client chunk contains `/api/data`, and the route is dynamic (`ƒ /api/data/[...path]`). Windows DNS was broken as before, and `neon.tech` timed out. Two runs, each with a fresh WebView2:

| Probe, Windows DNS broken                                | Run 1                                                     | Run 2   |
| -------------------------------------------------------- | --------------------------------------------------------- | ------- |
| Browser → Data API directly (the web build's path)       | fails (`ERR_FAILED`)                                      | fails   |
| Browser → `/api/data/restaurants` without JWT            | **401** from Neon                                         | **401** |
| Browser → `/api/data/restaurants` with the anonymous JWT | **403** from Neon (`42501 permission denied`, RLS/grants) | **403** |
| Browser → storage                                        | fails                                                     | fails   |
| Browser → Realtime WS                                    | fails (`ERR_NAME_NOT_RESOLVED`)                           | fails   |
| Server → Neon Auth (control)                             | 200                                                       | 200     |

The 401 and 403 are Neon's own answers. The 403 body is PostgREST's `{"code":"42501",…}`, which is different from the proxy's own refusal (`Cross-site requests are not allowed`). So the request crossed the broken DNS through the local server's fallback, with the JWT the browser sent.

**Proven:** with Windows DNS broken, the till's browser Data API path reaches Neon, and RLS still judges the browser's own JWT.

**Not proven here:** a full signed-in staff session. The reproduction did not sign in, so the POS screens were not exercised end to end. Their Data API client uses the same `/api/data` base that was tested.

**Still broken during such an outage in 0.3.0**: Realtime (no live updates from other devices) and menu photos and logo images. Both were closed in 0.3.1, see Round 2.

## Round 2 (0.3.1)

One of two test PCs still failed with 0.3.0. Its log was not available, so its cause is **not proven**. These gaps in 0.3.0 were reproduced and fixed, each with a test:

| Gap in 0.3.0                                          | Now                                                                  |
| ----------------------------------------------------- | -------------------------------------------------------------------- |
| Only three error codes started the fallback           | Every resolver failure does (`EAI_FAIL`, `ESERVFAIL`, `EREFUSED`, …) |
| A filter's `0.0.0.0` or private answer was accepted   | Refused for the Neon hosts, from every resolver                      |
| A name pointing at the wrong server was never retried | Moved to DNS-over-HTTPS after that address passes TLS                |
| Saved addresses were renewed by use and never expired | 30 days from the last real answer                                    |
| Photos and the logo needed Windows DNS                | Served through `/api/storage`                                        |
| No live updates without the websocket                 | 15-second poll of `/api/live`                                        |

**How it was checked.** Windows DNS was not changed. A preload made the server's system lookup answer `0.0.0.0`, fail with `EAI_FAIL`, or answer `1.1.1.1` for every `*.neon.tech` name, and Edge ran with `--host-resolver-rules="MAP *.neon.tech ~NOTFOUND"`. In all three cases the self-test reported every service reachable, the server reached Neon Auth (HTTP 200), and a menu photo loaded in the browser.

**Not checked in 0.3.1.** A signed-in session and a settled bill (done in Round 3), the real failing PC, and a network that blocks DNS-over-HTTPS as well.

## Round 3: should the shell pin addresses at launch?

The proposal was to let the Rust shell resolve the Neon hosts before it creates the WebView and, when Windows DNS fails, start WebView2 with `--host-resolver-rules` for those hosts, plus a "Restart to apply network fix" banner when DNS breaks later. Its reason was that Realtime and storage images still used Windows DNS. Since 0.3.1 they do not: nothing the till's browser needs goes to a Neon name any more. So this was **not built**. It would add these risks and cover nothing new:

- the pinned address is fixed until the WebView restarts, so a change at Neon breaks a running till whose DNS is fine;
- DNS that breaks in the middle of a shift needs a restart, while the local server's fallback acts on the next request.

**Measured on 8 December 2026**, till build, signed in on a Neon test branch. The server's system lookup failed with `EAI_FAIL` for every `*.neon.tech` name, its saved addresses were deleted first, and Edge ran with `--host-resolver-rules="MAP *.neon.tech ~NOTFOUND"`:

| Check                                                  | Result                                            |
| ------------------------------------------------------ | ------------------------------------------------- |
| Browser to a `neon.tech` name directly                 | fails (`Failed to fetch`)                         |
| Sign in, open the POS, print and settle a takeaway     | settled, checked in the database                  |
| Menu photos, through `/api/storage`                    | 2 of 2 loaded                                     |
| A table changed by another device, through `/api/live` | shown after 1.6 s (up to 15 s, it is a poll)      |
| Requests from the page to `neon.tech`                  | none, apart from the direct test in the first row |

This is a simulated DNS failure, not the unroutable Windows resolver of the first reproduction, and not the PC that had the problem. For that PC, send the text of **Copy report** (or `next-server.log` and `desktop-error.log`): its self-test lines say which step fails. A network that blocks DNS-over-HTTPS and port 53 to other resolvers, or port 443 itself, is not helped by any of this.
