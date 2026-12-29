import "server-only";

import { createHmac, timingSafeEqual } from "node:crypto";

export function signBillLink(
  token: string,
  expiresAt: string,
  secret: string,
): string {
  return createHmac("sha256", secret)
    .update(`${token}.${expiresAt}`)
    .digest("hex");
}

export function verifyBillLink(
  token: string,
  expiresAt: string,
  signature: string,
  secret: string,
): boolean {
  if (!/^[0-9a-f]{64}$/.test(signature) || !/^[0-9a-f]{64}$/.test(token)) {
    return false;
  }
  const expected = signBillLink(token, expiresAt, secret);
  const left = Buffer.from(signature, "hex");
  const right = Buffer.from(expected, "hex");
  return left.length === right.length && timingSafeEqual(left, right);
}

export function billLinkPath(
  token: string,
  expiresAt: string,
  secret: string,
): string {
  const signature = signBillLink(token, expiresAt, secret);
  const expiry = encodeURIComponent(expiresAt);
  return `/b/${token}?exp=${expiry}&sig=${signature}`;
}
