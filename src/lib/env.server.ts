import "server-only";

import { z } from "zod";

import { formatEnvError, publicEnvSchema, type EnvSource } from "@/lib/env";

/**
 * Server-only settings. SUPABASE_SERVICE_ROLE_KEY must never be exposed to
 * the browser.
 */
export const serverEnvSchema = publicEnvSchema.extend({
  SUPABASE_SERVICE_ROLE_KEY: z.string().min(1),
  DATABASE_URL: z.string().min(1).optional(),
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
    String(env[key] ?? "").includes(placeholderMark),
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
