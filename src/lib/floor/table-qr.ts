import QRCode from "qrcode";

import { dataUrlBytes, saveFile, type SavedFile } from "@/lib/files/save-file";
import { isPublicSite } from "@/lib/floor/public-site";

/** Printed QR size, including the quiet zone `margin` adds around the modules. */
export const TABLE_QR_PX = 1024;

/**
 * One stable public path per table. The token is the unguessable value stored
 * on the table row, not the table name, so one table's link cannot open another.
 */
export function tableOrderPath(token: string) {
  return `/t/${encodeURIComponent(token)}`;
}

/**
 * Absolute URL encoded in the QR. `NEXT_PUBLIC_APP_URL` is the production
 * origin. Without it, local dev uses the page's own origin and the QR must
 * not be printed.
 */
export function tableOrderUrl(
  token: string,
  pageOrigin?: string,
): { url: string; forPrint: boolean } {
  const configured = process.env.NEXT_PUBLIC_APP_URL?.trim().replace(/\/$/, "");
  if (configured && isPublicSite(configured)) {
    return { url: `${configured}${tableOrderPath(token)}`, forPrint: true };
  }
  const fallback = (pageOrigin ?? "http://localhost:3000").replace(/\/$/, "");
  return { url: `${fallback}${tableOrderPath(token)}`, forPrint: false };
}

/** Annamithra-T1-QR.png, or Annamithra-NA-4-Non-AC-Hall-QR.png with its room. */
export function qrDownloadName(
  restaurantName: string,
  tableCode: string,
  room?: string | null,
) {
  const restaurant =
    restaurantName.replace(/[^A-Za-z0-9]+/g, "") || "Restaurant";
  const part = (value: string) =>
    value
      .trim()
      .replace(/[^A-Za-z0-9_-]+/g, "-")
      .replace(/^-+|-+$/g, "");
  return [restaurant, part(tableCode) || "table", part(room ?? ""), "QR.png"]
    .filter(Boolean)
    .join("-");
}

export function tableQrPng(url: string) {
  return QRCode.toDataURL(url, {
    width: TABLE_QR_PX,
    margin: 2,
    errorCorrectionLevel: "M",
  });
}

/** Why a code that points at this computer is not handed out. */
export const QR_NOT_PUBLIC =
  "This QR would only work on this computer, so it was not saved. Set NEXT_PUBLIC_APP_URL to the public menu address, then try again.";

export function saveQrPng(
  dataUrl: string,
  fileName: string,
): Promise<SavedFile> {
  return saveFile(
    new Blob([dataUrlBytes(dataUrl)], { type: "image/png" }),
    fileName,
  );
}

/**
 * Prints one card: restaurant, table, room, QR, and the scan line. The room
 * is there because a card on a table of the other room shows wrong prices. It prints from
 * a hidden frame, because a pop-up is blocked in the desktop app.
 */
export function printQrCard(input: {
  restaurantName: string;
  tableName: string;
  room: string;
  qrDataUrl: string;
}): void {
  const restaurant = escapeHtml(input.restaurantName);
  const table = escapeHtml(input.tableName);
  const room = escapeHtml(input.room);
  const frame = document.createElement("iframe");
  frame.title = "QR card to print";
  frame.setAttribute("aria-hidden", "true");
  frame.style.cssText =
    "position:fixed;inset-inline-end:0;inset-block-end:0;inline-size:0;block-size:0;border:0";
  frame.srcdoc = `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <title>${restaurant} ${table} QR</title>
  <style>
    body { margin: 0; font-family: sans-serif; color: rgb(28, 28, 28); }
    .card { width: 90mm; margin: 12mm auto; text-align: center; }
    h1 { font-size: 18pt; margin: 0 0 4mm; }
    h2 { font-size: 28pt; margin: 0 0 1mm; }
    h3 { font-size: 16pt; margin: 0 0 6mm; }
    img { width: 64mm; height: 64mm; }
    p { font-size: 12pt; margin: 6mm 0 0; }
  </style>
</head>
<body>
  <div class="card">
    <h1>${restaurant}</h1>
    <h2>${table}</h2>
    <h3>${room}</h3>
    <img src="${escapeHtml(input.qrDataUrl)}" alt="QR code for ${table}" />
    <p>Scan to view menu &amp; order</p>
  </div>
</body>
</html>`;
  frame.addEventListener("load", () => {
    const view = frame.contentWindow;
    if (!view) {
      frame.remove();
      return;
    }
    view.addEventListener("afterprint", () => frame.remove());
    view.focus();
    view.print();
  });
  document.body.append(frame);
}

function escapeHtml(value: string) {
  return value
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}
