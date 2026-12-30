"use server";

import { rememberShop } from "@/lib/restaurant/shop-brand";
import { revalidatePath } from "next/cache";
import { cookies } from "next/headers";
import { redirect } from "next/navigation";
import { z } from "zod";

import {
  adminCreateUser,
  adminRemoveUser,
  adminSetPassword,
  closeLogin,
} from "@/lib/auth/admin";
import { adminFailureText } from "@/lib/auth/admin-failure";
import { requireStaff } from "@/lib/auth/dal";
import { openOwnerArea, requireOwnerArea } from "@/lib/auth/owner-area";
import { OWNER_SEAL_COOKIE } from "@/lib/auth/owner-seal";
import { DATA_TOKEN_COOKIE, SESSION_COOKIE } from "@/lib/auth/data-token";
import { logAuthEvent } from "@/lib/auth/log";
import { homeForRole, type StaffRole } from "@/lib/auth/nav";
import {
  createStaffSchema,
  deletedStaffSchema,
  deleteStaffSchema,
  resetPasswordSchema,
  updateStaffSchema,
} from "@/lib/auth/staff";
import { getSessionUser } from "@/lib/auth/session";
import {
  isValidSingleLogin,
  SINGLE_LOGIN_COOKIE,
  SINGLE_LOGIN_RESTAURANT_ID,
  SINGLE_LOGIN_USER_ID,
} from "@/lib/auth/single-login";
import { createAdminClient } from "@/lib/db/admin";
import { forgetOfflineData, tillIsOffline } from "@/lib/offline/till";
import { createClient } from "@/lib/db/server";

/** Legacy session cache cookie; cleared on sign-in / sign-out. */
const SESSION_DATA_COOKIE = "__Secure-neon-auth.local.session_data";

/**
 * The staff row for a user who has just proved their password.
 */
async function staffRowFor(userId: string): Promise<{
  role: StaffRole;
  active: boolean;
  restaurant_id: string;
} | null> {
  const admin = createAdminClient();
  const { data } = await admin
    .from("staff")
    .select("role, active, restaurant_id")
    .eq("user_id", userId)
    .maybeSingle();
  return (data as {
    role: StaffRole;
    active: boolean;
    restaurant_id: string;
  } | null) ?? null;
}

/** A "__Secure-" cookie is only replaced by one that is also Secure. */
async function expireCookie(name: string) {
  (await cookies()).set(name, "", {
    httpOnly: true,
    secure: true,
    sameSite: "lax",
    path: "/",
    maxAge: 0,
  });
}

async function clearDerivedSessionCookies() {
  await expireCookie(DATA_TOKEN_COOKIE);
  await expireCookie(SESSION_DATA_COOKIE);
  await expireCookie(OWNER_SEAL_COOKIE);
}

const signInSchema = z.object({
  email: z.email(),
  password: z.string().min(1),
});

export async function signIn(input: { email: string; password: string }) {
  const parsed = signInSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Enter the email and password." };
  }
  if (!isValidSingleLogin(parsed.data.email, parsed.data.password)) {
    return { error: "Email or password is incorrect." };
  }
  if (await tillIsOffline()) {
    return { error: "There is no internet. Connect once to sign in." };
  }

  await clearDerivedSessionCookies();

  try {
    const supabase = await createClient();
    await supabase.auth.signInWithPassword(parsed.data);
  } catch {
    // Allow single-login cookie session even if Supabase user is not provisioned.
  }

  (await cookies()).set(SINGLE_LOGIN_COOKIE, "1", {
    httpOnly: true,
    secure: process.env.NODE_ENV === "production",
    sameSite: "lax",
    path: "/",
    maxAge: 60 * 60 * 24 * 7,
  });

  await openOwnerArea(SINGLE_LOGIN_USER_ID);
  await rememberShop(SINGLE_LOGIN_RESTAURANT_ID);
  const destination = homeForRole("owner");
  logAuthEvent({
    event: "redirect",
    path: destination,
    role: "owner",
    reason: "sign_in",
  });
  redirect(destination);
}

export async function signOut() {
  (await cookies()).set(SINGLE_LOGIN_COOKIE, "", {
    httpOnly: true,
    secure: process.env.NODE_ENV === "production",
    sameSite: "lax",
    path: "/",
    maxAge: 0,
  });
  if (await tillIsOffline()) {
    await forgetOfflineData();
    await clearDerivedSessionCookies();
    await expireCookie(SESSION_COOKIE);
    redirect("/login");
  }
  const { user } = await getSessionUser();
  let role: string | null = null;
  if (user) {
    const db = await createClient();
    const { data: staff } = await db
      .from("staff")
      .select("role")
      .eq("user_id", user.id)
      .maybeSingle();
    role = staff?.role ?? null;
  }
  await forgetOfflineData();
  try {
    const supabase = await createClient();
    await supabase.auth.signOut();
  } catch {
    // Ignore Supabase sign-out errors so local session always clears.
  }
  await clearDerivedSessionCookies();
  logAuthEvent({
    event: "redirect",
    path: "/login",
    role,
    reason: "sign_out",
  });
  redirect("/login");
}

export async function createStaff(input: {
  displayName: string;
  email: string;
  password: string;
  role: StaffRole;
}) {
  await requireOwnerArea();
  const parsed = createStaffSchema.safeParse(input);
  if (!parsed.success) {
    return {
      error:
        parsed.error.issues[0]?.message ??
        "Check the name, email, password and role.",
    };
  }

  const created = await adminCreateUser({
    email: parsed.data.email,
    password: parsed.data.password,
    name: parsed.data.displayName,
  });

  if (created.error !== null) {
    // An existing login is only explained, never attached to this
    // restaurant: it may belong to somebody else's.
    return { error: adminFailureText(created.error) };
  }

  const db = await createClient();
  const { error: rpcError } = await db
    .schema("app")
    .rpc("create_staff_member", {
      p_user_id: created.data.id,
      p_display_name: parsed.data.displayName,
      p_role: parsed.data.role,
    });

  if (rpcError) {
    const undone = await adminRemoveUser(created.data.id);
    if (undone.error !== null) {
      logOrphanLogin(created.data.id, "create", undone.error.ref);
    }
    return {
      error: rpcError.message || "The staff record could not be saved.",
    };
  }

  revalidatePath("/admin/staff");
  return { error: null };
}

export async function updateStaff(input: {
  staffId: string;
  displayName: string;
  role: StaffRole;
  active: boolean;
}) {
  await requireOwnerArea();
  const parsed = updateStaffSchema.safeParse(input);
  if (!parsed.success) {
    return {
      error: parsed.error.issues[0]?.message ?? "Check the name and role.",
    };
  }

  const db = await createClient();
  const { error } = await db.schema("app").rpc("update_staff_member", {
    p_staff_id: parsed.data.staffId,
    p_display_name: parsed.data.displayName,
    p_role: parsed.data.role,
    p_active: parsed.data.active,
  });

  if (error) {
    return { error: error.message || "Could not update team member." };
  }

  revalidatePath("/admin/staff");
  return { error: null };
}

/** A login without a working staff row, for the owner to clean up by hand. */
function logOrphanLogin(userId: string, step: string, ref: string) {
  console.error(
    JSON.stringify({ scope: "auth-admin", event: "orphan", step, userId, ref }),
  );
}

/**
 * Deletes a team member: archives them when any record names them, otherwise
 * removes them. The database decides first; the login is closed after it, so
 * a failure there never leaves someone with access.
 */
export async function deleteStaff(input: { staffId: string }): Promise<{
  error: string | null;
  outcome?: "archived" | "deleted";
  warning?: string | null;
}> {
  await requireOwnerArea();
  const parsed = deleteStaffSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Team member not found." };
  }

  const db = await createClient();
  const { data, error } = await db
    .schema("app")
    .rpc("delete_staff_member", { p_staff_id: parsed.data.staffId });
  if (error) {
    return { error: error.message || "Could not delete team member." };
  }
  revalidatePath("/admin/staff");

  const deleted = deletedStaffSchema.parse(data);
  const closed = await closeLogin(deleted.user_id, deleted.outcome);
  if (closed.error !== null) {
    logOrphanLogin(deleted.user_id, "delete", closed.error.ref);
  }
  return {
    error: null,
    outcome: deleted.outcome,
    warning:
      closed.error === null
        ? null
        : `They can no longer use the app, but their login was not closed, so their email cannot be used again yet. ${adminFailureText(closed.error)}${closed.error.reason === "unknown" ? "" : ` Reference: ${closed.error.ref}.`}`,
  };
}

export async function resetStaffPassword(input: {
  userId: string;
  password: string;
}) {
  const staff = await requireOwnerArea();
  const parsed = resetPasswordSchema.safeParse(input);
  if (!parsed.success) {
    return {
      error:
        parsed.error.issues[0]?.message ??
        "Password must be at least 8 characters.",
    };
  }

  const db = await createClient();
  const { data: target } = await db
    .from("staff")
    .select("id")
    .eq("user_id", parsed.data.userId)
    .eq("restaurant_id", staff.restaurantId)
    .is("archived_at", null)
    .maybeSingle();

  if (!target) {
    return { error: "Team member not found." };
  }

  const { error } = await adminSetPassword(
    parsed.data.userId,
    parsed.data.password,
  );

  if (error !== null) {
    return { error: `Password not changed. ${adminFailureText(error)}` };
  }

  return { error: null };
}

export async function selectTerminal(terminalId: string) {
  const staff = await requireStaff();
  const db = await createClient();
  const { data: terminal } = await db
    .from("terminals")
    .select("id")
    .eq("id", terminalId)
    .eq("restaurant_id", staff.restaurantId)
    .maybeSingle();

  if (!terminal) {
    return;
  }

  const cookieStore = await cookies();
  cookieStore.set("pos-terminal", terminal.id, {
    httpOnly: true,
    sameSite: "lax",
    path: "/",
    maxAge: 60 * 60 * 24 * 30,
  });
}
