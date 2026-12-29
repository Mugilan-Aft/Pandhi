import "server-only";

import { cookies } from "next/headers";

import { SESSION_COOKIE } from "@/lib/auth/data-token";
import { requestOrigin } from "@/lib/auth/origin";
import { getPool } from "@/lib/db/pool";

export type PasswordCheck = "ok" | "wrong" | "limited" | "unavailable";

/** Whether this person may try a password now; notes the last answer. */
async function mayTry(userId: string, lastAnswer: boolean | null) {
  const { rows } = await getPool().query<{ may: boolean }>(
    "select app.password_check($1, $2) as may",
    [userId, lastAnswer],
  );
  return rows[0]?.may === true;
}

/**
 * Asks Neon Auth whether this is the signed-in person's own password. The
 * session is neither replaced nor ended, whatever the answer. After 5 wrong
 * ones in 10 minutes the password is not even asked. It is never logged.
 */
export async function checkOwnPassword(
  userId: string,
  password: string,
): Promise<PasswordCheck> {
  const base = process.env.NEON_AUTH_BASE_URL?.replace(/\/$/, "");
  const session = (await cookies()).get(SESSION_COOKIE)?.value;
  if (!base || !session) {
    return "unavailable";
  }
  try {
    if (!(await mayTry(userId, null))) {
      return "limited";
    }
    const response = await fetch(`${base}/verify-password`, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        origin: await requestOrigin(),
        cookie: `${SESSION_COOKIE}=${encodeURIComponent(session)}`,
      },
      body: JSON.stringify({ password }),
      cache: "no-store",
      signal: AbortSignal.timeout(8000),
    });
    const body = (await response.json().catch(() => null)) as {
      status?: unknown;
      code?: unknown;
    } | null;
    if (response.ok && body?.status === true) {
      await mayTry(userId, true);
      return "ok";
    }
    if (body?.code === "INVALID_PASSWORD") {
      return (await mayTry(userId, false)) ? "wrong" : "limited";
    }
    return "unavailable";
  } catch {
    return "unavailable";
  }
}
