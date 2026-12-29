import { describe, expect, it } from "vitest";

import { parseLineQty } from "@/lib/pos/line-qty";

describe("parseLineQty", () => {
  it("reads a whole number in range", () => {
    expect(parseLineQty("1")).toBe(1);
    expect(parseLineQty("12")).toBe(12);
    expect(parseLineQty("999")).toBe(999);
  });

  it("drops letters and clamps above the maximum", () => {
    expect(parseLineQty("12a")).toBe(12);
    expect(parseLineQty("1000")).toBe(999);
  });

  it("rejects an empty field and zero", () => {
    expect(parseLineQty("")).toBeNull();
    expect(parseLineQty("0")).toBeNull();
    expect(parseLineQty("00")).toBeNull();
  });
});
