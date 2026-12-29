import { NextRequest, NextResponse } from "next/server";

import {
  DATA_TOKEN_COOKIE,
  SESSION_COOKIE,
  fetchDataToken,
  tokenCookieMaxAge,
  tokenIsFresh,
} from "@/lib/auth/data-token";
import { logAuthEvent } from "@/lib/auth/log";
import { getAuth } from "@/lib/auth/neon";
import { probeSession, SESSION_SECONDS } from "@/lib/auth/resilience";
import { till, tillIsOffline } from "@/lib/offline/till";

/** Set on requests let through while Neon Auth could not be reached. */
export const AUTH_DEGRADED_HEADER = "x-auth-degraded";

/** Routes that never require a session. Each also covers its subpaths. */
function publicRoutes(): string[] {
  const routes = [
    "/login",
    "/offline",
    "/connection",
    "/manifest.webmanifest",
    "/serwist",
    "/t",
    "/b",
    "/api",
  ];
  return process.env.NODE_ENV !== "production" ? [...routes, "/dev"] : routes;
}

/**
 * Neon Auth extends a session as it is used, but nobody extends the cookie in
 * the browser, so a till signed out 7 days after the password was typed,
 * however often it was used. On the desktop till each opened page renews the
 * same cookie. Neon Auth still decides whether the session is valid.
 */
function keepSignedIn(request: NextRequest, response: NextResponse) {
  const value = request.cookies.get(SESSION_COOKIE)?.value;
  if (
    !value ||
    !till() ||
    request.method !== "GET" ||
    !(request.headers.get("accept") ?? "").includes("text/html") ||
    response.headers
      .getSetCookie()
      .some((cookie) => cookie.startsWith(`${SESSION_COOKIE}=`))
  ) {
    return;
  }
  response.cookies.set(SESSION_COOKIE, value, {
    httpOnly: true,
    secure: true,
    sameSite: "lax",
    path: "/",
    maxAge: SESSION_SECONDS,
  });
}

type Middleware = (request: NextRequest) => Promise<NextResponse>;
let middleware: Middleware | null = null;

/**
 * Neon Auth checks the session (from its signed cookie cache, refreshing it
 * upstream when due) and redirects to /login when a protected route has none.
 * The proxy also keeps the Data API JWT cookie fresh for server rendering.
 */
export async function updateSession(request: NextRequest) {
  middleware ??= getAuth().middleware({
    loginUrl: "/login",
    publicRoutes: publicRoutes(),
  });

  const requestHeaders = new Headers(request.headers);
  requestHeaders.set("x-pathname", request.nextUrl.pathname);
  const forwarded = new NextRequest(request, { headers: requestHeaders });

  const hasSession = request.cookies.has(SESSION_COOKIE);
  if (hasSession && (await tillIsOffline())) {
    // The desktop till without internet. Pages decide from the till's own
    // record whether this sign-in still counts (docs/desktop-offline.md).
    return NextResponse.next({ request: { headers: requestHeaders } });
  }
  const current = request.cookies.get(DATA_TOKEN_COOKIE)?.value;
  let freshToken: string | null = null;
  if (
    hasSession &&
    !tokenIsFresh(current) &&
    !request.nextUrl.pathname.startsWith("/api/auth")
  ) {
    const baseUrl = process.env.NEON_AUTH_BASE_URL;
    freshToken = baseUrl
      ? await fetchDataToken(
          baseUrl,
          request.headers.get("cookie") ?? "",
          request.nextUrl.origin,
        )
      : null;
    if (freshToken) {
      forwarded.cookies.set(DATA_TOKEN_COOKIE, freshToken);
    } else {
      forwarded.cookies.delete(DATA_TOKEN_COOKIE);
    }
  }

  const response = await middleware(forwarded);

  const location = response.headers.get("location");
  if (location && new URL(location).pathname === "/login") {
    const expired = hasSession;
    let cause = "no_session_cookie";
    if (hasSession) {
      // Neon Auth redirects whenever its upstream check fails, network
      // blips included. Ask it directly: only a definite "no session"
      // signs the cashier out.
      const baseUrl = process.env.NEON_AUTH_BASE_URL;
      const probe = baseUrl
        ? await probeSession(
            baseUrl,
            request.headers.get("cookie") ?? "",
            request.nextUrl.origin,
          )
        : { kind: "transient" as const, cause: "no_auth_base_url" };
      cause = probe.cause;
      if (probe.kind !== "invalid") {
        logAuthEvent({
          event: "kept",
          path: request.nextUrl.pathname,
          role: null,
          reason:
            probe.kind === "valid" ? "session_ok_on_retry" : "auth_unreachable",
          cause: probe.cause,
        });
        if (probe.kind === "transient") {
          requestHeaders.set(AUTH_DEGRADED_HEADER, "1");
        }
        const kept = NextResponse.next({
          request: { headers: requestHeaders },
        });
        if (freshToken) {
          kept.cookies.set(DATA_TOKEN_COOKIE, freshToken, {
            httpOnly: true,
            secure: true,
            sameSite: "lax",
            path: "/",
            maxAge: tokenCookieMaxAge(freshToken),
          });
        }
        return kept;
      }
    }
    const url = request.nextUrl.clone();
    url.pathname = "/login";
    url.search = expired ? "?reason=expired" : "";
    logAuthEvent({
      event: "redirect",
      path: request.nextUrl.pathname,
      role: null,
      reason: expired ? "session_expired" : "unauthenticated",
      cause,
    });
    const redirect = NextResponse.redirect(url);
    for (const cookie of response.headers.getSetCookie()) {
      redirect.headers.append("Set-Cookie", cookie);
    }
    redirect.cookies.delete(DATA_TOKEN_COOKIE);
    return redirect;
  }

  if (freshToken) {
    response.cookies.set(DATA_TOKEN_COOKIE, freshToken, {
      httpOnly: true,
      secure: true,
      sameSite: "lax",
      path: "/",
      maxAge: tokenCookieMaxAge(freshToken),
    });
  } else if (!hasSession && current) {
    response.cookies.delete(DATA_TOKEN_COOKIE);
  }
  keepSignedIn(request, response);
  return response;
}
