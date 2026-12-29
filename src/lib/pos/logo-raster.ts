/**
 * ESC/POS GS v 0 raster for the restaurant logo on the bill.
 * Fetches only URLs under the configured Neon storage base.
 */

import { renderRgbaToGsV0 } from "@/lib/pos/tamil-raster";
import { resolveStorageBaseUrl } from "@/lib/restaurant/logo";

const ESC = 0x1b;

/** Printed logo width on an 80 mm roll (~203 dpi). */
const LOGO_WIDTH_PX = 256;

function allowedLogoUrl(url: string): boolean {
  const base = resolveStorageBaseUrl();
  if (!base) {
    return false;
  }
  try {
    const parsed = new URL(url);
    const allowed = new URL(base);
    return (
      parsed.origin === allowed.origin &&
      parsed.pathname.startsWith(
        `${allowed.pathname.replace(/\/$/, "")}/menu/`,
      )
    );
  } catch {
    return false;
  }
}

/**
 * Download the shop logo and return ESC/POS raster bytes, or null when
 * fetch/canvas fails (bill still prints without a logo).
 */
export async function renderLogoEscPosRaster(
  logoUrl: string,
): Promise<Buffer | null> {
  const trimmed = logoUrl.trim();
  if (!trimmed || !allowedLogoUrl(trimmed)) {
    return null;
  }
  try {
    const res = await fetch(trimmed);
    if (!res.ok) {
      return null;
    }
    const bytes = Buffer.from(await res.arrayBuffer());
    if (bytes.length === 0 || bytes.length > 1_500_000) {
      return null;
    }
    const { createCanvas, loadImage } = await import("@napi-rs/canvas");
    const image = await loadImage(bytes);
    const srcW = image.width;
    const srcH = image.height;
    if (srcW < 1 || srcH < 1) {
      return null;
    }
    const side = Math.min(srcW, srcH);
    const sx = Math.floor((srcW - side) / 2);
    const sy = Math.floor((srcH - side) / 2);
    const width = LOGO_WIDTH_PX;
    const widthAligned = Math.ceil(width / 8) * 8;
    const height = widthAligned;
    const canvas = createCanvas(widthAligned, height);
    const ctx = canvas.getContext("2d");
    ctx.fillStyle = "rgb(255, 255, 255)";
    ctx.fillRect(0, 0, widthAligned, height);
    ctx.drawImage(image, sx, sy, side, side, 0, 0, widthAligned, height);
    // Thermal printers are 1-bit: boost contrast before thresholding.
    const imageData = ctx.getImageData(0, 0, widthAligned, height);
    const data = imageData.data;
    for (let i = 0; i < data.length; i += 4) {
      const r = data[i] ?? 255;
      const g = data[i + 1] ?? 255;
      const b = data[i + 2] ?? 255;
      const gray = 0.299 * r + 0.587 * g + 0.114 * b;
      const v = gray < 160 ? 0 : 255;
      data[i] = v;
      data[i + 1] = v;
      data[i + 2] = v;
    }
    const raster = renderRgbaToGsV0(data, widthAligned, height);
    return Buffer.concat([
      Buffer.from([ESC, 0x61, 0x01]),
      raster,
      Buffer.from("\n"),
    ]);
  } catch {
    return null;
  }
}
