import { describe, expect, it } from "vitest";

import { countBadgeLabel } from "@/lib/ui/count-badge";

describe("countBadgeLabel", () => {
  it("hides the badge at zero or below", () => {
    expect(countBadgeLabel(0)).toBeNull();
    expect(countBadgeLabel(-3)).toBeNull();
    expect(countBadgeLabel(Number.NaN)).toBeNull();
  });

  it("shows counts from 1 to 9 as they are", () => {
    expect(countBadgeLabel(1)).toBe("1");
    expect(countBadgeLabel(9)).toBe("9");
  });

  it("caps larger counts at 9+", () => {
    expect(countBadgeLabel(10)).toBe("9+");
    expect(countBadgeLabel(12)).toBe("9+");
  });
});
