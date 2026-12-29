import { createHmac, timingSafeEqual } from "node:crypto";

export function isFreshAggregatorTimestamp(
  timestamp: string | null,
  nowMs = Date.now(),
): timestamp is string {
  if (!timestamp || !/^\d{10}$/.test(timestamp)) {
    return false;
  }
  const timestampMs = Number(timestamp) * 1000;
  return (
    Number.isSafeInteger(timestampMs) &&
    Math.abs(nowMs - timestampMs) <= 5 * 60 * 1000
  );
}

export function aggregatorWebhookSignature(
  secret: string,
  timestamp: string,
  body: string,
): string {
  return createHmac("sha256", secret)
    .update(`${timestamp}.${body}`)
    .digest("hex");
}

export function signaturesMatch(
  expected: string,
  received: string | null,
): boolean {
  if (!received) {
    return false;
  }
  const expectedBuffer = Buffer.from(expected);
  const receivedBuffer = Buffer.from(received);
  return (
    expectedBuffer.length === receivedBuffer.length &&
    timingSafeEqual(expectedBuffer, receivedBuffer)
  );
}

export function aggregatorEventId(payload: unknown): string | null {
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) {
    return null;
  }
  const record = payload as { event_id?: unknown; id?: unknown };
  const value = record.event_id ?? record.id;
  if (typeof value !== "string") {
    return null;
  }
  const eventId = value.trim();
  return eventId.length > 0 && eventId.length <= 160 ? eventId : null;
}

/**
 * Aggregator channels are off in the staff app. The webhook answers 404 unless
 * AGGREGATOR_WEBHOOKS_ENABLED is exactly "true", so nothing is recorded by
 * accident; stored aggregator events and bills are kept.
 */
export function aggregatorWebhooksEnabled(
  env: Record<string, string | undefined> = process.env,
): boolean {
  return env.AGGREGATOR_WEBHOOKS_ENABLED === "true";
}
