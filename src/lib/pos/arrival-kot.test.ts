import { describe, expect, it } from "vitest";

import {
  slipsForArrivalPrint,
  slipsForSettlementPrint,
} from "@/lib/pos/arrival-kot";

describe("slipsForArrivalPrint", () => {
  it("prints only unprinted customer_qr tickets", () => {
    const slips = [
      { kotId: "a", source: "customer_qr" as const, printedAt: null },
      { kotId: "b", source: "customer_qr" as const, printedAt: "2026-01-01" },
      { kotId: "c", source: "counter" as const, printedAt: null },
    ];
    expect(slipsForArrivalPrint(slips).map((slip) => slip.kotId)).toEqual([
      "a",
    ]);
  });

  it("prints nothing for a second poll after mark", () => {
    const slips = [
      { kotId: "a", source: "customer_qr" as const, printedAt: "2026-01-01" },
    ];
    expect(slipsForArrivalPrint(slips)).toEqual([]);
  });

  it("prints nothing while approval holds (no ticket yet)", () => {
    expect(slipsForArrivalPrint([])).toEqual([]);
  });
});

describe("slipsForSettlementPrint", () => {
  it("skips tickets already printed on arrival", () => {
    const slips = [
      { kotId: "qr", source: "customer_qr" as const, printedAt: "2026-01-01" },
      { kotId: "miss", source: "customer_qr" as const, printedAt: null },
      { kotId: "counter", source: "counter" as const, printedAt: null },
    ];
    expect(slipsForSettlementPrint(slips).map((slip) => slip.kotId)).toEqual([
      "miss",
      "counter",
    ]);
  });
});
