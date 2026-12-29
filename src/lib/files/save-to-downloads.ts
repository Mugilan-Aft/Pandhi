import { mkdir, stat, writeFile } from "node:fs/promises";
import path from "node:path";

/**
 * Saves an exported file into the Windows user's Downloads folder, on the
 * desktop till. WebView2 saves only the first download of a session (see
 * docs/desktop.md), so the local server writes the file instead. The folder
 * comes from the shell (POS_DOWNLOADS_DIR), never from the browser.
 */

export const MAX_FILE_BYTES = 25 * 1024 * 1024;

/** The kinds of file this app exports. Nothing that Windows would run. */
const EXTENSIONS = new Set([".png", ".zip", ".csv", ".json", ".xlsx"]);

const RESERVED = /^(con|prn|aux|nul|com\d|lpt\d)$/i;

export function downloadsDir(): string | null {
  return process.env.POS_DOWNLOADS_DIR?.trim() || null;
}

/** A plain file name with an allowed extension, or null. */
export function safeFileName(name: string): string | null {
  const cleaned = name
    .replace(/[\u0000-\u001f<>:"/\\|?*]+/g, "-")
    .replace(/[. ]+$/, "")
    .trim();
  const extension = path.extname(cleaned).toLowerCase();
  const stem = cleaned.slice(0, cleaned.length - extension.length).trim();
  if (
    !EXTENSIONS.has(extension) ||
    !stem ||
    stem.startsWith(".") ||
    RESERVED.test(stem) ||
    cleaned.length > 120
  ) {
    return null;
  }
  return `${stem}${extension}`;
}

/**
 * Explorer's argument that selects a saved file, or null unless it is exactly
 * the name of an exported file in Downloads. A safe name has no quote or slash.
 */
export async function revealArgument(
  name: string,
  dir: string,
): Promise<string | null> {
  if (safeFileName(name) !== name) {
    return null;
  }
  const file = path.join(dir, name);
  const found = await stat(file).catch(() => null);
  return found?.isFile() ? `/select,"${file}"` : null;
}

/** Writes the file, adding " (2)", " (3)"… rather than replacing one. */
export async function saveToDownloads(
  name: string,
  bytes: Uint8Array,
  dir: string,
): Promise<string> {
  const extension = path.extname(name);
  const stem = name.slice(0, name.length - extension.length);
  await mkdir(dir, { recursive: true });
  for (let copy = 1; copy <= 200; copy += 1) {
    const candidate = copy === 1 ? name : `${stem} (${copy})${extension}`;
    try {
      await writeFile(path.join(dir, candidate), bytes, { flag: "wx" });
      return candidate;
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "EEXIST") {
        throw error;
      }
    }
  }
  throw new Error("Too many copies of this file in Downloads.");
}
