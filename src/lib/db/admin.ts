import "server-only";

import { createClient, type SupabaseClient } from "@supabase/supabase-js";

import type { Database } from "@/lib/db/database.types";
import { getServerEnv } from "@/lib/env.server";

type AppFunctions = Database["app"]["Functions"];
type AppFunctionName = keyof AppFunctions & string;

export type AdminResult<T> =
  | { data: T; error: null }
  | { data: null; error: { message: string; code: string | null } };

let adminClient: SupabaseClient<Database> | null = null;

/**
 * Server-only Supabase client authenticated with SUPABASE_SERVICE_ROLE_KEY.
 * Bypasses RLS and has admin auth privileges; never expose to the browser.
 */
export function createAdminClient(): SupabaseClient<Database> {
  if (!adminClient) {
    const env = getServerEnv();
    adminClient = createClient<Database>(
      env.NEXT_PUBLIC_SUPABASE_URL,
      env.SUPABASE_SERVICE_ROLE_KEY,
      {
        auth: {
          autoRefreshToken: false,
          persistSession: false,
        },
      },
    );
  }
  return adminClient;
}

/**
 * Calls app.<name>(...) with the Supabase service_role client, for server code
 * that has no user session (public token RPCs, webhooks, cron jobs).
 */
export async function adminRpc<Name extends AppFunctionName>(
  name: Name,
  args: Record<string, unknown> = {},
): Promise<AdminResult<AppFunctions[Name]["Returns"]>> {
  try {
    const admin = createAdminClient();
    const { data, error } = await (
      admin.schema("app") as unknown as {
        rpc: (
          fn: string,
          params: Record<string, unknown>,
        ) => Promise<{
          data: unknown;
          error: { message: string; code?: string | null } | null;
        }>;
      }
    ).rpc(name, args);

    if (error) {
      return {
        data: null,
        error: {
          message: error.message,
          code: error.code ?? null,
        },
      };
    }

    return {
      data: data as AppFunctions[Name]["Returns"],
      error: null,
    };
  } catch (error) {
    const code =
      error &&
      typeof error === "object" &&
      "code" in error &&
      typeof error.code === "string"
        ? error.code
        : null;
    return {
      data: null,
      error: {
        message: error instanceof Error ? error.message : String(error),
        code,
      },
    };
  }
}
