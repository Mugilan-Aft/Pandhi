/** Tamil Unicode block — used to detect footer/script that cannot go as plain ESC/POS text. */
const TAMIL_RE = /[\u0B80-\u0BFF]/;

/** When Tamil raster rendering is unavailable, print this instead of UTF-8 bytes. */
export const TAMIL_FOOTER_FALLBACK = "Nandri! Meendum Varugha!";

export function containsTamil(text: string): boolean {
  return TAMIL_RE.test(text);
}

/**
 * ASCII-only shop name for ESC/POS text runs.
 * Returns null when the POS name is Tamil-only — callers must raster it
 * (never invent "RESTAURANT" / never send Tamil UTF-8 as plain text).
 */
export function asciiShopName(name: string): string | null {
  const trimmed = name.replace(/\s+/g, " ").trim();
  if (!trimmed) {
    return null;
  }
  if (!containsTamil(trimmed) && !/[^\x20-\x7E]/.test(trimmed)) {
    return trimmed;
  }
  const ascii = trimmed.replace(/[^\x20-\x7E]/g, "").replace(/\s+/g, " ").trim();
  return ascii.length > 0 ? ascii : null;
}

/**
 * Display / HTML shop name from the POS profile (may include Tamil).
 * Do not send the result as plain ESC/POS text when it contains Tamil —
 * use {@link asciiShopName} or a Tamil raster marker instead.
 */
export function englishShopName(name: string): string {
  const ascii = asciiShopName(name);
  if (ascii) {
    return ascii;
  }
  const trimmed = name.replace(/\s+/g, " ").trim();
  return trimmed.length > 0 ? trimmed : "Shop";
}

export const LOGO_MARK_START = "@@LOGO@@";
export const LOGO_MARK_END = "@@/LOGO@@";

export function logoMarker(url: string): string {
  return `${LOGO_MARK_START}${url}${LOGO_MARK_END}`;
}

export function parseLogoMarker(line: string): { url: string } | null {
  if (!line.startsWith(LOGO_MARK_START) || !line.endsWith(LOGO_MARK_END)) {
    return null;
  }
  return {
    url: line.slice(LOGO_MARK_START.length, -LOGO_MARK_END.length),
  };
}

/**
 * Footer line for the plain-text slip / tests.
 * Tamil is replaced by the transliteration so samples and scrapes stay ASCII.
 * The ESC/POS builder rasters the original when markers are present.
 */
export function footerTextForSlip(footer: string): string {
  return containsTamil(footer) ? TAMIL_FOOTER_FALLBACK : footer;
}

/** Marker wrapping original Tamil so buildEscPosSlip can rasterize it. */
export const TAMIL_MARK_START = "@@TAMIL@@";
export const TAMIL_MARK_END = "@@/TAMIL@@";

/** shop = bold title; small = address/legal; footer = thank-you line. */
export type TamilRasterRole = "shop" | "small" | "footer";

/** Keeps multi-line Tamil blocks on one slip line (slip splits on \\n). */
const TAMIL_NL = "\u001e";

export function tamilMarker(
  text: string,
  role: TamilRasterRole = "footer",
): string {
  const safe = text.replace(/\r\n/g, "\n").replace(/\n/g, TAMIL_NL);
  if (role === "footer") {
    return `${TAMIL_MARK_START}${safe}${TAMIL_MARK_END}`;
  }
  // @@TAMIL:shop@@…@@/TAMIL@@ or @@TAMIL:small@@…@@/TAMIL@@
  return `@@TAMIL:${role}@@${safe}${TAMIL_MARK_END}`;
}

/** @deprecated Prefer {@link tamilMarker} with an explicit role. */
export function tamilFooterMarker(text: string): string {
  return tamilMarker(text, "footer");
}

export function parseTamilMarker(
  line: string,
): { tamil: string; role: TamilRasterRole } | null {
  if (!line.endsWith(TAMIL_MARK_END)) {
    return null;
  }
  const body = line.slice(0, -TAMIL_MARK_END.length);
  const decode = (raw: string) => raw.replaceAll(TAMIL_NL, "\n");
  if (body.startsWith("@@TAMIL:shop@@")) {
    return { role: "shop", tamil: decode(body.slice("@@TAMIL:shop@@".length)) };
  }
  if (body.startsWith("@@TAMIL:small@@")) {
    return {
      role: "small",
      tamil: decode(body.slice("@@TAMIL:small@@".length)),
    };
  }
  if (body.startsWith(TAMIL_MARK_START)) {
    return {
      role: "footer",
      tamil: decode(body.slice(TAMIL_MARK_START.length)),
    };
  }
  return null;
}
