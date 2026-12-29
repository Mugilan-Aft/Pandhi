import "server-only";

import { randomBytes } from "node:crypto";

import {
  reasonForAnswer,
  reasonForError,
  type AdminFailure,
  type AdminFailureReason,
} from "@/lib/auth/admin-failure";
import { failureCause } from "@/lib/auth/resilience";
import { createAdminClient } from "@/lib/db/admin";

type AdminResult<T> =
  | { data: T; error: null }
  | { data: null; error: AdminFailure };

function fail(
  step: string,
  reason: AdminFailureReason,
  cause: string,
): { data: null; error: AdminFailure } {
  const ref = randomBytes(4).toString("hex");
  console.error(
    JSON.stringify({ scope: "auth-admin", step, reason, ref, cause }),
  );
  return { data: null, error: { reason, ref } };
}

function mapSupabaseAdminError(
  step: string,
  error: { message?: string; status?: number; code?: string },
): { data: null; error: AdminFailure } {
  const status = error.status ?? 500;
  const code = error.code ?? null;
  const reason = reasonForAnswer(status, code);
  const cause = [`HTTP ${status}`, code, error.message]
    .filter(Boolean)
    .join(" ");
  return fail(step, reason, cause);
}

export async function adminCreateUser(input: {
  email: string;
  password: string;
  name: string;
}): Promise<AdminResult<{ id: string }>> {
  try {
    const admin = createAdminClient();
    const { data, error } = await admin.auth.admin.createUser({
      email: input.email,
      password: input.password,
      email_confirm: true,
      user_metadata: { name: input.name },
    });
    if (error) {
      return mapSupabaseAdminError("create-user", error);
    }
    const id = data.user?.id;
    return typeof id === "string"
      ? { data: { id }, error: null }
      : fail("create-user", "unknown", "no user id in the answer");
  } catch (error) {
    return fail("create-user", reasonForError(error), failureCause(error));
  }
}

export async function adminRemoveUser(
  userId: string,
): Promise<AdminResult<null>> {
  try {
    const admin = createAdminClient();
    const { error } = await admin.auth.admin.deleteUser(userId);
    if (error) {
      return mapSupabaseAdminError("remove-user", error);
    }
    return { data: null, error: null };
  } catch (error) {
    return fail("remove-user", reasonForError(error), failureCause(error));
  }
}

/**
 * Closes a deleted person's login, so it cannot sign in and its email can be
 * used again. Someone with history keeps the auth row, banned with a
 * placeholder email, because old records point at it.
 */
export async function closeLogin(
  userId: string,
  outcome: "archived" | "deleted",
): Promise<AdminResult<null>> {
  if (outcome === "deleted") {
    return adminRemoveUser(userId);
  }
  try {
    const admin = createAdminClient();
    const { error: updateError } = await admin.auth.admin.updateUserById(
      userId,
      {
        ban_duration: "876000h",
        email: `deleted-${userId}@deleted.invalid`,
        email_confirm: true,
      },
    );
    if (updateError) {
      return mapSupabaseAdminError("ban-user", updateError);
    }
    await admin.auth.admin.signOut(userId, "global").catch(() => null);
    return { data: null, error: null };
  } catch (error) {
    return fail("close-login", reasonForError(error), failureCause(error));
  }
}

export async function adminSetPassword(
  userId: string,
  newPassword: string,
): Promise<AdminResult<null>> {
  try {
    const admin = createAdminClient();
    const { error } = await admin.auth.admin.updateUserById(userId, {
      password: newPassword,
    });
    if (error) {
      return mapSupabaseAdminError("set-user-password", error);
    }
    return { data: null, error: null };
  } catch (error) {
    return fail(
      "set-user-password",
      reasonForError(error),
      failureCause(error),
    );
  }
}
