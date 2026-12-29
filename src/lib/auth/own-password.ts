import "server-only";

import { createClient as createSupabaseClient } from "@supabase/supabase-js";

import { adminRpc, createAdminClient } from "@/lib/db/admin";
import { getPublicEnv } from "@/lib/env";

export type PasswordCheck = "ok" | "wrong" | "limited" | "unavailable";

/** Whether this person may try a password now; notes the last answer. */
async function mayTry(userId: string, lastAnswer: boolean | null) {
  const { data, error } = await adminRpc("password_check", {
    p_user_id: userId,
    p_ok: lastAnswer,
  });
  return !error && data === true;
}

/**
 * Verifies the signed-in person's own password via an isolated, non-persisting
 * Supabase client so the active session cookies are untouched.
 */
export async function checkOwnPassword(
  userId: string,
  password: string,
): Promise<PasswordCheck> {
  try {
    if (!(await mayTry(userId, null))) {
      return "limited";
    }
    const admin = createAdminClient();
    const { data: userData, error: userError } =
      await admin.auth.admin.getUserById(userId);
    const email = userData.user?.email;
    if (userError || !email) {
      return "unavailable";
    }

    const env = getPublicEnv();
    const probe = createSupabaseClient(
      env.NEXT_PUBLIC_SUPABASE_URL,
      env.NEXT_PUBLIC_SUPABASE_ANON_KEY,
      {
        auth: {
          autoRefreshToken: false,
          persistSession: false,
        },
      },
    );

    const { error } = await probe.auth.signInWithPassword({ email, password });
    if (!error) {
      await mayTry(userId, true);
      return "ok";
    }
    if (
      error.status === 400 ||
      error.code === "invalid_credentials" ||
      error.message.toLowerCase().includes("invalid login credentials")
    ) {
      return (await mayTry(userId, false)) ? "wrong" : "limited";
    }
    return "unavailable";
  } catch {
    return "unavailable";
  }
}
