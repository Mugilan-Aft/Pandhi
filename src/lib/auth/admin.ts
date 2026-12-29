import "server-only";

import { randomBytes } from "node:crypto";

import {
  reasonForAnswer,
  reasonForError,
  redactSent,
  type AdminFailure,
  type AdminFailureReason,
} from "@/lib/auth/admin-failure";
import { requestOrigin } from "@/lib/auth/origin";
import { failureCause } from "@/lib/auth/resilience";

/**
 * Neon Auth admin calls (create user, set password, close a login), made by a dedicated account that has the Better Auth `admin`
 * role. Its email and password live only in server env, like the old
 * service-role key. The owner creates it; see docs/neon-migration.md.
 */
type AdminResult<T> =
  { data: T; error: null } | { data: null; error: AdminFailure };

/** Logs the full cause (no password, email or cookie) and returns its id. */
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

/** The status, code and message of a refused request, for the log. */
async function refusal(response: Response, body: Record<string, unknown>) {
  const json: unknown = await response.json().catch(() => null);
  const field = (name: "code" | "message") => {
    const value =
      json && typeof json === "object"
        ? (json as Record<string, unknown>)[name]
        : null;
    return typeof value === "string" ? value : null;
  };
  const code = field("code");
  return {
    reason: reasonForAnswer(response.status, code),
    cause: [
      `HTTP ${response.status}`,
      code,
      redactSent(field("message") ?? "", body),
    ]
      .filter(Boolean)
      .join(" "),
  };
}

let cachedCookie: { value: string; until: number } | null = null;

function authBase(): string | null {
  const base = process.env.NEON_AUTH_BASE_URL;
  return base ? base.replace(/\/$/, "") : null;
}

function sessionCookiesFrom(response: Response): string[] {
  return response.headers
    .getSetCookie()
    .map((cookie) => cookie.split(";")[0] ?? "")
    .filter((pair) => pair.includes("session_token="));
}

async function adminCookie(
  origin: string,
  base: string,
): Promise<AdminResult<string>> {
  if (cachedCookie && cachedCookie.until > Date.now()) {
    return { data: cachedCookie.value, error: null };
  }
  const email = process.env.NEON_AUTH_ADMIN_EMAIL;
  const password = process.env.NEON_AUTH_ADMIN_PASSWORD;
  if (!email || !password) {
    return fail("sign-in", "admin_login", "NEON_AUTH_ADMIN_* is not set");
  }
  const body = { email, password };
  const response = await fetch(`${base}/sign-in/email`, {
    method: "POST",
    headers: { "content-type": "application/json", origin },
    body: JSON.stringify(body),
    cache: "no-store",
  });
  if (!response.ok) {
    const { reason, cause } = await refusal(response, body);
    // "Wrong password" here is the app's own login, not the new person's.
    return fail(
      "sign-in",
      reason === "unreachable" ? reason : "admin_login",
      cause,
    );
  }
  const cookie = sessionCookiesFrom(response).join("; ");
  if (!cookie) {
    return fail("sign-in", "unknown", "signed in without a session cookie");
  }
  cachedCookie = { value: cookie, until: Date.now() + 10 * 60 * 1000 };
  return { data: cookie, error: null };
}

/** POSTs to a Neon Auth admin endpoint as the admin account. Never throws. */
export async function adminRequest<T>(
  path: string,
  body: Record<string, unknown>,
): Promise<AdminResult<T> & { response?: Response }> {
  const base = authBase();
  if (!base) {
    return fail(path, "unknown", "NEON_AUTH_BASE_URL is not set");
  }
  const origin = await requestOrigin();
  try {
    let cookie = await adminCookie(origin, base);
    for (let attempt = 0; cookie.error === null; attempt += 1) {
      const response = await fetch(`${base}/admin/${path}`, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          origin,
          cookie: cookie.data,
        },
        body: JSON.stringify(body),
        cache: "no-store",
      });
      if (response.status === 401 && attempt === 0) {
        // The remembered session ended: sign in again, once.
        cachedCookie = null;
        cookie = await adminCookie(origin, base);
        continue;
      }
      if (!response.ok) {
        const { reason, cause } = await refusal(response, body);
        return fail(path, reason, cause);
      }
      const json: unknown = await response.json().catch(() => null);
      return { data: json as T, error: null, response };
    }
    return cookie;
  } catch (error) {
    return fail(path, reasonForError(error), failureCause(error));
  }
}

export async function adminCreateUser(input: {
  email: string;
  password: string;
  name: string;
}): Promise<AdminResult<{ id: string }>> {
  const result = await adminRequest<{ user?: { id?: unknown } }>(
    "create-user",
    {
      email: input.email,
      password: input.password,
      name: input.name,
      role: "user",
      data: { emailVerified: true },
    },
  );
  if (result.error !== null) {
    return { data: null, error: result.error };
  }
  const id = result.data?.user?.id;
  return typeof id === "string"
    ? { data: { id }, error: null }
    : fail("create-user", "unknown", "no user id in the answer");
}

export async function adminRemoveUser(
  userId: string,
): Promise<AdminResult<null>> {
  const result = await adminRequest("remove-user", { userId });
  return result.error !== null
    ? { data: null, error: result.error }
    : { data: null, error: null };
}

/**
 * Closes a deleted person's login, so it cannot sign in and its email can be
 * used again. Checked on Neon Auth: a ban blocks sign-in (BANNED_USER), and a
 * changed email frees the old one.
 *
 * Someone with history keeps the login row, because old records point at it.
 * Every step is tried even when an earlier one fails.
 */
export async function closeLogin(
  userId: string,
  outcome: "archived" | "deleted",
): Promise<AdminResult<null>> {
  if (outcome === "deleted") {
    return adminRemoveUser(userId);
  }
  const results = [
    await adminRequest("ban-user", { userId, banReason: "Deleted by owner" }),
    await adminRequest("revoke-user-sessions", { userId }),
    await adminRequest("update-user", {
      userId,
      data: { email: `deleted-${userId}@deleted.invalid` },
    }),
  ];
  const failed = results.find((result) => result.error !== null);
  return failed?.error
    ? { data: null, error: failed.error }
    : { data: null, error: null };
}

export async function adminSetPassword(
  userId: string,
  newPassword: string,
): Promise<AdminResult<null>> {
  const result = await adminRequest("set-user-password", {
    userId,
    newPassword,
  });
  return result.error !== null
    ? { data: null, error: result.error }
    : { data: null, error: null };
}
