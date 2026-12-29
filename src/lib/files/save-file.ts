/**
 * The one way this app gives a file to the user. In a browser it is an
 * ordinary download. On the desktop till the local server writes it into
 * Downloads, because WebView2 saves only the first download of a session.
 */

export type SavedFile = {
  error: string | null;
  message: string | null;
  /** The file's name in Downloads, when the till saved it there. */
  savedName?: string;
};

const FAILED = "The file could not be saved.";

async function saveOnTill(blob: Blob, fileName: string): Promise<SavedFile> {
  try {
    const response = await fetch("/api/files/save", {
      method: "POST",
      headers: {
        "content-type": "application/octet-stream",
        "x-file-name": encodeURIComponent(fileName),
      },
      body: blob,
    });
    const body = (await response.json().catch(() => null)) as {
      name?: string;
      error?: string;
    } | null;
    return response.ok && body?.name
      ? {
          error: null,
          message: `Saved ${body.name} to Downloads.`,
          savedName: body.name,
        }
      : { error: body?.error ?? FAILED, message: null };
  } catch {
    return { error: FAILED, message: null };
  }
}

/** Till only: opens Downloads with the file selected. Returns the problem. */
export async function showInFolder(name: string): Promise<string | null> {
  const failed = "Downloads could not be opened.";
  try {
    const response = await fetch("/api/files/show", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ name }),
    });
    if (response.ok) {
      return null;
    }
    const body = (await response.json().catch(() => null)) as {
      error?: string;
    } | null;
    return body?.error ?? failed;
  } catch {
    return failed;
  }
}

export async function saveFile(
  blob: Blob,
  fileName: string,
  onTill = process.env.NEXT_PUBLIC_DATA_API_PROXY === "1",
): Promise<SavedFile> {
  if (onTill) {
    return saveOnTill(blob, fileName);
  }
  const url = URL.createObjectURL(blob);
  const link = document.createElement("a");
  link.href = url;
  link.download = fileName;
  document.body.append(link);
  link.click();
  link.remove();
  // Revoking at once can cancel a download that has not started yet.
  setTimeout(() => URL.revokeObjectURL(url), 60_000);
  return { error: null, message: `Downloaded ${fileName}.` };
}

export function saveText(
  text: string,
  fileName: string,
  type: string,
): Promise<SavedFile> {
  return saveFile(new Blob([text], { type }), fileName);
}

export function saveJson(value: unknown, fileName: string): Promise<SavedFile> {
  return saveText(JSON.stringify(value, null, 2), fileName, "application/json");
}

/** The bytes of a base64 data: URL (a generated QR code, say). */
export function dataUrlBytes(dataUrl: string): Uint8Array<ArrayBuffer> {
  const binary = atob(dataUrl.slice(dataUrl.indexOf(",") + 1));
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}
