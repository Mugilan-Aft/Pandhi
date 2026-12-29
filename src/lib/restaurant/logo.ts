import { browserStorageBase } from "@/lib/storage/public-proxy";

/**
 * Shop logo rules, shared by the browser (before upload) and the server
 * (after upload). Pure functions so each rule is tested without a browser.
 */

export const LOGO_TYPES = ["image/png", "image/jpeg", "image/webp"] as const;
export type LogoType = (typeof LOGO_TYPES)[number];

/** 1 MB. */
export const LOGO_MAX_BYTES = 1024 * 1024;
/** Smaller logos print and display blurred. */
export const LOGO_MIN_SIDE = 128;

export const LOGO_HINT = "PNG, JPG or WebP, up to 1 MB, square works best.";

export function isLogoType(type: string): type is LogoType {
  return (LOGO_TYPES as readonly string[]).includes(type);
}

/** Type and size, which the browser knows before reading the file. */
export function logoFileError(file: {
  type: string;
  size: number;
}): string | null {
  if (!isLogoType(file.type)) {
    return "Use a PNG, JPG or WebP image. SVG is not accepted.";
  }
  if (file.size > LOGO_MAX_BYTES) {
    return "The logo must be 1 MB or smaller.";
  }
  if (file.size === 0) {
    return "That file is empty.";
  }
  return null;
}

export function logoSizeError(size: {
  width: number;
  height: number;
}): string | null {
  if (size.width < LOGO_MIN_SIDE || size.height < LOGO_MIN_SIDE) {
    return `Use an image at least ${LOGO_MIN_SIDE} × ${LOGO_MIN_SIDE} pixels.`;
  }
  return null;
}

/** The largest centred square inside an image, for the crop. */
export function squareCrop(size: { width: number; height: number }): {
  x: number;
  y: number;
  side: number;
} {
  const side = Math.min(size.width, size.height);
  return {
    x: Math.floor((size.width - side) / 2),
    y: Math.floor((size.height - side) / 2),
    side,
  };
}

const readU16BE = (b: Uint8Array, at: number) => (b[at]! << 8) | b[at + 1]!;
const readU32BE = (b: Uint8Array, at: number) =>
  ((b[at]! << 24) >>> 0) + (b[at + 1]! << 16) + (b[at + 2]! << 8) + b[at + 3]!;
const readU16LE = (b: Uint8Array, at: number) => b[at]! | (b[at + 1]! << 8);
const readU24LE = (b: Uint8Array, at: number) =>
  b[at]! | (b[at + 1]! << 8) | (b[at + 2]! << 16);

/**
 * Width and height from a PNG, JPEG or WebP header, or null when the bytes
 * are not one of those. Lets the server check the size without an image
 * library.
 */
export function imageSize(
  bytes: Uint8Array,
): { width: number; height: number } | null {
  // PNG: signature, then the IHDR chunk.
  if (
    bytes.length >= 24 &&
    bytes[0] === 0x89 &&
    bytes[1] === 0x50 &&
    bytes[2] === 0x4e &&
    bytes[3] === 0x47
  ) {
    return { width: readU32BE(bytes, 16), height: readU32BE(bytes, 20) };
  }
  // JPEG: walk the segments to a start-of-frame marker.
  if (bytes.length >= 4 && bytes[0] === 0xff && bytes[1] === 0xd8) {
    let at = 2;
    while (at + 9 < bytes.length) {
      if (bytes[at] !== 0xff) {
        at += 1;
        continue;
      }
      const marker = bytes[at + 1]!;
      if (
        marker === 0xd8 ||
        marker === 0x01 ||
        (marker >= 0xd0 && marker <= 0xd7)
      ) {
        at += 2;
        continue;
      }
      const length = readU16BE(bytes, at + 2);
      const isFrame =
        marker >= 0xc0 &&
        marker <= 0xcf &&
        marker !== 0xc4 &&
        marker !== 0xc8 &&
        marker !== 0xcc;
      if (isFrame) {
        return {
          height: readU16BE(bytes, at + 5),
          width: readU16BE(bytes, at + 7),
        };
      }
      at += 2 + length;
    }
    return null;
  }
  // WebP: RIFF....WEBP, then a VP8, VP8L or VP8X chunk.
  if (
    bytes.length >= 30 &&
    bytes[0] === 0x52 &&
    bytes[1] === 0x49 &&
    bytes[2] === 0x46 &&
    bytes[3] === 0x46 &&
    bytes[8] === 0x57 &&
    bytes[9] === 0x45 &&
    bytes[10] === 0x42 &&
    bytes[11] === 0x50
  ) {
    const chunk = String.fromCharCode(
      bytes[12]!,
      bytes[13]!,
      bytes[14]!,
      bytes[15]!,
    );
    if (chunk === "VP8 ") {
      return {
        width: readU16LE(bytes, 26) & 0x3fff,
        height: readU16LE(bytes, 28) & 0x3fff,
      };
    }
    if (chunk === "VP8L") {
      const b0 = bytes[21]!;
      const b1 = bytes[22]!;
      const b2 = bytes[23]!;
      const b3 = bytes[24]!;
      return {
        width: 1 + (((b1 & 0x3f) << 8) | b0),
        height: 1 + (((b3 & 0x0f) << 10) | (b2 << 2) | ((b1 & 0xc0) >> 6)),
      };
    }
    if (chunk === "VP8X") {
      return {
        width: 1 + readU24LE(bytes, 24),
        height: 1 + readU24LE(bytes, 27),
      };
    }
  }
  return null;
}

/** Which of the accepted formats the bytes really are. */
export function sniffLogoType(bytes: Uint8Array): LogoType | null {
  if (bytes[0] === 0x89 && bytes[1] === 0x50) {
    return "image/png";
  }
  if (bytes[0] === 0xff && bytes[1] === 0xd8) {
    return "image/jpeg";
  }
  if (bytes[0] === 0x52 && bytes[8] === 0x57) {
    return "image/webp";
  }
  return null;
}

export function logoExtension(type: LogoType): "png" | "jpg" | "webp" {
  return type === "image/png" ? "png" : type === "image/webp" ? "webp" : "jpg";
}

/** A new file name every time, so browsers never show a cached old logo. */
export function logoKey(
  restaurantId: string,
  now: number,
  type: LogoType,
): string {
  return `${restaurantId}/logo-${now}.${logoExtension(type)}`;
}

const STORED_LOGO = /^[0-9a-f-]{36}\/logo-\d{10,16}\.(png|jpg|webp)$/;

/** True for a logo uploaded to storage (not a built-in placeholder). */
export function isStoredLogo(path: string | null | undefined): path is string {
  return typeof path === "string" && STORED_LOGO.test(path);
}

/**
 * Resolve the object-storage base URL. `.env` may use `$AWS_ENDPOINT_URL_S3`
 * as NEXT_PUBLIC_NEON_STORAGE_URL; Node/Next do not expand that by default.
 */
export function resolveStorageBaseUrl(
  storageUrl: string | undefined = process.env.NEXT_PUBLIC_NEON_STORAGE_URL,
): string | null {
  const raw = (storageUrl ?? "").trim();
  const expanded = raw
    ? raw.replace(/\$([A-Z0-9_]+)/g, (_, key: string) => process.env[key] ?? "")
    : "";
  const candidate =
    (expanded && /^https?:\/\//i.test(expanded) ? expanded : "") ||
    (process.env.AWS_ENDPOINT_URL_S3 ?? "").trim() ||
    (process.env.NEXT_PUBLIC_NEON_STORAGE_URL ?? "").trim();
  if (
    !candidate ||
    !/^https?:\/\//i.test(candidate) ||
    candidate.includes("$")
  ) {
    return null;
  }
  return candidate.replace(/\/$/, "");
}

/**
 * The public address of an uploaded logo, or null for none. The old
 * built-in placeholders (brand/*.svg) count as no logo, so the first
 * letter of the name shows instead. Without `storageUrl` it is the address
 * the browser should use, which on the desktop till is its own server.
 */
export function logoUrl(
  path: string | null | undefined,
  storageUrl?: string,
): string | null {
  const base =
    storageUrl === undefined
      ? browserStorageBase(resolveStorageBaseUrl() ?? undefined)
      : resolveStorageBaseUrl(storageUrl);
  if (!isStoredLogo(path) || !base) {
    return null;
  }
  return `${base}/menu/${path}`;
}

/** The tile shown when there is no logo: the name's first letter. */
export function logoInitial(name: string): string {
  const first = [...name.trim()][0];
  return first ? first.toUpperCase() : "?";
}
