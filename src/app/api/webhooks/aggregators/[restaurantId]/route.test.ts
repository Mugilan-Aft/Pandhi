import { afterEach, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
vi.mock("@/lib/db/admin", () => ({
  adminRpc: vi.fn(() => {
    throw new Error("the webhook must not reach the database while off");
  }),
}));

import { POST } from "@/app/api/webhooks/aggregators/[restaurantId]/route";
import { aggregatorWebhooksEnabled } from "@/lib/aggregator-webhook";

const restaurantId = "11111111-1111-4111-8111-111111111111";

function call() {
  return POST(
    new Request(`http://localhost/api/webhooks/aggregators/${restaurantId}`, {
      method: "POST",
      body: "{}",
    }),
    { params: Promise.resolve({ restaurantId }) },
  );
}

afterEach(() => {
  vi.unstubAllEnvs();
});

it("is off unless AGGREGATOR_WEBHOOKS_ENABLED is exactly true", () => {
  expect(aggregatorWebhooksEnabled({})).toBe(false);
  expect(aggregatorWebhooksEnabled({ AGGREGATOR_WEBHOOKS_ENABLED: "1" })).toBe(
    false,
  );
  expect(
    aggregatorWebhooksEnabled({ AGGREGATOR_WEBHOOKS_ENABLED: "true" }),
  ).toBe(true);
});

it("answers 404 while off, even with a secret set", async () => {
  vi.stubEnv("AGGREGATOR_WEBHOOKS_ENABLED", "");
  vi.stubEnv("AGGREGATOR_WEBHOOK_SECRET", "x".repeat(32));
  const response = await call();
  expect(response.status).toBe(404);
});

it("checks the signature once it is turned on", async () => {
  vi.stubEnv("AGGREGATOR_WEBHOOKS_ENABLED", "true");
  vi.stubEnv("AGGREGATOR_WEBHOOK_SECRET", "x".repeat(32));
  const response = await call();
  expect(response.status).toBe(401);
});
