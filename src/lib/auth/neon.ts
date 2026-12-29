import "server-only";

import { createNeonAuth } from "@neon/auth/next/server";

type NeonAuth = ReturnType<typeof createNeonAuth>;

let instance: NeonAuth | null = null;

/**
 * Neon Auth (Managed Better Auth) for Server Components, Server Actions,
 * Route Handlers and the proxy. Created on first use so a build without
 * secrets can still import this module.
 */
export function getAuth(): NeonAuth {
  if (!instance) {
    const baseUrl = process.env.NEON_AUTH_BASE_URL;
    const secret = process.env.NEON_AUTH_COOKIE_SECRET;
    if (!baseUrl || !secret) {
      throw new Error(
        "Missing or invalid environment: NEON_AUTH_BASE_URL, NEON_AUTH_COOKIE_SECRET. Copy .env.example to .env.local and set every value.",
      );
    }
    instance = createNeonAuth({ baseUrl, cookies: { secret } });
  }
  return instance;
}
