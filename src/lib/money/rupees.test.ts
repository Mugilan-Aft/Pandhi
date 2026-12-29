import { describe, expect, it } from "vitest";

import { rupeesToPaise } from "@/lib/money/rupees";

describe("rupeesToPaise", () => {
  it("parses whole and decimal rupee strings into integer paise", () => {
    expect(rupeesToPaise("0")).toBe(0);
    expect(rupeesToPaise("0.00")).toBe(0);
    expect(rupeesToPaise("140")).toBe(14000);
    expect(rupeesToPaise("140.5")).toBe(14050);
    expect(rupeesToPaise("140.05")).toBe(14005);
    expect(rupeesToPaise("  12.3  ")).toBe(1230);
    expect(rupeesToPaise("9999999.99")).toBe(999999999);
  });

  it("rejects negative, malformed, or over-precision inputs", () => {
    expect(rupeesToPaise("")).toBeNull();
    expect(rupeesToPaise("-10")).toBeNull();
    expect(rupeesToPaise("12.345")).toBeNull();
    expect(rupeesToPaise(".50")).toBeNull();
    expect(rupeesToPaise("12.")).toBeNull();
    expect(rupeesToPaise("abc")).toBeNull();
    expect(rupeesToPaise("10000000")).toBeNull();
  });
});
