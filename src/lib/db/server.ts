import "server-only";

import { createServerClient } from "@supabase/ssr";
import {
  createClient as createSupabaseClient,
  type SupabaseClient,
} from "@supabase/supabase-js";
import { cookies } from "next/headers";

import { SINGLE_LOGIN_COOKIE } from "@/lib/auth/single-login";
import type { Database } from "@/lib/db/database.types";
import { getPublicEnv } from "@/lib/env";
import { snapshotFetch } from "@/lib/offline/snapshot";
import { till } from "@/lib/offline/till";

export type DataClient = SupabaseClient<Database>;

let cachedBypassToken: { token: string; expiresAt: number } | null = null;

async function getBypassAccessToken(): Promise<string | null> {
  if (
    cachedBypassToken &&
    cachedBypassToken.expiresAt > Date.now() + 60_000
  ) {
    return cachedBypassToken.token;
  }
  const env = getPublicEnv();
  const client = createSupabaseClient<Database>(
    env.NEXT_PUBLIC_SUPABASE_URL,
    env.NEXT_PUBLIC_SUPABASE_ANON_KEY,
    { auth: { autoRefreshToken: false, persistSession: false } },
  );
  const { data } = await client.auth.signInWithPassword({
    email: "owner@local.dev",
    password: "TempOwnerPassword123!",
  });
  const token = data.session?.access_token ?? null;
  const expiresAt = (data.session?.expires_at ?? 0) * 1000;
  if (token) {
    cachedBypassToken = {
      token,
      expiresAt: expiresAt || Date.now() + 30 * 60_000,
    };
  }
  return token;
}

let cachedBypassClient: { client: DataClient; expiresAt: number } | null =
  null;

async function createBypassOwnerClient(): Promise<DataClient> {
  if (
    cachedBypassClient &&
    cachedBypassClient.expiresAt > Date.now() + 60_000
  ) {
    return cachedBypassClient.client;
  }
  const env = getPublicEnv();
  const token = await getBypassAccessToken();
  const client = createSupabaseClient<Database>(
    env.NEXT_PUBLIC_SUPABASE_URL,
    env.NEXT_PUBLIC_SUPABASE_ANON_KEY,
    {
      auth: { autoRefreshToken: false, persistSession: false },
      ...(token
        ? { global: { headers: { Authorization: `Bearer ${token}` } } }
        : {}),
    },
  );
  if (token && cachedBypassToken) {
    cachedBypassClient = { client, expiresAt: cachedBypassToken.expiresAt };
  }
  return client;
}

function createSupabaseServerClient(
  fetchFn?: typeof fetch,
): Promise<DataClient> {
  return (async () => {
    const cookieStore = await cookies();
    const env = getPublicEnv();
    return createServerClient<Database>(
      env.NEXT_PUBLIC_SUPABASE_URL,
      env.NEXT_PUBLIC_SUPABASE_ANON_KEY,
      {
        cookies: {
          getAll() {
            return cookieStore.getAll();
          },
          setAll(cookiesToSet) {
            try {
              cookiesToSet.forEach(({ name, value, options }) =>
                cookieStore.set(name, value, options),
              );
            } catch {
              // Called from a Server Component where setting cookies is a no-op;
              // proxy.ts refreshes cookies on the response.
            }
          },
        },
        ...(fetchFn ? { global: { fetch: fetchFn } } : {}),
      },
    );
  })();
}

/**
 * Supabase SSR client for Server Components, Server Actions and Route Handlers.
 * When auth is bypassed (no signed-in Supabase user), uses a cached owner
 * session JWT so Postgres RLS and `auth.uid()` RPCs see an active `owner`.
 */
export async function createClient(): Promise<DataClient> {
  const cookieStore = await cookies();
  if (cookieStore.get(SINGLE_LOGIN_COOKIE)?.value === "1") {
    return createBypassOwnerClient();
  }
  const client = await createSupabaseServerClient();
  try {
    const {
      data: { user },
    } = await client.auth.getUser();
    if (!user) {
      return createBypassOwnerClient();
    }
  } catch {
    return createBypassOwnerClient();
  }
  return client;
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
  return createSupabaseServerClient(
    snapshotFetch({
      vault,
      userId,
      isOffline: () => reachability.isOffline(),
      recheck: () => reachability.recheck(),
      fetchFn: (input, init) => fetch(input, { ...init, cache: "no-store" }),
    }),
  );
}
