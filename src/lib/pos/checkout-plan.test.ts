import { describe, expect, it } from "vitest";

import {
  checkoutKindOptions,
  completeBlockReason,
  orderFields,
  planTenders,
  type TenderRow,
} from "@/lib/pos/checkout-plan";

const cash = (amount = "", received = ""): TenderRow => ({
  method: "cash",
  amount,
  received,
});
const upi = (amount = ""): TenderRow => ({
  method: "upi",
  amount,
  received: "",
});
const card = (amount = ""): TenderRow => ({
  method: "card",
  amount,
  received: "",
});

describe("orderFields", () => {
  const ids = {
    tableId: "t1",
    tableFloorId: "ac-room",
    counterRoomId: "non-ac-room",
  };

  it("AC is dine-in at a table, priced in the table's room", () => {
    expect(orderFields("ac", ids)).toEqual({
      orderType: "dine_in",
      tableId: "t1",
      floorId: "ac-room",
      serviceArea: "ac",
    });
  });

  it("Non-AC needs no table, and is priced in a Non-AC room if any", () => {
    expect(
      orderFields("non_ac", { ...ids, tableId: null, tableFloorId: null }),
    ).toEqual({
      orderType: "dine_in",
      tableId: null,
      floorId: "non-ac-room",
      serviceArea: "non_ac",
    });
    expect(
      orderFields("non_ac", {
        tableId: null,
        tableFloorId: null,
        counterRoomId: null,
      }).floorId,
    ).toBeNull();
  });

  it("Non-AC can have a table, priced in that table's room", () => {
    expect(
      orderFields("non_ac", {
        tableId: "na-1",
        tableFloorId: "yard",
        counterRoomId: "non-ac-room",
      }),
    ).toEqual({
      orderType: "dine_in",
      tableId: "na-1",
      floorId: "yard",
      serviceArea: "non_ac",
    });
  });

  it("takeaway has neither table nor room", () => {
    expect(orderFields("takeaway", ids)).toEqual({
      orderType: "takeaway",
      tableId: null,
      floorId: null,
      serviceArea: null,
    });
  });
});

describe("planTenders", () => {
  it("cash with nothing typed is exact cash", () => {
    expect(
      planTenders({ split: false, rows: [cash()], duePaise: 23900 }),
    ).toEqual({
      ok: true,
      payments: [{ method: "cash", amountPaise: 23900, receivedPaise: 23900 }],
    });
  });

  it("cash with more received keeps the received amount for change", () => {
    expect(
      planTenders({ split: false, rows: [cash("", "500")], duePaise: 23900 }),
    ).toEqual({
      ok: true,
      payments: [{ method: "cash", amountPaise: 23900, receivedPaise: 50000 }],
    });
  });

  it("cash received below the total is short", () => {
    expect(
      planTenders({ split: false, rows: [cash("", "200")], duePaise: 23900 }),
    ).toEqual({ ok: false, reason: "short" });
  });

  it("UPI and card take the whole total", () => {
    expect(
      planTenders({ split: false, rows: [upi()], duePaise: 23900 }),
    ).toEqual({ ok: true, payments: [{ method: "upi", amountPaise: 23900 }] });
    expect(
      planTenders({ split: false, rows: [card()], duePaise: 23900 }),
    ).toEqual({
      ok: true,
      payments: [{ method: "card", amountPaise: 23900 }],
    });
  });

  it("split cash and UPI uses the server's remainder for the second row", () => {
    expect(
      planTenders({
        split: true,
        rows: [cash("100"), upi()],
        duePaise: 23900,
        remainderPaise: 13900,
      }),
    ).toEqual({
      ok: true,
      payments: [
        { method: "cash", amountPaise: 10000, receivedPaise: 10000 },
        { method: "upi", amountPaise: 13900 },
      ],
    });
  });

  it("split needs a first amount below the total", () => {
    expect(
      planTenders({
        split: true,
        rows: [cash("239"), upi()],
        duePaise: 23900,
        remainderPaise: 0,
      }),
    ).toEqual({ ok: false, reason: "split_amount" });
    expect(
      planTenders({
        split: true,
        rows: [cash(""), upi()],
        duePaise: 23900,
        remainderPaise: null,
      }),
    ).toEqual({ ok: false, reason: "split_amount" });
  });

  it("split waits for the server remainder", () => {
    expect(
      planTenders({
        split: true,
        rows: [card("100"), upi()],
        duePaise: 23900,
        remainderPaise: null,
      }),
    ).toEqual({ ok: false, reason: "split_pending" });
  });

  it("split needs two different methods", () => {
    expect(
      planTenders({
        split: true,
        rows: [upi("100"), upi()],
        duePaise: 23900,
        remainderPaise: 13900,
      }),
    ).toEqual({ ok: false, reason: "same_method" });
  });

  it("split cash in the second row checks its received amount", () => {
    expect(
      planTenders({
        split: true,
        rows: [card("100"), cash("", "100")],
        duePaise: 23900,
        remainderPaise: 13900,
      }),
    ).toEqual({ ok: false, reason: "short" });
  });

  it("asks for a method when none is chosen", () => {
    expect(planTenders({ split: false, rows: [], duePaise: 100 })).toEqual({
      ok: false,
      reason: "no_method",
    });
  });
});

describe("checkoutKindOptions", () => {
  it("always offers AC, Non-AC and Takeaway, all enabled", () => {
    expect(checkoutKindOptions()).toEqual([
      { value: "ac", label: "AC" },
      { value: "non_ac", label: "Non-AC" },
      { value: "takeaway", label: "Takeaway" },
    ]);
  });
});

describe("completeBlockReason", () => {
  const ready = {
    isOffline: false,
    hasOpenShift: true,
    isSettling: false,
    kind: "takeaway" as const,
    tableId: null,
    hasFreeAcTable: true,
    isQuoteReady: true,
    shortPaise: 0,
    hasPendingUpi: false,
    isPrinting: false,
    needsChangeReason: false,
  };

  it("allows completing when everything is in place", () => {
    expect(completeBlockReason(ready)).toBeNull();
  });

  it("requires an order type: none is chosen for the cashier", () => {
    expect(completeBlockReason({ ...ready, kind: null })).toBe(
      "Order type is required",
    );
  });

  it("requires a table for AC", () => {
    expect(completeBlockReason({ ...ready, kind: "ac" })).toBe(
      "Choose a table",
    );
    expect(
      completeBlockReason({ ...ready, kind: "ac", tableId: "t1" }),
    ).toBeNull();
  });

  it("says so when no AC table is free", () => {
    expect(
      completeBlockReason({ ...ready, kind: "ac", hasFreeAcTable: false }),
    ).toBe("No free AC table");
  });

  it("does not need a table for Non-AC", () => {
    expect(completeBlockReason({ ...ready, kind: "non_ac" })).toBeNull();
  });

  it("asks for more cash when the amount received is short", () => {
    expect(completeBlockReason({ ...ready, shortPaise: 1000 })).toBe(
      "Amount received is less than the total",
    );
  });

  it("prints the bill without asking about the cash yet", () => {
    expect(
      completeBlockReason({ ...ready, shortPaise: 1000, isPrinting: true }),
    ).toBeNull();
    expect(
      completeBlockReason({ ...ready, kind: null, isPrinting: true }),
    ).toBe("Order type is required");
  });

  it("asks why when the bill changed after it was printed", () => {
    expect(completeBlockReason({ ...ready, needsChangeReason: true })).toBe(
      "Say why the bill changed",
    );
  });

  it("does not ask for an order type when settling an open bill", () => {
    expect(
      completeBlockReason({ ...ready, isSettling: true, kind: null }),
    ).toBeNull();
  });

  it("reports offline, shift, quote and pending UPI", () => {
    expect(completeBlockReason({ ...ready, isOffline: true })).toBe(
      "No internet connection",
    );
    expect(completeBlockReason({ ...ready, hasOpenShift: false })).toBe(
      "Open a shift first",
    );
    expect(completeBlockReason({ ...ready, isQuoteReady: false })).toBe(
      "Updating the total",
    );
    expect(completeBlockReason({ ...ready, hasPendingUpi: true })).toBe(
      "Confirm the pending UPI payment",
    );
  });
});
