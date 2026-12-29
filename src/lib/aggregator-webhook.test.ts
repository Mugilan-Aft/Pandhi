import { describe, expect, it } from "vitest";

import {
  aggregatorEventId,
  aggregatorWebhookSignature,
  isFreshAggregatorTimestamp,
  signaturesMatch,
} from "@/lib/aggregator-webhook";

describe("aggregator webhook protection", () => {
  it("accepts timestamps only within the five-minute window", () => {
    const now = Date.UTC(2026, 10, 30, 12);

    expect(isFreshAggregatorTimestamp(String(now / 1000), now)).toBe(true);
    expect(isFreshAggregatorTimestamp(String(now / 1000 - 301), now)).toBe(
      false,
    );
    expect(isFreshAggregatorTimestamp(String(now / 1000 + 301), now)).toBe(
      false,
    );
    expect(isFreshAggregatorTimestamp("not-a-timestamp", now)).toBe(false);
  });

  it("authenticates the timestamp together with the exact request body", () => {
    const body = '{"event_id":"evt-1"}';
    const signature = aggregatorWebhookSignature("secret", "1796040000", body);

    expect(signaturesMatch(signature, signature)).toBe(true);
    expect(
      signaturesMatch(
        aggregatorWebhookSignature("secret", "1796040001", body),
        signature,
      ),
    ).toBe(false);
    expect(
      signaturesMatch(
        aggregatorWebhookSignature("secret", "1796040000", `${body} `),
        signature,
      ),
    ).toBe(false);
  });

  it("requires a bounded stable event id", () => {
    expect(aggregatorEventId({ event_id: " evt-1 " })).toBe("evt-1");
    expect(aggregatorEventId({ id: "evt-2" })).toBe("evt-2");
    expect(aggregatorEventId({ event_id: "" })).toBeNull();
    expect(aggregatorEventId({ event_id: "x".repeat(161) })).toBeNull();
    expect(aggregatorEventId(null)).toBeNull();
  });
});
