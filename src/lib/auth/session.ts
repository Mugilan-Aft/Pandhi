import "server-only";

import { cookies, headers } from "next/headers";
import { cache } from "react";

import { logAuthEvent } from "@/lib/auth/log";
import { getAuth } from "@/lib/auth/neon";
import { offlineStaff, tillIsOffline } from "@/lib/offline/till";
import {
  failureCause,
  isTransientError,
  readCachedSession,
} from "@/lib/auth/resilience";

export type SessionUser = { id: string; email: string };

export type SessionRead = {
  user: SessionUser | null;
  /** A session cookie was present but did not verify. */
  failed: boolean;
  /**
   * Neon Auth could not be reached. The user (if any) comes from the signed
   * session cache; pages show "Reconnecting..." instead of signing out.
   */
  degraded: boolean;
};

async function cookieHeader(): Promise<string> {
  const store = await cookies();
  return store
    .getAll()
    .map((cookie) => `${cookie.name}=${encodeURIComponent(cookie.value)}`)
    .join("; ");
}

async function proxyMarkedDegraded(): Promise<boolean> {
  try {
    return (await headers()).get("x-auth-degraded") === "1";
  } catch {
    return false;
  }
}

/** The user from the signed cache, when Neon Auth cannot be reached. */
async function fromCache(cause: string): Promise<SessionRead> {
  const secret = process.env.NEON_AUTH_COOKIE_SECRET;
  const user = secret
    ? await readCachedSession(await cookieHeader(), secret)
    : null;
  logAuthEvent({
    event: "kept",
    path: (await headers().catch(() => null))?.get("x-pathname") ?? "unknown",
    role: null,
    reason: user
      ? "auth_unreachable_cached_session"
      : "auth_unreachable_no_cache",
    cause,
  });
  return { user, failed: false, degraded: true };
}

/**
 * The signed-in Neon Auth user for this request, or null. Reads Neon Auth's
 * signed session cookie cache, refreshing from Neon Auth when it is due. A
 * network failure is not a sign-out: the signed cache stands in for a short
 * outage (see resilience.ts).
 */
export const getSessionUser = cache(async (): Promise<SessionRead> => {
  if (await tillIsOffline()) {
    const { staff } = await offlineStaff(await cookies());
    return {
      user: staff ? { id: staff.userId, email: staff.email } : null,
      failed: false,
      // Without a usable record the page says "Reconnecting", not "signed out".
      degraded: staff === null,
    };
  }
  const degraded = await proxyMarkedDegraded();
  try {
    const { data, error } = await getAuth().getSession();
    const user = data?.user;
    if (error && isTransientError(error)) {
      return fromCache(failureCause(error));
    }
    if (error || !user || typeof user.id !== "string" || user.id.length === 0) {
      if (degraded) {
        return fromCache("proxy_marked_degraded");
      }
      return { user: null, failed: Boolean(error), degraded: false };
    }
    return {
      user: { id: user.id, email: user.email },
      failed: false,
      degraded,
    };
  } catch (error) {
    if (isTransientError(error) || degraded) {
      return fromCache(failureCause(error));
    }
    return { user: null, failed: true, degraded: false };
  }
});
