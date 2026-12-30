import "server-only";

import { cookies, headers } from "next/headers";
import { cache } from "react";

import { logAuthEvent } from "@/lib/auth/log";
import {
  SINGLE_LOGIN_COOKIE,
  SINGLE_LOGIN_EMAIL,
  SINGLE_LOGIN_USER_ID,
  verifySingleLoginToken,
} from "@/lib/auth/single-login";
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

export const BYPASS_USER: SessionUser = {
  id: "931e5b7f-fd69-4162-a19e-06a44143d082",
  email: "owner@local.dev",
};

/**
 * The signed-in Supabase Auth user for this request, or a default preview user
 * while auth is bypassed.
 */
export const getSessionUser = cache(async (): Promise<SessionRead> => {
  if (await tillIsOffline()) {
    const { staff } = await offlineStaff(await cookies());
    return {
      user: staff ? { id: staff.userId, email: staff.email } : null,
      failed: false,
      degraded: false,
    };
  }
  const cookieStore = await cookies();
  if (
    await verifySingleLoginToken(cookieStore.get(SINGLE_LOGIN_COOKIE)?.value)
  ) {
    return {
      user: { id: SINGLE_LOGIN_USER_ID, email: SINGLE_LOGIN_EMAIL },
      failed: false,
      degraded: false,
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
  } catch {
    return { user: null, failed: false, degraded };
  }
});
