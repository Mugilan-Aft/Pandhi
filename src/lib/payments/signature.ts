import { createHmac, timingSafeEqual } from "node:crypto";

export function razorpayDigest(body: string, secret: string): string {
  return createHmac("sha256", secret).update(body).digest("hex");
}

export function signaturesMatch(
  expected: string,
  received: string | null,
): boolean {
  if (!received) {
    return false;
  }
  const left = Buffer.from(expected);
  const right = Buffer.from(received);
  if (left.length !== right.length) {
    return false;
  }
  return timingSafeEqual(left, right);
}

export function checkoutPayload(orderId: string, paymentId: string): string {
  return `${orderId}|${paymentId}`;
}
