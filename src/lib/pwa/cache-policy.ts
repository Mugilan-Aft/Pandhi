export const PRIVATE_ROUTE_PREFIXES = [
  "/pos",
  "/tables",
  "/admin",
  "/attendance",
  "/shifts",
  "/api",
] as const;

export const STATIC_CACHE_NAMES = {
  js: "static-js-assets",
  css: "static-style-assets",
  font: "static-font-assets",
  image: "static-image-assets",
} as const;

/** Cache names previously created by @serwist/turbopack defaultCache. */
export const LEGACY_DEFAULT_CACHE_NAMES = [
  "google-fonts-webfonts",
  "google-fonts-stylesheets",
  "static-font-assets",
  "static-image-assets",
  "next-static-js-assets",
  "next-image",
  "static-audio-assets",
  "static-video-assets",
  "static-js-assets",
  "static-style-assets",
  "next-data",
  "static-data-assets",
  "apis",
  "pages-rsc-prefetch",
  "pages-rsc",
  "pages",
  "others",
  "cross-origin",
] as const;

/** Private/dynamic caches that must never persist across SW upgrades. */
export const PURGE_ON_ACTIVATE_CACHE_NAMES = [
  "apis",
  "pages-rsc-prefetch",
  "pages-rsc",
  "pages",
  "others",
  "cross-origin",
  "next-data",
  "static-data-assets",
] as const;

const STATIC_PUBLIC_EXACT = new Set(["/offline", "/manifest.webmanifest"]);

export type RuntimeCacheKind =
  "network-only" | "static-js" | "static-css" | "static-font" | "static-image";

export function isPrivatePath(pathname: string): boolean {
  return PRIVATE_ROUTE_PREFIXES.some(
    (prefix) => pathname === prefix || pathname.startsWith(`${prefix}/`),
  );
}

export function isSafePrecacheUrl(rawUrl: string): boolean {
  try {
    const { pathname } = new URL(rawUrl, "https://app.local");
    if (isPrivatePath(pathname)) {
      return false;
    }
    if (STATIC_PUBLIC_EXACT.has(pathname)) {
      return true;
    }
    if (pathname.startsWith("/_next/static/")) {
      return true;
    }
    return /\.(?:m?js|css|woff2?|ttf|otf|eot|png|jpe?g|gif|svg|ico|webp|avif)$/i.test(
      pathname,
    );
  } catch {
    return false;
  }
}

export function classifyRuntimeCache(input: {
  method: string;
  sameOrigin: boolean;
  pathname: string;
  search?: string;
  destination?: string;
  mode?: string;
  rscHeader?: string | null;
  prefetchHeader?: string | null;
  stateTreeHeader?: string | null;
  acceptHeader?: string | null;
  contentTypeHeader?: string | null;
}): RuntimeCacheKind {
  if (input.method.toUpperCase() !== "GET") {
    return "network-only";
  }
  if (!input.sameOrigin) {
    return "network-only";
  }
  if (isPrivatePath(input.pathname)) {
    return "network-only";
  }
  if (
    input.destination === "document" ||
    input.mode === "navigate" ||
    input.acceptHeader?.includes("text/html") ||
    input.contentTypeHeader?.includes("text/html")
  ) {
    return "network-only";
  }
  if (
    input.rscHeader === "1" ||
    input.prefetchHeader === "1" ||
    input.stateTreeHeader != null ||
    input.pathname.startsWith("/_next/data/") ||
    Boolean(input.search && input.search.includes("_rsc="))
  ) {
    return "network-only";
  }
  if (
    input.destination === "font" ||
    /\.(?:woff2?|ttf|otf|eot)$/i.test(input.pathname)
  ) {
    return "static-font";
  }
  if (
    input.destination === "image" ||
    input.pathname.startsWith("/icons/") ||
    input.pathname.startsWith("/_next/image") ||
    /\.(?:png|jpe?g|gif|svg|ico|webp|avif)$/i.test(input.pathname)
  ) {
    return "static-image";
  }
  if (input.destination === "script" || /\.m?js$/i.test(input.pathname)) {
    return "static-js";
  }
  if (input.destination === "style" || /\.css$/i.test(input.pathname)) {
    return "static-css";
  }
  return "network-only";
}
