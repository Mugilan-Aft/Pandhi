import { describe, expect, it } from "vitest";

import {
  DEFAULT_NO_UTR_REASON,
  NO_UTR_OTHER,
  noUtrReasonText,
} from "@/lib/pos/no-utr-reason";

describe("noUtrReasonText", () => {
  it("sends a listed reason as it is", () => {
    expect(noUtrReasonText(DEFAULT_NO_UTR_REASON, "")).toBe(
      "Payment seen on the customer's phone",
    );
  });

  it("needs words for Other", () => {
    expect(noUtrReasonText(NO_UTR_OTHER, "   ")).toBeNull();
    expect(noUtrReasonText(NO_UTR_OTHER, " Guest paid at the bar ")).toBe(
      "Guest paid at the bar",
    );
  });

  it("refuses an unknown choice", () => {
    expect(noUtrReasonText("because", "")).toBeNull();
  });
});
