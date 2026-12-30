import { NextRequest, NextResponse } from "next/server";

import {
  SINGLE_LOGIN_COOKIE,
  verifySingleLoginToken,
} from "@/lib/auth/single-login";
import { tillIsOffline } from "@/lib/offline/till";

/** Set on requests let through while Supabase Auth could not be reached. */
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

function isPublicRoute(pathname: string): boolean {
  return publicRoutes().some(
    (route) => pathname === route || pathname.startsWith(`${route}/`),
  );
}

/**
 * Refreshes the Supabase Auth session cookie and redirects to /login when
 * a protected route has no authenticated user.
 */
export async function updateSession(request: NextRequest) {
  const requestHeaders = new Headers(request.headers);
  requestHeaders.set("x-pathname", request.nextUrl.pathname);

  if (await tillIsOffline()) {
    return NextResponse.next({ request: { headers: requestHeaders } });
  }

  const hasSingleSession = await verifySingleLoginToken(
    request.cookies.get(SINGLE_LOGIN_COOKIE)?.value,
  );

  if (hasSingleSession) {
    if (request.nextUrl.pathname === "/login") {
      return NextResponse.redirect(new URL("/pos", request.url));
    }
    return NextResponse.next({ request: { headers: requestHeaders } });
  }

  if (!isPublicRoute(request.nextUrl.pathname)) {
    return NextResponse.redirect(new URL("/login", request.url));
  }

  return NextResponse.next({ request: { headers: requestHeaders } });
}
