import { describe, expect, it } from "vitest";

import { visibleTableStatus } from "@/lib/floor/table-status";

describe("visibleTableStatus", () => {
  it("shows a reserved table as free, now that bookings are gone", () => {
    expect(visibleTableStatus("reserved")).toBe("free");
  });

  it("keeps free, occupied and bill requested", () => {
    expect(visibleTableStatus("free")).toBe("free");
    expect(visibleTableStatus("occupied")).toBe("occupied");
    expect(visibleTableStatus("bill_requested")).toBe("bill_requested");
  });
});
