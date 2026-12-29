import { createHash } from "node:crypto";

import type { StaffRole } from "@/lib/auth/nav";
import type { Vault } from "@/lib/offline/vault";

/**
 * Who was signed in on this till at the last online check, and whether that
 * still counts without internet (docs/desktop-offline.md).
 */

export type OfflineStaff = {
  userId: string;
  email: string;
  restaurantId: string;
  role: StaffRole;
  displayName: string | null;
};

type StaffRecord = {
  staff: OfflineStaff;
  /** Hash of the session cookie that was verified. */
  session: string;
  verifiedAt: number;
  /** The latest time this till has seen, to notice a clock moved back. */
  lastSeenAt: number;
};

const FILE = "staff";
export const OFFLINE_MAX_MS = 7 * 24 * 60 * 60 * 1000;
const CLOCK_SLACK_MS = 5 * 60 * 1000;
const REWRITE_MS = 60_000;

export function sessionFingerprint(sessionCookie: string): string {
  return createHash("sha256")
    .update(`annamithra-session:${sessionCookie}`)
    .digest("hex");
}

/** After a successful online check. Rewritten at most once a minute. */
export async function rememberStaff(
  vault: Vault,
  sessionCookie: string,
  staff: OfflineStaff,
  now = Date.now(),
): Promise<void> {
  const session = sessionFingerprint(sessionCookie);
  const old = await vault.read<StaffRecord>(FILE);
  if (
    old?.session === session &&
    JSON.stringify(old.staff) === JSON.stringify(staff) &&
    now >= old.verifiedAt &&
    now - old.verifiedAt < REWRITE_MS
  ) {
    return;
  }
  const next: StaffRecord = {
    staff,
    session,
    verifiedAt: now,
    lastSeenAt: now,
  };
  await vault.write(FILE, next);
}

export type OfflineCheck =
  | { staff: OfflineStaff; verifiedAt: number; reason: null }
  | {
      staff: null;
      reason: "none" | "other_session" | "too_old" | "clock_moved_back";
    };

export async function recallStaff(
  vault: Vault,
  sessionCookie: string | undefined,
  now = Date.now(),
): Promise<OfflineCheck> {
  const record = await vault.read<StaffRecord>(FILE);
  if (!record || !sessionCookie) {
    return { staff: null, reason: "none" };
  }
  if (record.session !== sessionFingerprint(sessionCookie)) {
    return { staff: null, reason: "other_session" };
  }
  if (now < record.lastSeenAt - CLOCK_SLACK_MS) {
    return { staff: null, reason: "clock_moved_back" };
  }
  if (now - record.verifiedAt > OFFLINE_MAX_MS) {
    return { staff: null, reason: "too_old" };
  }
  if (now - record.lastSeenAt > REWRITE_MS) {
    await vault.write(FILE, { ...record, lastSeenAt: now });
  }
  return { staff: record.staff, verifiedAt: record.verifiedAt, reason: null };
}
