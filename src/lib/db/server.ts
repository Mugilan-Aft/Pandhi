import "server-only";

import { createServerClient } from "@supabase/ssr";
import type { SupabaseClient } from "@supabase/supabase-js";
import { cookies } from "next/headers";

import type { Database } from "@/lib/db/database.types";
import { createAdminClient } from "@/lib/db/admin";
import { getPublicEnv } from "@/lib/env";
import { snapshotFetch } from "@/lib/offline/snapshot";
import { till } from "@/lib/offline/till";

export type DataClient = SupabaseClient<Database>;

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
 * When auth is bypassed (no signed-in Supabase user), falls back to the
 * server-side service-role client so reads/writes do not fail as `anon`.
 */
export async function createClient(): Promise<DataClient> {
  const client = await createSupabaseServerClient();
  try {
    const {
      data: { user },
    } = await client.auth.getUser();
    if (!user) {
      return createAdminClient();
    }
  } catch {
    return createAdminClient();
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
