import "server-only";

import { z } from "zod";

import { formatEnvError, publicEnvSchema, type EnvSource } from "@/lib/env";

/**
 * Server-only settings. `neon deploy` / `neon env pull` write every Neon
 * variable; NEON_AUTH_COOKIE_SECRET is the app's own secret.
 */
export const serverEnvSchema = publicEnvSchema.extend({
  /** Pooled Postgres connection (hostname has -pooler). */
  DATABASE_URL: z.string().min(1),
  NEON_AUTH_BASE_URL: z.url(),
  /** Signs Neon Auth's cached session cookie. 32+ characters. */
  NEON_AUTH_COOKIE_SECRET: z.string().min(32),
  NEON_REALTIME_SECRET: z.string().min(1),
  AWS_ACCESS_KEY_ID: z.string().min(1),
  AWS_SECRET_ACCESS_KEY: z.string().min(1),
  AWS_ENDPOINT_URL_S3: z.url(),
  AWS_REGION: z.string().min(1),
});

export type ServerEnv = z.infer<typeof serverEnvSchema>;

const serverKeys = Object.keys(serverEnvSchema.shape) as (keyof ServerEnv)[];

export function parseServerEnv(source: EnvSource): ServerEnv {
  const parsed = serverEnvSchema.safeParse(
    Object.fromEntries(serverKeys.map((key) => [key, source[key]])),
  );

  if (!parsed.success) {
    throw new Error(formatEnvError(parsed.error));
  }

  return parsed.data;
}

export function getServerEnv(): ServerEnv {
  return parseServerEnv(process.env);
}

const placeholderMark = "replace_me";

/** Production refuses the committed placeholders. Builds and local dev may use them. */
export function assertReadyToServe(
  env: ServerEnv,
  nodeEnv: string | undefined,
  phase: string | undefined,
): void {
  const placeholder = serverKeys.some((key) =>
    String(env[key]).includes(placeholderMark),
  );

  if (
    nodeEnv === "production" &&
    phase !== "phase-production-build" &&
    placeholder
  ) {
    throw new Error(
      "Refusing to start with placeholder environment values. Set .env.local from .env.example.",
    );
  }
}
