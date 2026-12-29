import type { StaffRole } from "@/lib/auth/nav";

/** `update_status` from the desktop shell (src-tauri/src/update.rs). */
export type UpdateStatus = {
  enabled: boolean;
  available: boolean;
  version: string | null;
  currentVersion: string;
  notes: string | null;
  mandatory: boolean;
  requiredSchema: number | null;
  liveSchema: number | null;
  compatible: boolean;
  installing: boolean;
};

/** Progress messages from `update_install`. */
export type UpdateProgress =
  | { phase: "downloading"; downloaded: number; total: number | null }
  | { phase: "installing" };

/** Work that an install would cut off. */
export type UpdateBlocker = "payment" | "printing" | "cart";

/** "Later" asks again after this long, per version. */
export const SNOOZE_MS = 24 * 60 * 60 * 1000;

export type Snooze = { version: string; until: number };

/** Only owners and managers install updates. */
export function canInstallUpdates(role: StaffRole): boolean {
  return role === "owner" || role === "manager";
}

export type UpdateView =
  | { kind: "none" }
  /** Owners and managers: the Update available dialog. */
  | { kind: "dialog"; version: string }
  /** Everyone else, for a mandatory release only. */
  | { kind: "ask-admin"; version: string };

export function updateView({
  role,
  status,
  snooze,
  now,
}: {
  role: StaffRole;
  status: UpdateStatus | null;
  snooze: Snooze | null;
  now: number;
}): UpdateView {
  if (
    !status?.enabled ||
    !status.available ||
    !status.compatible ||
    !status.version
  ) {
    return { kind: "none" };
  }
  if (!canInstallUpdates(role)) {
    return status.mandatory
      ? { kind: "ask-admin", version: status.version }
      : { kind: "none" };
  }
  if (
    !status.installing &&
    snooze?.version === status.version &&
    now < snooze.until
  ) {
    return { kind: "none" };
  }
  return { kind: "dialog", version: status.version };
}

/** Why "Update now" is disabled, in words; null when it may run. */
export function blockReason(blockers: readonly UpdateBlocker[]): string | null {
  const reasons: string[] = [];
  if (blockers.includes("payment")) {
    reasons.push("a payment is open");
  }
  if (blockers.includes("printing")) {
    reasons.push("a bill or KOT is printing");
  }
  if (blockers.includes("cart")) {
    reasons.push("your cart has items that are not billed yet");
  }
  if (reasons.length === 0) {
    return null;
  }
  const list =
    reasons.length === 1
      ? reasons[0]
      : `${reasons.slice(0, -1).join(", ")} and ${reasons.at(-1)}`;
  return `Update when the counter is free: ${list}. The app restarts during the update.`;
}

/** "12.4 of 38.0 MB", or "12.4 MB" when the size is unknown. */
export function progressText(progress: UpdateProgress): string {
  if (progress.phase === "installing") {
    return "Installing. The app closes and opens again on the new version.";
  }
  const mb = (bytes: number) => (bytes / (1024 * 1024)).toFixed(1);
  return progress.total
    ? `Downloading ${mb(progress.downloaded)} of ${mb(progress.total)} MB`
    : `Downloading ${mb(progress.downloaded)} MB`;
}

export function parseSnooze(raw: string | null): Snooze | null {
  if (!raw) {
    return null;
  }
  try {
    const value: unknown = JSON.parse(raw);
    if (
      typeof value === "object" &&
      value !== null &&
      "version" in value &&
      "until" in value &&
      typeof value.version === "string" &&
      typeof value.until === "number"
    ) {
      return { version: value.version, until: value.until };
    }
  } catch {
    // A damaged value just means no snooze.
  }
  return null;
}
