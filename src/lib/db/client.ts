"use client";

import { createBrowserClient } from "@supabase/ssr";
import type { SupabaseClient } from "@supabase/supabase-js";

import type { Database } from "@/lib/db/database.types";
import { getPublicEnv } from "@/lib/env";

export type BrowserDataClient = SupabaseClient<Database>;

export function dataApiBaseUrl(
  supabaseUrl: string,
  viaProxy = process.env.NEXT_PUBLIC_DATA_API_PROXY === "1",
  origin = typeof window === "undefined" ? "" : window.location.origin,
): string {
  return viaProxy && origin ? `${origin}/api/data` : supabaseUrl;
}

let client: BrowserDataClient | null = null;

/** Browser Supabase client using public URL and anon key. */
export function createClient(): BrowserDataClient {
  if (!client) {
    const env = getPublicEnv();
    client = createBrowserClient<Database>(
      env.NEXT_PUBLIC_SUPABASE_URL,
      env.NEXT_PUBLIC_SUPABASE_ANON_KEY,
    );
  }
  return client;
}

/** Drops the cached client, for sign-out. */
export function forgetToken(): void {
  client = null;
}

/** Returns the current Supabase access token if signed in. */
export async function currentToken(): Promise<string | null> {
  const { data } = await createClient().auth.getSession();
  return data.session?.access_token ?? null;
}
