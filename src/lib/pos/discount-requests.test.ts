import { describe, expect, it } from "vitest";

import {
  orderRefOf,
  requestState,
  type DiscountRequest,
} from "@/lib/pos/discount-requests";

const now = Date.parse("2026-12-09T12:00:00Z");
const ago = (minutes: number) => new Date(now - minutes * 60_000).toISOString();

const request = (over: Partial<DiscountRequest> = {}): DiscountRequest => ({
  id: "r1",
  ruleId: "special",
  orderRef: "line-a",
  status: "pending",
  createdAt: ago(5),
  updatedAt: ago(5),
  ...over,
});
const order = [{ key: "line-a" }, { key: "line-b" }];

describe("a cashier's discount request", () => {
  it("belongs to one order, also when its tab is used again", () => {
    expect(orderRefOf(order)).toBe("line-a");
    expect(orderRefOf([])).toBeNull();
    expect(requestState([request()], "special", order, now)).toBe("pending");
    expect(
      requestState([request()], "special", [{ key: "next-guest" }], now),
    ).toBeNull();
    expect(requestState([request()], "other-rule", order, now)).toBeNull();
  });

  it("shows the last answer", () => {
    const declined = request({ status: "declined", createdAt: ago(9) });
    const approved = request({ id: "r2", status: "approved" });
    expect(requestState([declined], "special", order, now)).toBe("declined");
    expect(requestState([declined, approved], "special", order, now)).toBe(
      "approved",
    );
  });

  it("is asked again when it was used or is too old", () => {
    for (const old of [
      request({ status: "used" }),
      request({ createdAt: ago(121) }),
      request({ status: "approved", createdAt: ago(70), updatedAt: ago(61) }),
    ]) {
      expect(requestState([old], "special", order, now)).toBeNull();
    }
  });
});
