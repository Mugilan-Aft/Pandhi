import "server-only";

import { NeonPostgrestClient } from "@neon/postgrest-js";
import { cookies, headers } from "next/headers";
import { cache } from "react";

import {
  DATA_TOKEN_COOKIE,
  SESSION_COOKIE,
  requestDataToken,
  tokenIsFresh,
} from "@/lib/auth/data-token";
import type { Database } from "@/lib/db/database.types";
import { AuthUnavailableError } from "@/lib/auth/unavailable";
import { getPublicEnv } from "@/lib/env";
import { snapshotFetch } from "@/lib/offline/snapshot";
import { till } from "@/lib/offline/till";

export type DataClient = NeonPostgrestClient<Database, "public">;

let anonymousToken: string | null = null;

/**
 * The Data API needs a JWT on every request. Visitors without a session (the
 * customer QR menu, shared bill links) use Neon Auth's anonymous token, whose
 * `anonymous` role is granted only the public RPCs. It names no user, so one
 * token is shared until it nears expiry.
 */
async function anonymousDataToken(baseUrl: string, origin: string) {
  if (tokenIsFresh(anonymousToken)) {
    return anonymousToken;
  }
  try {
    const response = await fetch(
      `${baseUrl.replace(/\/$/, "")}/token/anonymous`,
      {
        headers: { origin },
        cache: "no-store",
      },
    );
    const body: unknown = response.ok ? await response.json() : null;
    anonymousToken =
      body &&
      typeof body === "object" &&
      "token" in body &&
      typeof body.token === "string"
        ? body.token
        : null;
  } catch {
    anonymousToken = null;
  }
  return anonymousToken;
}

/**
 * The signed-in user's JWT for this request: the proxy's cookie when it is
 * still fresh, else one fetched from Neon Auth. Read once per request.
 */
const currentDataToken = cache(async (): Promise<string | null> => {
  const cookieStore = await cookies();
  const cached = cookieStore.get(DATA_TOKEN_COOKIE)?.value;
  if (tokenIsFresh(cached)) {
    return cached ?? null;
  }
  const baseUrl = process.env.NEON_AUTH_BASE_URL;
  if (!baseUrl) {
    return null;
  }
  const headerStore = await headers();
  const origin =
    headerStore.get("origin") ??
    `${headerStore.get("x-forwarded-proto") ?? "https"}://${headerStore.get("host") ?? "localhost"}`;
  if (cookieStore.has(SESSION_COOKIE)) {
    const cookieHeader = cookieStore
      .getAll()
      .map((cookie) => `${cookie.name}=${cookie.value}`)
      .join("; ");
    let result = await requestDataToken(baseUrl, cookieHeader, origin);
    if (result.reason === "unreachable") {
      result = await requestDataToken(baseUrl, cookieHeader, origin);
    }
    if (result.token !== null) {
      return result.token;
    }
    if (result.reason === "unreachable") {
      // A signed-in user's reads must not quietly run as `anonymous`: RLS
      // would return empty lists (an empty POS menu) or refuse RPCs ("not
      // allowed for your role"). Show "Reconnecting..." and retry instead.
      throw new AuthUnavailableError("data_token_unreachable");
    }
  }
  return anonymousDataToken(baseUrl, origin);
});

/**
 * Data API (PostgREST-compatible) client for Server Components, Server
 * Actions and Route Handlers. Requests carry the user's Neon Auth JWT, so
 * Postgres RLS sees auth.uid(); without a session they run as `anonymous`.
 */
export async function createClient(): Promise<DataClient> {
  return clientWith(authorizedFetch(await currentDataToken()));
}

function authorizedFetch(token: string | null): typeof fetch {
  return (input, init) => {
    const requestHeaders = new Headers(init?.headers);
    if (token && !requestHeaders.has("Authorization")) {
      requestHeaders.set("Authorization", `Bearer ${token}`);
    }
    return fetch(input, {
      ...init,
      headers: requestHeaders,
      cache: "no-store",
    });
  };
}

function clientWith(fetchFn: typeof fetch): DataClient {
  return new NeonPostgrestClient<Database, "public">({
    dataApiUrl: getPublicEnv().NEXT_PUBLIC_NEON_DATA_API_URL,
    options: { global: { fetch: fetchFn } },
  });
}

/**
 * For the POS page and its frame: reads only. On the desktop till every
 * answer is kept, encrypted, and used again when there is no internet
 * (docs/desktop-offline.md). Elsewhere it is an ordinary client.
 */
export async function createReadClient(userId: string): Promise<DataClient> {
  const current = till();
  if (!current) {
    return createClient();
  }
  const { vault, reachability } = current;
  let token: string | null = null;
  if (!(await reachability.isOffline())) {
    try {
      token = await currentDataToken();
    } catch (error) {
      if (!(await reachability.recheck())) {
        throw error;
      }
    }
  }
  return clientWith(
    snapshotFetch({
      vault,
      userId,
      isOffline: () => reachability.isOffline(),
      recheck: () => reachability.recheck(),
      fetchFn: authorizedFetch(token),
    }),
  );
}
