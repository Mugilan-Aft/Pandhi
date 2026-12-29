import { isTransientError, isTransientStatus } from "@/lib/auth/resilience";

/** Why a Neon Auth admin call failed, in terms the owner can act on. */
export type AdminFailureReason =
  | "email_exists"
  | "password_rejected"
  | "admin_login"
  | "unreachable"
  | "unknown";

export type AdminFailure = {
  reason: AdminFailureReason;
  /** Short id that is also in the server log, next to the full cause. */
  ref: string;
};

/** Reads an HTTP answer from a Neon Auth admin endpoint. */
export function reasonForAnswer(
  status: number,
  code: string | null,
): AdminFailureReason {
  if (code?.startsWith("USER_ALREADY_EXISTS")) {
    return "email_exists";
  }
  if (code?.includes("PASSWORD")) {
    return "password_rejected";
  }
  // 403: the account signed in, but does not have the admin role.
  if (status === 401 || status === 403) {
    return "admin_login";
  }
  return isTransientStatus(status) ? "unreachable" : "unknown";
}

export function reasonForError(error: unknown): AdminFailureReason {
  return isTransientError(error) || error instanceof TypeError
    ? "unreachable"
    : "unknown";
}

const REASON_TEXT: Record<AdminFailureReason, string> = {
  email_exists:
    "That email already has a login, so it was not added. Use a different email address.",
  password_rejected:
    "The password was not accepted. Try a longer one, up to 128 characters.",
  admin_login:
    "The app's staff admin login is missing or was refused. Check NEON_AUTH_ADMIN_EMAIL and NEON_AUTH_ADMIN_PASSWORD in the app's settings.",
  unreachable:
    "The sign-in service could not be reached. Check the internet connection and try again.",
  unknown: "The sign-in service refused this.",
};

/** Safe to show: fixed text and, when the cause is unknown, the log's id. */
export function adminFailureText({ reason, ref }: AdminFailure): string {
  return reason === "unknown"
    ? `${REASON_TEXT.unknown} Reference: ${ref}.`
    : REASON_TEXT[reason];
}

/** Every text inside a request body: what must not reach the log. */
function textsIn(value: unknown): string[] {
  if (typeof value === "string") {
    return value ? [value] : [];
  }
  return value && typeof value === "object"
    ? Object.values(value).flatMap(textsIn)
    : [];
}

/** Neon's message without anything the request sent (password, email, name). */
export function redactSent(
  message: string,
  body: Record<string, unknown>,
): string {
  return textsIn(body)
    .sort((a, b) => b.length - a.length)
    .reduce((text, sent) => text.replaceAll(sent, "[hidden]"), message)
    .slice(0, 300);
}
