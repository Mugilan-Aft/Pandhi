import { describe, expect, it } from "vitest";

import {
  canPerformBillAction,
  defaultOrderType,
  formatReservationBanner,
  pickTopDiscounts,
} from "./register-helpers";

describe("pickTopDiscounts", () => {
  const rules = [
    { id: "r1", name: "Happy Hour" },
    { id: "r2", name: "Staff 20%" },
    { id: "r3", name: "Gold 10%" },
    { id: "r4", name: "Silver 5%" },
  ];

  it("picks top 3 ranked active discounts first and backfills when needed", () => {
    expect(pickTopDiscounts(rules, ["r3", "r1"]).map((r) => r.id)).toEqual([
      "r3",
      "r1",
      "r2",
    ]);
    expect(
      pickTopDiscounts(rules, ["missing", "r4", "r2", "r1"]).map((r) => r.id),
    ).toEqual(["r4", "r2", "r1"]);
  });

  it("caps at available discounts without duplicating", () => {
    expect(
      pickTopDiscounts(rules.slice(0, 2), ["r2", "r2"]).map((r) => r.id),
    ).toEqual(["r2", "r1"]);
  });
});

describe("canPerformBillAction", () => {
  it("prevents cashiers from deleting or refunding bills", () => {
    expect(canPerformBillAction("cashier", "edit")).toBe(true);
    expect(canPerformBillAction("cashier", "return")).toBe(true);
    expect(canPerformBillAction("cashier", "delete")).toBe(false);
    expect(canPerformBillAction("cashier", "refund")).toBe(false);
  });

  it("allows owners and managers all bill actions", () => {
    for (const role of ["owner", "manager"] as const) {
      expect(canPerformBillAction(role, "edit")).toBe(true);
      expect(canPerformBillAction(role, "return")).toBe(true);
      expect(canPerformBillAction(role, "delete")).toBe(true);
      expect(canPerformBillAction(role, "refund")).toBe(true);
    }
  });
});

describe("formatReservationBanner", () => {
  it("formats Reserved 7:30 PM, Priya, 4 in restaurant timezone", () => {
    // 14:00 UTC == 7:30 PM IST (UTC+05:30)
    expect(
      formatReservationBanner(
        {
          guestName: "Priya",
          partySize: 4,
          reservedFor: "2026-11-28T14:00:00Z",
        },
        "Asia/Kolkata",
      ),
    ).toBe("Reserved 7:30 PM, Priya, 4");
  });
});

describe("defaultOrderType", () => {
  it("starts on takeaway, the counter default, when it is enabled", () => {
    expect(defaultOrderType(["dine_in", "takeaway"])).toBe("takeaway");
  });

  it("falls back to the first enabled type", () => {
    expect(defaultOrderType(["dine_in", "delivery"])).toBe("dine_in");
    expect(defaultOrderType([])).toBe("takeaway");
  });
});
