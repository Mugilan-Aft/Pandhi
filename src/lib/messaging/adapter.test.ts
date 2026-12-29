import { describe, expect, it } from "vitest";

import {
  clearMessagingAdapters,
  deliverOtp,
  registerMessagingAdapter,
  verificationMessage,
} from "@/lib/messaging/adapter";

describe("messaging adapter", () => {
  it("sends a phone code through the registered adapter", async () => {
    const seen: string[] = [];
    registerMessagingAdapter({
      async send(message) {
        seen.push(`${message.restaurantId}:${message.phone}:${message.body}`);
      },
    });
    const body = verificationMessage("123456");
    await deliverOtp({
      restaurantId: "harbour",
      phone: "9000000001",
      body,
    });
    expect(seen).toEqual([
      "harbour:9000000001:Your verification code is 123456. It expires in 10 minutes.",
    ]);
    expect(body).not.toMatch(/balance|paise/);
    clearMessagingAdapters();
  });
});
