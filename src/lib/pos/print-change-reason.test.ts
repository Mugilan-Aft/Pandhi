import { describe, expect, it } from "vitest";

import {
  isWrittenReason,
  PRINT_CHANGE_OTHER,
  printChangeReasonText,
} from "@/lib/pos/print-change-reason";

describe("why a bill changed after it was printed", () => {
  it("has no reason until the cashier chooses one", () => {
    expect(printChangeReasonText(null, "")).toBeNull();
    expect(printChangeReasonText("because", "")).toBeNull();
    expect(printChangeReasonText("Guest added items", "")).toBe(
      "Guest added items",
    );
  });

  it("needs three letters for Other, in any language", () => {
    expect(printChangeReasonText(PRINT_CHANGE_OTHER, " .. 12 ")).toBeNull();
    expect(printChangeReasonText(PRINT_CHANGE_OTHER, "ok")).toBeNull();
    expect(printChangeReasonText(PRINT_CHANGE_OTHER, " Split by two ")).toBe(
      "Split by two",
    );
    expect(isWrittenReason("தவறு")).toBe(true);
  });
});
