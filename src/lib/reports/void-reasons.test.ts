import { describe, expect, it } from "vitest";

import { withVoidReasons } from "@/lib/reports/void-reasons";

describe("withVoidReasons", () => {
  it("adds the reason, and the new bill of an edit", () => {
    const rows = [
      { id: "b1", billNo: "TC/1", status: "void", amountPaise: 12000 },
      { id: "b2", billNo: "TC/2", status: "void", amountPaise: 5000 },
      { id: "b3", billNo: "TC/3", status: "returned", amountPaise: 900 },
    ];
    expect(
      withVoidReasons(rows, [
        {
          bill_id: "b1",
          action: "voided",
          reason: "Guest wanted one more dosa",
          after: { linked_bill_no: "TC/9", edited_before_payment: true },
          at: "2026-12-09T10:00:00Z",
        },
        {
          bill_id: "b2",
          action: "voided",
          reason: "Entered twice",
          after: { reason_code: "duplicate" },
          at: "2026-12-09T10:00:00Z",
        },
      ]),
    ).toEqual([
      { ...rows[0], reason: "Guest wanted one more dosa", newBillNo: "TC/9" },
      { ...rows[1], reason: "Entered twice", newBillNo: null },
      { ...rows[2], reason: null, newBillNo: null },
    ]);
  });

  it("uses the latest void or return of a bill", () => {
    const [row] = withVoidReasons(
      [{ id: "b1", billNo: "TC/1" }],
      [
        {
          bill_id: "b1",
          action: "voided",
          reason: "First",
          after: null,
          at: "2026-12-09T09:00:00Z",
        },
        {
          bill_id: "b1",
          action: "voided",
          reason: "Second",
          after: null,
          at: "2026-12-09T10:00:00Z",
        },
      ],
    );
    expect(row?.reason).toBe("Second");
  });
});
