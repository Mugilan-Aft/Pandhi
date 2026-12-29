import { createHmac, timingSafeEqual } from "node:crypto";

import { OWNER_IDLE_MS } from "@/lib/auth/owner-times";

/**
 * The owner's screens (Team, Restaurant settings) stay open for a while
 * after the owner proved who they are, then ask for their password again. The
 * proof is a short-lived signed cookie: who, and when it was last renewed.
 */

export const OWNER_SEAL_COOKIE = "pos-owner-open";

function sign(userId: string, at: number, secret: string): string {
  return createHmac("sha256", secret)
    .update(`owner-open:${userId}:${at}`)
    .digest("base64url");
}

export function makeOwnerSeal(
  userId: string,
  secret: string,
  now = Date.now(),
): string {
  return `${now}.${sign(userId, now, secret)}`;
}

/** True for this user's own seal, renewed less than OWNER_IDLE_MS ago. */
export function ownerSealHolds(
  seal: string | undefined,
  userId: string,
  secret: string,
  now = Date.now(),
): boolean {
  const [time, signature, ...rest] = (seal ?? "").split(".");
  const at = Number(time);
  if (
    !secret ||
    !signature ||
    rest.length > 0 ||
    !Number.isSafeInteger(at) ||
    at > now + 60_000 ||
    now - at >= OWNER_IDLE_MS
  ) {
    return false;
  }
  const given = Buffer.from(signature);
  const expected = Buffer.from(sign(userId, at, secret));
  return given.length === expected.length && timingSafeEqual(given, expected);
}
