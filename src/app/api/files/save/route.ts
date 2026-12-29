import { NextResponse } from "next/server";

import { currentStaff } from "@/lib/auth/dal";
import { dataProxyEnabled } from "@/lib/db/data-proxy";
import {
  downloadsDir,
  MAX_FILE_BYTES,
  safeFileName,
  saveToDownloads,
} from "@/lib/files/save-to-downloads";

const fail = (status: number, error: string) =>
  NextResponse.json({ error }, { status });

/**
 * Desktop till only: writes an exported file into the Windows user's
 * Downloads folder. Signed-in staff, export file types only, and the folder
 * is the shell's, so the browser chooses nothing but the file's name.
 */
export async function POST(request: Request): Promise<Response> {
  const dir = downloadsDir();
  if (!dataProxyEnabled() || !dir) {
    return fail(404, "Files are saved by the browser here.");
  }
  if (request.headers.get("sec-fetch-site") === "cross-site") {
    return fail(403, "Cross-site requests are not allowed.");
  }
  if (!(await currentStaff())) {
    return fail(401, "Sign in again to save files.");
  }
  let requested = "";
  try {
    requested = decodeURIComponent(request.headers.get("x-file-name") ?? "");
  } catch {
    // Left empty: refused below.
  }
  const name = safeFileName(requested);
  if (!name) {
    return fail(400, "This file name cannot be saved.");
  }
  if (Number(request.headers.get("content-length") ?? "0") > MAX_FILE_BYTES) {
    return fail(413, "This file is too large to save.");
  }
  const bytes = new Uint8Array(await request.arrayBuffer());
  if (bytes.length === 0 || bytes.length > MAX_FILE_BYTES) {
    return fail(bytes.length === 0 ? 400 : 413, "This file cannot be saved.");
  }
  try {
    return NextResponse.json({ name: await saveToDownloads(name, bytes, dir) });
  } catch (error) {
    const code = (error as NodeJS.ErrnoException).code;
    console.warn(`[files] could not save to Downloads: ${code ?? "error"}`);
    return fail(
      507,
      code === "ENOSPC"
        ? "The disk is full. Free some space and try again."
        : "The file could not be saved to Downloads.",
    );
  }
}
