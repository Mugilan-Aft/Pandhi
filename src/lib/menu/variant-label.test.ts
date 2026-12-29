import { describe, expect, it } from "vitest";

import { itemLabel, variantLabel } from "@/lib/menu/variant-label";

describe("variantLabel", () => {
  it("hides the single-price variant name", () => {
    expect(variantLabel("Regular")).toBe("");
    expect(variantLabel(" regular ")).toBe("");
    expect(variantLabel("")).toBe("");
    expect(variantLabel(null)).toBe("");
  });

  it("keeps a real size from older bills", () => {
    expect(variantLabel("Large")).toBe("Large");
  });
});

describe("itemLabel", () => {
  it("joins a kept size to the item name", () => {
    expect(itemLabel("Lime soda", "Regular")).toBe("Lime soda");
    expect(itemLabel("Coffee", "Large")).toBe("Coffee, Large");
  });
});
