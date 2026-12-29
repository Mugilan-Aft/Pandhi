import { describe, expect, it } from "vitest";

import { formatPaise, formatRupees, paiseInput } from "@/lib/money/format";

describe("formatPaise", () => {
  it("formats zero, fractional, positive, negative, and large paise values", () => {
    expect(formatPaise(0)).toBe("₹0.00");
    expect(formatPaise(5)).toBe("₹0.05");
    expect(formatPaise(50)).toBe("₹0.50");
    expect(formatPaise(14000)).toBe("₹140.00");
    expect(formatPaise(11005)).toBe("₹110.05");
    expect(formatPaise(-50)).toBe("-₹0.50");
    expect(formatPaise(-105)).toBe("-₹1.05");
    expect(formatPaise(123456789)).toBe("₹1234567.89");
  });

  it("formats rupees with the Indian grouping from the paise integer", () => {
    expect(formatRupees(0)).toBe("₹0.00");
    expect(formatRupees(12000)).toBe("₹120.00");
    expect(formatRupees(17000)).toBe("₹170.00");
    expect(formatRupees(11005)).toBe("₹110.05");
    expect(formatRupees(-50)).toBe("-₹0.50");
    expect(formatRupees(123456789)).toBe("₹12,34,567.89");
  });

  it("formats editable decimal inputs without currency prefix", () => {
    expect(paiseInput(0)).toBe("0.00");
    expect(paiseInput(5)).toBe("0.05");
    expect(paiseInput(14000)).toBe("140.00");
    expect(paiseInput(-50)).toBe("0.50");
  });
});
