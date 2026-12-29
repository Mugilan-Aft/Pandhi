import { z } from "zod";

/** Browser-safe settings: Supabase URL and anon/publishable key. */
export const publicEnvSchema = z.object({
  NEXT_PUBLIC_SUPABASE_URL: z.url(),
  NEXT_PUBLIC_SUPABASE_ANON_KEY: z.string().min(1),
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
    NEXT_PUBLIC_SUPABASE_URL: source.NEXT_PUBLIC_SUPABASE_URL,
    NEXT_PUBLIC_SUPABASE_ANON_KEY: source.NEXT_PUBLIC_SUPABASE_ANON_KEY,
  });

  if (!parsed.success) {
    throw new Error(formatEnvError(parsed.error));
  }

  return parsed.data;
}

export function getPublicEnv(): PublicEnv {
  // Each name is spelled out so Next.js inlines it into browser bundles.
  return parsePublicEnv({
    NEXT_PUBLIC_SUPABASE_URL: process.env.NEXT_PUBLIC_SUPABASE_URL,
    NEXT_PUBLIC_SUPABASE_ANON_KEY: process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY,
  });
}

/** Public Supabase Storage base URL (`.../storage/v1/object/public`). */
export function getSupabaseStoragePublicUrl(): string {
  const base = getPublicEnv().NEXT_PUBLIC_SUPABASE_URL.replace(/\/$/, "");
  return `${base}/storage/v1/object/public`;
}
