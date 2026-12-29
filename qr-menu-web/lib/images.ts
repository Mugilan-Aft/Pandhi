import { loadSharedEnv } from "@/lib/load-env";

/**
 * Resolve the object-storage origin. POS `.env` often sets
 * NEXT_PUBLIC_NEON_STORAGE_URL=$AWS_ENDPOINT_URL_S3 — Node and Vercel do
 * not expand that, so we expand $VARS here (same as the POS logo helper).
 */
let warned = false;

function storageBaseUrl(): string | null {
  loadSharedEnv();
  const raw = (process.env.NEXT_PUBLIC_NEON_STORAGE_URL ?? "").trim();
  const expanded = raw.replace(
    /\$([A-Z0-9_]+)/g,
    (_, key: string) => process.env[key] ?? "",
  );
  const candidate =
    (expanded && /^https?:\/\//i.test(expanded) ? expanded : "") ||
    (process.env.AWS_ENDPOINT_URL_S3 ?? "").trim() ||
    "";
  if (!candidate || !/^https?:\/\//i.test(candidate) || candidate.includes("$")) {
    if (!warned) {
      warned = true;
      console.error(
        "[photos] NEXT_PUBLIC_NEON_STORAGE_URL is missing or is not a full https:// address, so no dish photo can be shown.",
      );
    }
    return null;
  }
  return candidate.replace(/\/$/, "");
}

/** Public URL of a menu photo stored as a path in Neon object storage. */
export function menuImageUrl(imagePath: string | null): string | null {
  if (!imagePath) {
    return null;
  }
  if (imagePath.startsWith("https://") || imagePath.startsWith("http://")) {
    return imagePath;
  }
  const base = storageBaseUrl();
  if (!base) {
    return null;
  }
  // Paths are stored relative to the menu bucket (never include "menu/").
  const relative = imagePath.replace(/^menu\//, "");
  const encoded = relative
    .split("/")
    .map((part) => encodeURIComponent(part))
    .join("/");
  return `${base}/menu/${encoded}`;
}
