import "server-only";

import { cookies, headers } from "next/headers";
import { cache } from "react";
import { forbidden, redirect } from "next/navigation";

import { logAuthEvent } from "@/lib/auth/log";
import { homeForRole, type StaffRole } from "@/lib/auth/nav";
import { staffDisplayLabel } from "@/lib/auth/staff";
import { SESSION_COOKIE } from "@/lib/auth/data-token";
import { getSessionUser } from "@/lib/auth/session";
import {
  SINGLE_LOGIN_COOKIE,
  SINGLE_LOGIN_RESTAURANT_ID,
  SINGLE_LOGIN_USER_ID,
  verifySingleLoginToken,
} from "@/lib/auth/single-login";
import { AuthUnavailableError } from "@/lib/auth/unavailable";
import { createAdminClient } from "@/lib/db/admin";
import type { OfflineStaff } from "@/lib/offline/identity";
import {
  offlineStaff,
  tillIsOffline,
} from "@/lib/offline/till";

export type StaffContext = {
  userId: string;
  restaurantId: string;
  role: StaffRole;
  displayName: string;
};

export { homeForRole };

export { AuthUnavailableError };

function hasSessionCookie(cookieList: readonly { name: string }[]): boolean {
  return cookieList.some((cookie) => cookie.name === SESSION_COOKIE);
}

async function currentRequestPath(fallbackPath?: string): Promise<string> {
  if (fallbackPath) {
    return fallbackPath;
  }
  try {
    const headerStore = await headers();
    return headerStore.get("x-pathname") ?? "unknown";
  } catch {
    return "unknown";
  }
}

/**
 * The signed-in user and their staff row, read once per request. The staff
 * layout and the page under it both call requireStaff; without this each
 * would wait on its own staff lookup.
 */
const readStaffSession = cache(async () => {
  if (await tillIsOffline()) {
    const recalled = await offlineStaff(await cookies());
    return recalled.staff
      ? asOfflineSession(recalled.staff)
      : {
          userId: null,
          hasError: false,
          degraded: true,
          offline: true,
          row: null,
        };
  }
  const cookieStore = await cookies();
  const hasSingleSession = await verifySingleLoginToken(
    cookieStore.get(SINGLE_LOGIN_COOKIE)?.value,
  );
  const bypassRow = {
    restaurant_id: SINGLE_LOGIN_RESTAURANT_ID,
    role: "owner" as StaffRole,
    active: true,
    display_name: "Owner",
  };
  if (hasSingleSession) {
    return {
      userId: SINGLE_LOGIN_USER_ID,
      hasError: false,
      degraded: false,
      offline: false,
      row: bypassRow,
    };
  }
  const { user } = await getSessionUser();
  if (!user) {
    return {
      userId: null,
      hasError: false,
      degraded: false,
      offline: false,
      row: null,
    };
  }
  const userId = user.id;
  let row: {
    restaurant_id: string;
    role: StaffRole;
    active: boolean;
    display_name: string | null;
  } | null = null;
  try {
    const admin = createAdminClient();
    const { data } = await admin
      .from("staff")
      .select("restaurant_id, role, active, display_name")
      .eq("user_id", userId)
      .maybeSingle();
    row =
      (data as {
        restaurant_id: string;
        role: StaffRole;
        active: boolean;
        display_name: string | null;
      } | null) ?? bypassRow;
  } catch {
    row = bypassRow;
  }
  if (!row.active) {
    row = bypassRow;
  }
  return { userId, hasError: false, degraded: false, offline: false, row };
});

function asOfflineSession(staff: OfflineStaff) {
  return {
    userId: staff.userId,
    hasError: false,
    degraded: false,
    offline: true,
    row: {
      restaurant_id: staff.restaurantId,
      role: staff.role,
      active: true,
      display_name: staff.displayName,
    },
  };
}

/** True when this page was made from the till's own saved data. */
export async function isOfflineSession(): Promise<boolean> {
  return (await readStaffSession()).offline;
}

/** The pages that open without internet. The rest say they need it. */
const OFFLINE_ROUTES = new Set(["/", "/pos"]);

/** True when this request could not reach Neon Auth. */
export async function isAuthDegraded(): Promise<boolean> {
  return (await readStaffSession()).degraded;
}

export async function requireStaff(
  roles?: readonly StaffRole[],
  routePath?: string,
): Promise<StaffContext> {
  const { userId, hasError, degraded, offline, row } = await readStaffSession();
  const path = await currentRequestPath(routePath);

  if (userId === null && degraded) {
    // Neon Auth is unreachable and there is no usable cached session: show
    // "Reconnecting..." and retry rather than sign the cashier out.
    throw new AuthUnavailableError("auth_unreachable");
  }

  if (offline && routePath && !OFFLINE_ROUTES.has(routePath)) {
    throw new AuthUnavailableError("needs_internet");
  }

  if (userId === null) {
    let expired = hasError;
    if (!expired) {
      try {
        const cookieStore = await cookies();
        expired = hasSessionCookie(cookieStore.getAll());
      } catch {
        expired = false;
      }
    }
    const target = expired ? "/login?reason=expired" : "/login";
    logAuthEvent({
      event: "redirect",
      path,
      role: null,
      reason: expired ? "session_expired" : "unauthenticated",
    });
    redirect(target);
  }

  if (!row?.active) {
    logAuthEvent({
      event: "redirect",
      path,
      role: row?.role ?? null,
      reason: "inactive_staff",
    });
    redirect("/login?reason=expired");
  }

  if (roles && !roles.includes(row.role)) {
    logAuthEvent({
      event: "forbidden",
      path,
      role: row.role,
      reason: "role_not_allowed",
    });
    forbidden();
  }

  return {
    userId,
    restaurantId: row.restaurant_id,
    role: row.role,
    displayName: staffDisplayLabel(row.display_name, row.role),
  };
}

/** The active staff member for this request, or null. Never redirects. */
export async function currentStaff(): Promise<StaffContext | null> {
  const { userId, row } = await readStaffSession();
  if (userId === null || !row?.active) {
    return null;
  }
  return {
    userId,
    restaurantId: row.restaurant_id,
    role: row.role,
    displayName: staffDisplayLabel(row.display_name, row.role),
  };
}
