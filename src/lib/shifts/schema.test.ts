import { describe, expect, it } from "vitest";

import {
  emptyDenominationCounts,
  parseCashDenominations,
  sumDenominationsPaise,
} from "@/lib/shifts/denominations";
import { shiftDeskSchema, shiftReportSchema } from "@/lib/shifts/schema";

describe("shiftReportSchema", () => {
  it("keeps the closed variance the database counted and allows optional handover on zero variance", () => {
    const report = shiftReportSchema.parse({
      shiftId: "11111111-1111-4111-8111-11111111e401",
      terminalId: "11111111-1111-4111-8111-11111111aa01",
      terminalName: "Annamithra till",
      status: "closed",
      businessDate: "2026-11-25",
      openedAt: "2026-11-25T04:00:00Z",
      closedAt: "2026-11-25T16:00:00Z",
      openingCashPaise: 100000,
      cashPaymentsPaise: 5000,
      cashDropsPaise: 2000,
      cashExpensesPaise: 1500,
      expectedCashPaise: 101500,
      countedCashPaise: 101500,
      variancePaise: 0,
      handoverNote: null,
      paymentMix: [
        { method: "cash", channelLabel: null, amountPaise: 5000 },
        { method: "upi", channelLabel: "PhonePe QR", amountPaise: 2000 },
      ],
    });
    expect(report.paymentMix[1]?.channelLabel).toBe("PhonePe QR");
    expect(report.variancePaise).toBe(0);
    expect(report.handoverNote).toBeNull();
  });

  it("parses shift checklist templates in shiftDeskSchema", () => {
    const desk = shiftDeskSchema.parse({
      openShift: null,
      canEditChecklists: true,
      checklists: {
        opening: [
          {
            id: "11111111-1111-4111-8111-11111111e501",
            label: "Count drawer",
          },
        ],
        closing: [
          {
            id: "11111111-1111-4111-8111-11111111e502",
            label: "Lock register",
          },
        ],
      },
      recent: [],
    });
    expect(desk.canEditChecklists).toBe(true);
    expect(desk.checklists.opening).toHaveLength(1);
    expect(desk.checklists.closing).toHaveLength(1);
  });
});

describe("cash denomination helper", () => {
  it("sums ₹500/200/100/50/20/10 notes and coins into integer paise", () => {
    const parsed = parseCashDenominations({
      ...emptyDenominationCounts,
      n500: "2",
      n200: "1",
      n100: "3",
      n50: "1",
      n20: "2",
      n10: "1",
      coins: "15.50",
    });
    expect(parsed).toEqual({
      n500: 2,
      n200: 1,
      n100: 3,
      n50: 1,
      n20: 2,
      n10: 1,
      coinsPaise: 1550,
    });
    expect(sumDenominationsPaise(parsed!)).toBe(
      100000 + 20000 + 30000 + 5000 + 4000 + 1000 + 1550,
    );
  });

  it("rejects negative or non-numeric denomination counts", () => {
    expect(
      parseCashDenominations({ ...emptyDenominationCounts, n500: "-1" }),
    ).toBeNull();
    expect(
      parseCashDenominations({ ...emptyDenominationCounts, n100: "1.5" }),
    ).toBeNull();
  });
});
