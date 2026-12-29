import { existsSync } from "node:fs";
import path from "node:path";

import { containsTamil } from "@/lib/pos/tamil-text";

const ESC = 0x1b;
const GS = 0x1d;

/** ~80 mm at 203 dpi ≈ 576 dots; leave a small margin. */
const RASTER_WIDTH_PX = 512;

function fontPath(weight: "regular" | "bold"): string {
  return path.join(
    process.cwd(),
    "assets",
    "fonts",
    weight === "bold"
      ? "NotoSansTamil-Bold.ttf"
      : "NotoSansTamil-Regular.ttf",
  );
}

function registerFace(
  GlobalFonts: { has: (n: string) => boolean; registerFromPath: (p: string, n: string) => void },
  faceName: string,
  fontFile: string,
) {
  if (!GlobalFonts.has(faceName)) {
    GlobalFonts.registerFromPath(fontFile, faceName);
  }
}

/**
 * Render Tamil (or mixed) text to ESC/POS GS v 0 raster bytes.
 * `text` may contain newlines for a multi-line block (address).
 * Returns null when the font is missing or canvas cannot render — callers
 * must fall back to ASCII / transliteration (never UTF-8 text).
 */
export async function renderTamilEscPosRaster(
  text: string,
  options: { fontSize?: number; bold?: boolean; compact?: boolean } = {},
): Promise<Buffer | null> {
  const lines = text
    .split(/\n/)
    .map((line) => line.replace(/\s+/g, " ").trim())
    .filter((line) => line.length > 0);
  if (lines.length === 0) {
    return null;
  }
  const joined = lines.join(" ");
  if (!containsTamil(joined)) {
    return null;
  }
  const wantBold = options.bold === true;
  const boldFile = fontPath("bold");
  const regularFile = fontPath("regular");
  const fontFile =
    wantBold && existsSync(boldFile) ? boldFile : regularFile;
  const faceName =
    wantBold && existsSync(boldFile) ? "NotoSansTamilBold" : "NotoSansTamil";
  if (!existsSync(fontFile)) {
    return null;
  }
  try {
    const { createCanvas, GlobalFonts } = await import("@napi-rs/canvas");
    registerFace(GlobalFonts, faceName, fontFile);
    const fontSize = options.fontSize ?? 28;
    const compact = options.compact === true;
    const measure = createCanvas(1, 1);
    const measureCtx = measure.getContext("2d");
    measureCtx.font = `${fontSize}px ${faceName}`;
    let maxTextWidth = 0;
    for (const line of lines) {
      maxTextWidth = Math.max(
        maxTextWidth,
        Math.ceil(measureCtx.measureText(line).width),
      );
    }
    const width = Math.min(RASTER_WIDTH_PX, Math.max(maxTextWidth + 16, 64));
    const widthAligned = Math.ceil(width / 8) * 8;
    // compact: tighter leading so shop name + address read as one header block
    const lineHeight = Math.ceil(fontSize * (compact ? 1.15 : 1.35));
    const pad = compact ? Math.ceil(fontSize * 0.08) : Math.ceil(fontSize * 0.25);
    const height = lineHeight * lines.length + pad;
    const canvas = createCanvas(widthAligned, height);
    const ctx = canvas.getContext("2d");
    ctx.fillStyle = "rgb(255, 255, 255)";
    ctx.fillRect(0, 0, widthAligned, height);
    ctx.fillStyle = "rgb(0, 0, 0)";
    ctx.font = `${fontSize}px ${faceName}`;
    ctx.textBaseline = "middle";
    lines.forEach((line, index) => {
      const textWidth = Math.ceil(ctx.measureText(line).width);
      const x = Math.max(0, Math.floor((widthAligned - textWidth) / 2));
      const y = Math.floor(lineHeight * (index + 0.5));
      ctx.fillText(line, x, y);
    });

    const image = ctx.getImageData(0, 0, widthAligned, height);
    // compact: no extra feed after the bitmap (next block sits closer)
    return Buffer.concat([
      Buffer.from([ESC, 0x61, 0x01]),
      renderRgbaToGsV0(image.data, widthAligned, height),
      ...(compact ? [] : [Buffer.from("\n")]),
    ]);
  } catch {
    return null;
  }
}

/** Pack RGBA into ESC/POS GS v 0 (normal density) bit image (no align). */
export function renderRgbaToGsV0(
  rgba: Uint8ClampedArray,
  width: number,
  height: number,
): Buffer {
  const bytesPerRow = Math.ceil(width / 8);
  const bitmap = Buffer.alloc(bytesPerRow * height);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const i = (y * width + x) * 4;
      const r = rgba[i] ?? 255;
      const g = rgba[i + 1] ?? 255;
      const b = rgba[i + 2] ?? 255;
      const dark = r + g + b < 500;
      if (dark) {
        const byteIndex = y * bytesPerRow + (x >> 3);
        bitmap[byteIndex] =
          (bitmap[byteIndex] ?? 0) | (0x80 >> (x & 7));
      }
    }
  }
  const xL = bytesPerRow & 0xff;
  const xH = (bytesPerRow >> 8) & 0xff;
  const yL = height & 0xff;
  const yH = (height >> 8) & 0xff;
  return Buffer.concat([
    Buffer.from([GS, 0x76, 0x30, 0x00, xL, xH, yL, yH]),
    bitmap,
  ]);
}
