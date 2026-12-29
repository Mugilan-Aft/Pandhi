/**
 * The Data API and Realtime routes verify Neon Auth JWTs (about 15 minutes
 * long). The proxy keeps the current user's JWT in an httpOnly cookie so a
 * page render does not fetch a new one per query.
 */
export const DATA_TOKEN_COOKIE = "pos-data-jwt";

/** Neon Auth's session cookie. Present while a user is signed in. */
export const SESSION_COOKIE = "__Secure-neon-auth.session_token";

const REFRESH_MARGIN_SECONDS = 60;

export function tokenExpiry(token: string | undefined | null): number | null {
  if (!token) {
    return null;
  }
  const payload = token.split(".")[1];
  if (!payload) {
    return null;
  }
  try {
    const json: unknown = JSON.parse(
      atob(payload.replace(/-/g, "+").replace(/_/g, "/")),
    );
    if (json && typeof json === "object" && "exp" in json) {
      const exp = (json as { exp: unknown }).exp;
      return typeof exp === "number" ? exp : null;
    }
    return null;
  } catch {
    return null;
  }
}

/** True while the token has more than a minute left. */
export function tokenIsFresh(
  token: string | undefined | null,
  nowSeconds = Math.floor(Date.now() / 1000),
): boolean {
  const exp = tokenExpiry(token);
  return exp !== null && exp - REFRESH_MARGIN_SECONDS > nowSeconds;
}

/** Seconds the cookie may live: until a minute before the token expires. */
export function tokenCookieMaxAge(
  token: string,
  nowSeconds = Math.floor(Date.now() / 1000),
): number {
  const exp = tokenExpiry(token) ?? nowSeconds;
  return Math.max(0, exp - REFRESH_MARGIN_SECONDS - nowSeconds);
}

/** Asks Neon Auth for a JWT for the session in `cookieHeader`. */
export async function fetchDataToken(
  baseUrl: string,
  cookieHeader: string,
  origin: string,
): Promise<string | null> {
  return (await requestDataToken(baseUrl, cookieHeader, origin)).token;
}

/**
 * The token, or why there is none: "signed_out" when Neon Auth answered that
 * the session is not valid (401/403), "unreachable" when it could not be
 * reached or failed (network error, 5xx, a body without a token).
 */
export type DataTokenResult =
  | { token: string; reason: null }
  | { token: null; reason: "signed_out" | "unreachable" };

export async function requestDataToken(
  baseUrl: string,
  cookieHeader: string,
  origin: string,
): Promise<DataTokenResult> {
  try {
    const response = await fetch(`${baseUrl.replace(/\/$/, "")}/token`, {
      headers: { cookie: cookieHeader, origin },
      cache: "no-store",
    });
    if (!response.ok) {
      return {
        token: null,
        reason: response.status >= 500 ? "unreachable" : "signed_out",
      };
    }
    const body: unknown = await response.json();
    if (body && typeof body === "object" && "token" in body) {
      const token = (body as { token: unknown }).token;
      if (typeof token === "string" && token.length > 0) {
        return { token, reason: null };
      }
    }
    return { token: null, reason: "unreachable" };
  } catch {
    return { token: null, reason: "unreachable" };
  }
}
