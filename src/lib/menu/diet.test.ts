import { describe, expect, it } from "vitest";

import { dietLabel } from "@/lib/menu/diet";

describe("dietLabel", () => {
  it("reads the same on the POS and in the menu editor", () => {
    expect(dietLabel("veg")).toBe("Veg");
    expect(dietLabel("non_veg")).toBe("Non-veg");
    expect(dietLabel("egg")).toBe("Egg");
  });

  it("is empty for an unknown or missing diet", () => {
    expect(dietLabel(null)).toBe("");
    expect(dietLabel("mystery")).toBe("");
  });
});
