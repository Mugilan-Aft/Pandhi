import { describe, expect, it } from "vitest";

import { printsKot } from "@/lib/pos/kot-print";

describe("printsKot", () => {
  it("prints KOTs for takeaway, AC and Non-AC", () => {
    expect(printsKot({ orderType: "takeaway" })).toBe(true);
    expect(printsKot({ orderType: "dine_in" })).toBe(true);
  });

  it("skips KOTs for delivery and aggregator", () => {
    expect(printsKot({ orderType: "delivery" })).toBe(false);
    expect(printsKot({ orderType: "aggregator" })).toBe(false);
  });
});
