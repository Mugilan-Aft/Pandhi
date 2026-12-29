import { z } from "zod";

/** Browser-safe settings: URLs only, never a key or secret. */
export const publicEnvSchema = z.object({
  NEXT_PUBLIC_NEON_DATA_API_URL: z.url(),
  NEXT_PUBLIC_NEON_REALTIME_URL: z.url(),
  /** Object Storage endpoint; public_read objects are served from it. */
  NEXT_PUBLIC_NEON_STORAGE_URL: z.url(),
});

export type PublicEnv = z.infer<typeof publicEnvSchema>;

export type EnvSource = Record<string, string | undefined>;

export function formatEnvError(error: z.ZodError): string {
  const names = error.issues.map(
    (issue) => issue.path.join(".") || "environment",
  );
  return `Missing or invalid environment: ${names.join(", ")}. Copy .env.example to .env.local and set every value.`;
}

export function parsePublicEnv(source: EnvSource): PublicEnv {
  const parsed = publicEnvSchema.safeParse({
    NEXT_PUBLIC_NEON_DATA_API_URL: source.NEXT_PUBLIC_NEON_DATA_API_URL,
    NEXT_PUBLIC_NEON_REALTIME_URL: source.NEXT_PUBLIC_NEON_REALTIME_URL,
    NEXT_PUBLIC_NEON_STORAGE_URL: source.NEXT_PUBLIC_NEON_STORAGE_URL,
  });

  if (!parsed.success) {
    throw new Error(formatEnvError(parsed.error));
  }

  return parsed.data;
}

export function getPublicEnv(): PublicEnv {
  // Each name is spelled out so Next.js inlines it into browser bundles.
  return parsePublicEnv({
    NEXT_PUBLIC_NEON_DATA_API_URL: process.env.NEXT_PUBLIC_NEON_DATA_API_URL,
    NEXT_PUBLIC_NEON_REALTIME_URL: process.env.NEXT_PUBLIC_NEON_REALTIME_URL,
    NEXT_PUBLIC_NEON_STORAGE_URL: process.env.NEXT_PUBLIC_NEON_STORAGE_URL,
  });
}
