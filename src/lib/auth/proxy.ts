import { createServerClient } from "@supabase/ssr";
import { NextRequest, NextResponse } from "next/server";

import { logAuthEvent } from "@/lib/auth/log";
import { isTransientError } from "@/lib/auth/resilience";
import { getPublicEnv } from "@/lib/env";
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

  let response = NextResponse.next({ request: { headers: requestHeaders } });
  const env = getPublicEnv();

  const supabase = createServerClient(
    env.NEXT_PUBLIC_SUPABASE_URL,
    env.NEXT_PUBLIC_SUPABASE_ANON_KEY,
    {
      cookies: {
        getAll() {
          return request.cookies.getAll();
        },
        setAll(cookiesToSet) {
          cookiesToSet.forEach(({ name, value }) =>
            request.cookies.set(name, value),
          );
          response = NextResponse.next({
            request: { headers: requestHeaders },
          });
          cookiesToSet.forEach(({ name, value, options }) =>
            response.cookies.set(name, value, options),
          );
        },
      },
    },
  );

  try {
    const {
      data: { user },
      error,
    } = await supabase.auth.getUser();

    if (error && isTransientError(error)) {
      requestHeaders.set(AUTH_DEGRADED_HEADER, "1");
      return NextResponse.next({ request: { headers: requestHeaders } });
    }

    if (!user && !isPublicRoute(request.nextUrl.pathname)) {
      const loginUrl = request.nextUrl.clone();
      loginUrl.pathname = "/login";
      loginUrl.searchParams.set("next", request.nextUrl.pathname);
      logAuthEvent({
        event: "redirect",
        path: request.nextUrl.pathname,
        role: null,
        reason: "no_session",
      });
      return NextResponse.redirect(loginUrl);
    }
  } catch (error) {
    if (isTransientError(error)) {
      requestHeaders.set(AUTH_DEGRADED_HEADER, "1");
      return NextResponse.next({ request: { headers: requestHeaders } });
    }
  }

  return response;
}
