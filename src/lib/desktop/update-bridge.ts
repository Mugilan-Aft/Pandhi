import { Channel, invoke, isTauri } from "@tauri-apps/api/core";

import type { UpdateProgress, UpdateStatus } from "@/lib/desktop/update-policy";

/**
 * The till page's only calls into the desktop shell (docs/desktop-updates.md).
 * In a browser (the web build) there is no shell: every call is a no-op.
 */
export function hasDesktopShell(): boolean {
  return typeof window !== "undefined" && isTauri();
}

/** The shell's update status, or null in a browser or on any failure. */
export async function readUpdateStatus(): Promise<UpdateStatus | null> {
  if (!hasDesktopShell()) {
    return null;
  }
  try {
    return await invoke<UpdateStatus>("update_status");
  } catch {
    return null;
  }
}

/**
 * Downloads and installs the waiting update. On success the app closes and
 * restarts on the new version, so this only returns on failure (an error
 * message for the dialog).
 */
export async function installUpdate(
  onProgress: (progress: UpdateProgress) => void,
): Promise<string> {
  if (!hasDesktopShell()) {
    return "Updates are installed from the desktop app.";
  }
  const channel = new Channel<UpdateProgress>(onProgress);
  try {
    await invoke("update_install", { onProgress: channel });
    return "The update did not start. Try again.";
  } catch (error) {
    return typeof error === "string" && error
      ? error
      : "The update could not be installed. Try again later.";
  }
}
