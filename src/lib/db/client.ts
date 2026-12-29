"use client";

import { NeonPostgrestClient } from "@neon/postgrest-js";

import { tokenIsFresh } from "@/lib/auth/data-token";
import type { Database } from "@/lib/db/database.types";
import { getPublicEnv } from "@/lib/env";

export type BrowserDataClient = NeonPostgrestClient<Database, "public">;

let token: string | null = null;
let pending: Promise<string | null> | null = null;

async function readToken(path: string): Promise<string | null> {
  const response = await fetch(path, {
    credentials: "same-origin",
    cache: "no-store",
  });
  if (!response.ok) {
    return null;
  }
  const body: unknown = await response.json();
  return body &&
    typeof body === "object" &&
    "token" in body &&
    typeof body.token === "string"
    ? body.token
    : null;
}

/** The signed-in user's Neon Auth JWT (or the anonymous one), fetched through /api/auth and cached until it nears expiry. */
export async function currentToken(): Promise<string | null> {
  if (tokenIsFresh(token)) {
    return token;
  }
  pending ??= readToken("/api/auth/token")
    .then((user) => user ?? readToken("/api/auth/token/anonymous"))
    .catch(() => null)
    .finally(() => {
      pending = null;
    });
  token = await pending;
  return token;
}

/** Drops the cached JWT, for sign-out. */
export function forgetToken(): void {
  token = null;
}

let client: BrowserDataClient | null = null;

/**
 * Where the browser sends Data API requests. The desktop build goes through
 * the till's own server (/api/data), whose DNS fallback still reaches Neon
 * when Windows DNS does not; the web goes straight to Neon.
 */
export function dataApiBaseUrl(
  neonUrl: string,
  viaProxy = process.env.NEXT_PUBLIC_DATA_API_PROXY === "1",
  origin = typeof window === "undefined" ? "" : window.location.origin,
): string {
  return viaProxy && origin ? `${origin}/api/data` : neonUrl;
}

/** Browser Data API client. It sends only the user's JWT; no key or secret. */
export function createClient(): BrowserDataClient {
  client ??= new NeonPostgrestClient<Database, "public">({
    dataApiUrl: dataApiBaseUrl(getPublicEnv().NEXT_PUBLIC_NEON_DATA_API_URL),
    options: {
      global: {
        fetch: async (input, init) => {
          const requestHeaders = new Headers(init?.headers);
          const jwt = await currentToken();
          if (jwt && !requestHeaders.has("Authorization")) {
            requestHeaders.set("Authorization", `Bearer ${jwt}`);
          }
          return fetch(input, { ...init, headers: requestHeaders });
        },
      },
    },
  });
  return client;
}
