import "server-only";

import { cookies, headers } from "next/headers";
import { cache } from "react";

import { logAuthEvent } from "@/lib/auth/log";
import { createClient } from "@/lib/db/server";
import { offlineStaff, tillIsOffline } from "@/lib/offline/till";
import { failureCause, isTransientError } from "@/lib/auth/resilience";

export type SessionUser = { id: string; email: string };

export type SessionRead = {
  user: SessionUser | null;
  /** A session cookie was present but did not verify. */
  failed: boolean;
  /**
   * Supabase Auth could not be reached. Pages show "Reconnecting..." instead
   * of signing out.
   */
  degraded: boolean;
};

async function proxyMarkedDegraded(): Promise<boolean> {
  try {
    return (await headers()).get("x-auth-degraded") === "1";
  } catch {
    return false;
  }
}

/**
 * The signed-in Supabase Auth user for this request, or null.
 * A network failure is not a sign-out.
 */
export const getSessionUser = cache(async (): Promise<SessionRead> => {
  if (await tillIsOffline()) {
    const { staff } = await offlineStaff(await cookies());
    return {
      user: staff ? { id: staff.userId, email: staff.email } : null,
      failed: false,
      degraded: staff === null,
    };
  }
  const degraded = await proxyMarkedDegraded();
  try {
    const supabase = await createClient();
    const {
      data: { user },
      error,
    } = await supabase.auth.getUser();
    if (error && isTransientError(error)) {
      logAuthEvent({
        event: "kept",
        path:
          (await headers().catch(() => null))?.get("x-pathname") ?? "unknown",
        role: null,
        reason: "auth_unreachable",
        cause: failureCause(error),
      });
      return { user: null, failed: false, degraded: true };
    }
    if (error || !user || typeof user.id !== "string" || user.id.length === 0) {
      return { user: null, failed: Boolean(error), degraded };
    }
    return {
      user: { id: user.id, email: user.email ?? "" },
      failed: false,
      degraded,
    };
  } catch (error) {
    if (isTransientError(error) || degraded) {
      return { user: null, failed: false, degraded: true };
    }
    return { user: null, failed: true, degraded: false };
  }
});
