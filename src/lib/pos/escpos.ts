/**
 * ESC/POS bytes for a fixed-width thermal slip.
 * Bold / size hierarchy matches the Brahmins reference; Tamil lines marked
 * @@TAMIL@@…@@/TAMIL@@ and logos marked @@LOGO@@…@@/LOGO@@ are sent as
 * GS v 0 rasters (never UTF-8 Tamil text).
 */

import { renderLogoEscPosRaster } from "@/lib/pos/logo-raster";
import { renderTamilEscPosRaster } from "@/lib/pos/tamil-raster";
import {
  TAMIL_FOOTER_FALLBACK,
  asciiShopName,
  parseLogoMarker,
  parseTamilMarker,
  type TamilRasterRole,
} from "@/lib/pos/tamil-text";

const TAMIL_SIZE: Record<
  TamilRasterRole,
  { fontSize: number; bold: boolean; compact?: boolean }
> = {
  shop: { fontSize: 40, bold: true, compact: true },
  /** Same small size as Step 10, true Bold weight (Noto Sans Tamil Bold). */
  small: { fontSize: 18, bold: true, compact: true },
  footer: { fontSize: 28, bold: false },
};

const ESC = 0x1b;
const GS = 0x1d;

const INIT = Buffer.from([ESC, 0x40]);
const FONT_A = Buffer.from([ESC, 0x4d, 0x00]);
const FONT_B = Buffer.from([ESC, 0x4d, 0x01]);
const ALIGN_LEFT = Buffer.from([ESC, 0x61, 0x00]);
const ALIGN_CENTER = Buffer.from([ESC, 0x61, 0x01]);
const BOLD_ON = Buffer.from([ESC, 0x45, 0x01]);
const BOLD_OFF = Buffer.from([ESC, 0x45, 0x00]);
const SIZE_NORMAL = Buffer.from([GS, 0x21, 0x00]);
/** Double-height + double-width (shop name + Grand Total). */
const SIZE_TITLE = Buffer.from([GS, 0x21, 0x11]);
const FEED = Buffer.from("\n\n\n\n\n\n");
const CUT = Buffer.from([GS, 0x56, 0x41, 0x10]);

export type EscPosLineKind =
  | "shop"
  | "header"
  | "token"
  | "itemHead"
  | "grand"
  | "rule"
  | "center"
  | "tamil"
  | "logo"
  | "body";

function isRule(line: string): boolean {
  return /^[-_=]{8,}$/.test(line.trim());
}

function lineBuf(text: string): Buffer {
  return Buffer.from(`${text}\n`, "ascii");
}

/**
 * Split the slip on the first rule so the shop header can use
 * ESC/POS centre-align.
 */
export function splitSlipHeader(text: string): {
  header: string[];
  body: string[];
} {
  const lines = text
    .replace(/\r\n/g, "\n")
    .replace(/\r/g, "\n")
    .trimEnd()
    .split("\n");
  const ruleAt = lines.findIndex(isRule);
  if (ruleAt < 0) {
    return { header: lines, body: [] };
  }
  return {
    header: lines.slice(0, ruleAt),
    body: lines.slice(ruleAt),
  };
}

export function classifySlipLines(text: string): EscPosLineKind[] {
  const lines = text
    .replace(/\r\n/g, "\n")
    .replace(/\r/g, "\n")
    .trimEnd()
    .split("\n");
  const firstRuleAt = lines.findIndex(isRule);
  let sawShop = false;
  return lines.map((line, index) => {
    const trimmed = line.trim();
    if (parseLogoMarker(trimmed)) {
      return "logo";
    }
    const tamil = parseTamilMarker(trimmed);
    if (tamil) {
      if (tamil.role === "shop") {
        sawShop = true;
      }
      return "tamil";
    }
    if (isRule(trimmed)) {
      return "rule";
    }
    if (trimmed.startsWith("Token No.:")) {
      return "token";
    }
    if (trimmed.startsWith("Bill No.:")) {
      return "token"; // bold, body size — full-width bill number line
    }
    if (
      trimmed.startsWith("Grand Total") ||
      trimmed.startsWith("Amount due") ||
      /^TOKEN \d/.test(trimmed)
    ) {
      return "grand";
    }
    if (/^Item\s+Qty/.test(trimmed)) {
      return "itemHead";
    }
    if (
      trimmed.startsWith("Payment:") ||
      trimmed.startsWith("FSSAI") ||
      trimmed.startsWith("Powered by") ||
      trimmed.startsWith("Thank") ||
      trimmed.startsWith("Nandri")
    ) {
      return "center";
    }
    if (firstRuleAt >= 0 && index < firstRuleAt) {
      if (
        trimmed.startsWith("GST-") ||
        trimmed.startsWith("Ph ") ||
        /^#?\d/.test(trimmed) ||
        /Lane|Road|Nagar|Bengaluru|Dist/i.test(trimmed)
      ) {
        return "header";
      }
      // Only the first plain header line is the shop title; address/legal stay body-size.
      if (!sawShop) {
        sawShop = true;
        return "shop";
      }
      return "header";
    }
    return "body";
  });
}

async function encodeLine(
  raw: string,
  kind: EscPosLineKind,
): Promise<Buffer[]> {
  const trimmed = raw.trimEnd();
  const logo = parseLogoMarker(trimmed.trim());
  if (logo) {
    const raster = await renderLogoEscPosRaster(logo.url);
    if (raster) {
      return [raster, ALIGN_LEFT, FONT_A];
    }
    return [];
  }

  const tamil = parseTamilMarker(trimmed.trim());
  if (tamil) {
    const size = TAMIL_SIZE[tamil.role];
    const raster = await renderTamilEscPosRaster(tamil.tamil, {
      fontSize: size.fontSize,
      bold: size.bold,
      compact: size.compact,
    });
    if (raster) {
      return [raster, ALIGN_LEFT, FONT_A];
    }
    if (tamil.role === "shop") {
      const ascii = asciiShopName(tamil.tamil);
      if (ascii) {
        return [
          ALIGN_CENTER,
          FONT_A,
          BOLD_ON,
          SIZE_TITLE,
          lineBuf(ascii.toUpperCase()),
          SIZE_NORMAL,
          BOLD_OFF,
        ];
      }
      return [];
    }
    if (tamil.role === "small") {
      // Never emit Tamil UTF-8; skip the line if raster failed (logo/name remain).
      return [];
    }
    return [ALIGN_CENTER, FONT_A, lineBuf(TAMIL_FOOTER_FALLBACK), ALIGN_LEFT];
  }

  switch (kind) {
    case "shop":
      return [
        ALIGN_CENTER,
        FONT_A,
        BOLD_ON,
        SIZE_TITLE,
        lineBuf(trimmed.trim()),
        SIZE_NORMAL,
        BOLD_OFF,
      ];
    case "header":
      return [ALIGN_CENTER, FONT_B, lineBuf(trimmed.trim()), FONT_A];
    case "token":
      return [ALIGN_LEFT, FONT_A, BOLD_ON, lineBuf(raw), BOLD_OFF];
    case "itemHead":
      return [ALIGN_LEFT, FONT_A, BOLD_ON, lineBuf(raw), BOLD_OFF];
    case "grand":
      return [
        ALIGN_LEFT,
        FONT_A,
        BOLD_ON,
        SIZE_TITLE,
        lineBuf(raw),
        SIZE_NORMAL,
        BOLD_OFF,
      ];
    case "rule":
      return [
        ALIGN_LEFT,
        FONT_A,
        lineBuf("-".repeat(Math.max(8, raw.trim().length))),
      ];
    case "center":
      return [ALIGN_CENTER, FONT_A, lineBuf(trimmed.trim()), ALIGN_LEFT];
    case "tamil":
      return [ALIGN_CENTER, FONT_A, lineBuf(TAMIL_FOOTER_FALLBACK), ALIGN_LEFT];
    case "logo":
      return [];
    default:
      return [ALIGN_LEFT, FONT_A, lineBuf(raw)];
  }
}

/** Initialise printer, print text with hierarchy, feed, cut. */
export async function buildEscPosSlip(text: string): Promise<Buffer> {
  const lines = text
    .replace(/\r\n/g, "\n")
    .replace(/\r/g, "\n")
    .trimEnd()
    .split("\n");
  const kinds = classifySlipLines(text);
  const parts: Buffer[] = [INIT, FONT_A, ALIGN_LEFT];

  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i] ?? "";
    const kind = kinds[i] ?? "body";
    const encoded = await encodeLine(raw, kind);
    parts.push(...encoded);
  }

  parts.push(FEED, CUT);
  return Buffer.concat(parts);
}

/** Sync wrapper for tests that only need ASCII classification / non-Tamil slips. */
export function buildEscPosSlipSync(text: string): Buffer {
  if (text.includes("@@TAMIL@@") || text.includes("@@LOGO@@")) {
    throw new Error("Use buildEscPosSlip for Tamil/logo slips");
  }
  const lines = text
    .replace(/\r\n/g, "\n")
    .replace(/\r/g, "\n")
    .trimEnd()
    .split("\n");
  const kinds = classifySlipLines(text);
  const parts: Buffer[] = [INIT, FONT_A, ALIGN_LEFT];
  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i] ?? "";
    const kind = kinds[i] ?? "body";
    if (kind === "shop") {
      parts.push(
        ALIGN_CENTER,
        FONT_A,
        BOLD_ON,
        SIZE_TITLE,
        lineBuf(raw.trim()),
        SIZE_NORMAL,
        BOLD_OFF,
      );
    } else if (kind === "header") {
      parts.push(ALIGN_CENTER, FONT_B, lineBuf(raw.trim()), FONT_A);
    } else if (kind === "token" || kind === "itemHead") {
      parts.push(ALIGN_LEFT, FONT_A, BOLD_ON, lineBuf(raw), BOLD_OFF);
    } else if (kind === "grand") {
      parts.push(
        ALIGN_LEFT,
        FONT_A,
        BOLD_ON,
        SIZE_TITLE,
        lineBuf(raw),
        SIZE_NORMAL,
        BOLD_OFF,
      );
    } else if (kind === "center") {
      parts.push(ALIGN_CENTER, FONT_A, lineBuf(raw.trim()), ALIGN_LEFT);
    } else if (kind === "rule") {
      parts.push(
        ALIGN_LEFT,
        FONT_A,
        lineBuf("-".repeat(Math.max(8, raw.trim().length))),
      );
    } else {
      parts.push(ALIGN_LEFT, FONT_A, lineBuf(raw));
    }
  }
  parts.push(FEED, CUT);
  return Buffer.concat(parts);
}
