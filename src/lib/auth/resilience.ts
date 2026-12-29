import { jwtVerify } from "jose";

/**
 * Telling a network blip from a real sign-out.
 *
 * Neon Auth's middleware, and getSession, treat any failed upstream call
 * (timeout, DNS, reset, 5xx) as "no session". On a flaky connection that
 * logged cashiers out every few minutes. These helpers let the proxy and
 * the server pages keep a signed-in user signed in during a short outage,
 * and redirect to /login only when Neon Auth says the session is gone.
 */

export type SessionProbe =
  | { kind: "valid"; cause: string }
  | { kind: "invalid"; cause: string }
  | { kind: "transient"; cause: string };

/** Network failure codes from undici, Node and @neon/auth. */
const TRANSIENT_CODES = new Set([
  "NETWORK_ERROR",
  "NETWORK_DNS",
  "NETWORK_REFUSED",
  "NETWORK_TIMEOUT",
  "NETWORK_TLS",
  "NETWORK_RESET",
  "NETWORK_ABORT",
  "ENOTFOUND",
  "EAI_AGAIN",
  "ECONNREFUSED",
  "ECONNRESET",
  "ECONNABORTED",
  "EPIPE",
  "ETIMEDOUT",
  "UND_ERR_CONNECT_TIMEOUT",
  "UND_ERR_HEADERS_TIMEOUT",
  "UND_ERR_BODY_TIMEOUT",
  "UND_ERR_SOCKET",
  "AbortError",
  "TimeoutError",
]);

/** An HTTP status that says "try again", not "you are signed out". */
export function isTransientStatus(status: number): boolean {
  return status === 0 || status === 408 || status === 429 || status >= 500;
}

/** The code of an error and of any error in its cause chain. */
export function errorCodes(error: unknown): string[] {
  const codes: string[] = [];
  const seen = new Set<unknown>();
  let node: unknown = error;
  while (node && typeof node === "object" && !seen.has(node)) {
    seen.add(node);
    const record = node as { code?: unknown; name?: unknown; status?: unknown };
    if (typeof record.code === "string") {
      codes.push(record.code);
    }
    if (typeof record.name === "string") {
      codes.push(record.name);
    }
    if (typeof record.status === "number") {
      codes.push(`HTTP_${record.status}`);
    }
    node = (node as { cause?: unknown }).cause;
  }
  return codes;
}

/** True when an error is a network or server failure, not a sign-out. */
export function isTransientError(error: unknown): boolean {
  return errorCodes(error).some(
    (code) =>
      TRANSIENT_CODES.has(code) ||
      (code.startsWith("HTTP_") && isTransientStatus(Number(code.slice(5)))),
  );
}

/** A short label for the logs: the first code found, or the message. */
export function failureCause(error: unknown): string {
  const codes = errorCodes(error);
  if (codes.length > 0) {
    return codes.join(">");
  }
  return error instanceof Error ? error.message.slice(0, 80) : "unknown";
}

/** Asks Neon Auth whether this browser's session is still good. */
export async function probeSession(
  baseUrl: string,
  cookieHeader: string,
  origin: string,
  timeoutMs = 5000,
): Promise<SessionProbe> {
  try {
    const response = await fetch(`${baseUrl.replace(/\/$/, "")}/get-session`, {
      method: "GET",
      headers: { cookie: cookieHeader, origin },
      cache: "no-store",
      signal: AbortSignal.timeout(timeoutMs),
    });
    if (isTransientStatus(response.status)) {
      return { kind: "transient", cause: `HTTP_${response.status}` };
    }
    if (response.status === 401 || response.status === 403) {
      return { kind: "invalid", cause: `HTTP_${response.status}` };
    }
    const body: unknown = await response.json().catch(() => null);
    const session =
      body && typeof body === "object"
        ? (body as { session?: unknown }).session
        : null;
    return session
      ? { kind: "valid", cause: "upstream_ok" }
      : { kind: "invalid", cause: "session_not_found" };
  } catch (error) {
    return { kind: "transient", cause: failureCause(error) };
  }
}

/** What the till's network self-test found on the way to Neon. */
export type NetworkCause = "dns" | "tcp_443" | "tcp_5432" | "tls" | "ok";

export const DEGRADED_DESCRIPTION =
  "The sign-in service could not be reached for a moment. Your work is kept.";

const CAUSE_DESCRIPTIONS: Record<Exclude<NetworkCause, "ok">, string> = {
  dns: "This computer cannot look up the Neon servers (DNS). Check the internet connection or the network's DNS settings. Your work is kept.",
  tcp_443:
    "This network is blocking secure web connections (port 443) to Neon. Check the firewall or try another network. Your work is kept.",
  tcp_5432:
    "This network is blocking the database port (5432) to Neon. Ask for outgoing TCP port 5432 to be allowed. Your work is kept.",
  tls: "Secure connections to Neon are being interrupted (TLS). A firewall or antivirus may be inspecting traffic. Your work is kept.",
};

/**
 * The "Reconnecting" banner's description: the self-test's cause when it
 * found one, else the general text. Display only; it decides nothing about
 * the session.
 */
export function degradedDescription(
  cause: NetworkCause | null | undefined,
): string {
  return cause && cause !== "ok"
    ? CAUSE_DESCRIPTIONS[cause]
    : DEGRADED_DESCRIPTION;
}

export const SESSION_DATA_COOKIE = "__Secure-neon-auth.local.session_data";

/** How long Neon Auth keeps a session alive after its last use. */
export const SESSION_SECONDS = 7 * 24 * 60 * 60;

/**
 * How long a cached session may outlive its cache window in an outage: as
 * long as the session itself, whose own end is always checked too.
 */
export const OUTAGE_GRACE_SECONDS = SESSION_SECONDS;

function cookieValue(cookieHeader: string, name: string): string | null {
  for (const part of cookieHeader.split(";")) {
    const [key, ...rest] = part.trim().split("=");
    if (key === name) {
      return decodeURIComponent(rest.join("="));
    }
  }
  return null;
}

/**
 * The user in Neon Auth's signed session cache, accepted up to
 * OUTAGE_GRACE_SECONDS after the cache would normally be refreshed, and
 * never after the session itself expires. Used only when Neon Auth cannot
 * be reached, so a cashier is not signed out by a network blip.
 */
export async function readCachedSession(
  cookieHeader: string,
  secret: string,
  now: Date = new Date(),
  graceSeconds = OUTAGE_GRACE_SECONDS,
): Promise<{ id: string; email: string } | null> {
  const token = cookieValue(cookieHeader, SESSION_DATA_COOKIE);
  if (!token) {
    return null;
  }
  try {
    const { payload } = await jwtVerify(
      token,
      new TextEncoder().encode(secret),
      {
        algorithms: ["HS256"],
        clockTolerance: graceSeconds,
        currentDate: now,
      },
    );
    const session = payload.session as { expiresAt?: unknown } | undefined;
    const user = payload.user as { id?: unknown; email?: unknown } | undefined;
    const expiresAt =
      typeof session?.expiresAt === "string" ||
      typeof session?.expiresAt === "number"
        ? new Date(session.expiresAt)
        : null;
    if (
      !user ||
      typeof user.id !== "string" ||
      !expiresAt ||
      Number.isNaN(expiresAt.getTime()) ||
      expiresAt.getTime() <= now.getTime()
    ) {
      return null;
    }
    return {
      id: user.id,
      email: typeof user.email === "string" ? user.email : "",
    };
  } catch {
    return null;
  }
}
