import { describe, expect, it } from "vitest";

import { PRODUCT_CREDIT } from "@/lib/brand";
import type { Receipt } from "@/lib/pos/schema";
import {
  RECEIPT_COLS_80,
  centerLine,
  formatKotSlip,
  formatReceiptSlip,
  labelValueLines,
  pairLine,
  twoCol,
  twoColLines,
  wrapWords,
} from "@/lib/pos/receipt-slip";
import {
  TAMIL_FOOTER_FALLBACK,
  TAMIL_MARK_END,
  TAMIL_MARK_START,
  tamilMarker,
} from "@/lib/pos/tamil-text";

const base: Receipt = {
  restaurantName: "Annamithra",
  legalName: null,
  address: "12 Main Road near the temple gate",
  phone: "9876543210",
  gstin: "29AAAAA0000A1Z5",
  fssai: "12345678901234",
  billId: "11111111-1111-4111-8111-1111111111b1",
  billNo: "TC/2026-27/000023",
  note: null,
  tableName: "T1",
  orderType: "dine_in",
  serviceArea: "ac",
  subtotalPaise: 15000,
  discountPaise: 0,
  roundOffPaise: 0,
  totalPaise: 15750,
  taxablePaise: 15000,
  cgstPaise: 375,
  sgstPaise: 375,
  igstPaise: 0,
  lines: [],
  payments: [
    {
      id: "11111111-1111-4111-8111-1111111111p1",
      method: "cash",
      amountPaise: 15750,
      providerPaymentId: null,
    },
  ],
  billFooter: "Thank You, Visit Again.",
  timeZone: "Asia/Kolkata",
  settledAt: "2026-12-05T10:00:00Z",
  cashierName: "Owner",
  customerName: "Tharun Kumar",
  customerPhone: "9994893511",
  items: [
    {
      itemName: "Chicken Biryani",
      variantName: "Regular",
      addons: [],
      note: null,
      qty: 1,
      taxRateBp: 500,
      ratePaise: 15000,
      amountPaise: 15000,
    },
  ],
};

describe("wrapWords", () => {
  it("never breaks mid-word when the word fits", () => {
    expect(wrapWords("Payment mode Cash", 12)).toEqual([
      "Payment mode",
      "Cash",
    ]);
  });

  it("only hard-splits a token longer than the width", () => {
    expect(wrapWords("ABCDEFGHIJKLMNOP", 8)).toEqual(["ABCDEFGH", "IJKLMNOP"]);
  });
});

describe("labelValueLines", () => {
  it("keeps the label on one line and right-aligns the value", () => {
    const rows = labelValueLines("Subtotal", "150.00", 32);
    expect(rows).toHaveLength(1);
    expect(rows[0]?.endsWith("150.00")).toBe(true);
  });
});

describe("pairLine", () => {
  it("puts left text and right text on one line", () => {
    expect(pairLine("ITEM", "TOTAL", 20)).toBe("ITEM           TOTAL");
  });
});

describe("twoCol", () => {
  it("splits the line into left and right halves", () => {
    expect(twoCol("Date: 05/12/26", "Dine In", 32).length).toBe(32);
    expect(twoCol("Date: 05/12/26", "Dine In", 32).startsWith("Date:")).toBe(
      true,
    );
  });

  it("wraps a long cashier name instead of clipping mid-word", () => {
    const rows = twoColLines(
      "Cashier: Owner Test Counter",
      "TC/2026-27/00037",
      48,
    );
    const joined = rows.join("\n");
    expect(joined).toContain("Owner");
    expect(joined).toContain("Counter");
    expect(joined).not.toMatch(/Coun$/m);
    expect(rows.every((row) => row.length <= 48)).toBe(true);
  });
});

describe("centerLine", () => {
  it("centres short text", () => {
    expect(centerLine("PAID", 10)).toBe("   PAID   ");
  });
});

describe("formatReceiptSlip", () => {
  it("matches the Brahmins-style layout", () => {
    const slip = formatReceiptSlip(base, { cols: RECEIPT_COLS_80 });
    const lines = slip.trimEnd().split("\n");
    expect(
      lines
        .filter((line) => !line.startsWith("@@"))
        .every((line) => line.length <= RECEIPT_COLS_80),
    ).toBe(true);
    expect(slip).toContain("ANNAMITHRA");
    expect(slip).toContain("GST-29AAAAA0000A1Z5");
    expect(slip).toContain("Name: Tharun Kumar");
    expect(slip).toMatch(/Date: \d{2}\/\d{2}\/\d{2}/);
    expect(slip).toMatch(/Time: /);
    expect(slip).toContain("Token No.: 23");
    expect(slip).toContain("Bill No.: TC/2026-27/000023");
    expect(slip).toMatch(/^Bill No.: TC\/2026-27\/000023$/m);
    expect(slip).toContain("Cashier: Owner");
    expect(slip).toMatch(/Item\s+Qty\.\s+Price\s+Amount/);
    expect(slip).toContain("Chicken Biryani");
    expect(slip).toContain("Total Qty: 1");
    expect(slip).toContain("Sub Total");
    expect(slip).toContain("SGST + CGST (5%)");
    expect(slip).toContain("Grand Total");
    expect(slip).toContain("Rs. 157.50");
    expect(slip).toContain("Payment: Cash");
    expect(slip).toContain("FSSAI Lic No. 12345678901234");
    expect(slip).toContain("Thank You, Visit Again.");
    expect(slip).toContain(PRODUCT_CREDIT);
    expect(slip).toContain("Powered by The Plot Infotech");
    expect(slip).not.toContain("The Plot Tech");
    expect(slip).not.toContain("·");
    expect(slip).not.toMatch(/FreshTrack/);
    expect(slip).not.toMatch(/\bKOT\b/);
    expect(slip).not.toMatch(/TAX INVOICE/);
  });

  it("marks Tamil footer for raster (never plain UTF-8 on the slip body)", () => {
    const slip = formatReceiptSlip(
      {
        ...base,
        billFooter: "நன்றி! மீண்டும் வருக!",
      },
      { cols: RECEIPT_COLS_80 },
    );
    expect(slip).toContain(TAMIL_MARK_START);
    expect(slip).not.toMatch(/^[\s]*நன்றி/m);
    // Transliteration is what the spooler prints when raster fails.
    expect(TAMIL_FOOTER_FALLBACK).toMatch(/Nandri/);
  });

  it("uses the POS Tamil shop name (raster marker), never RESTAURANT", () => {
    const slip = formatReceiptSlip(
      {
        ...base,
        restaurantName: "அன்னமித்ரா",
        logoUrl: "https://storage.example.test/menu/r/logo-1.jpg",
      },
      { cols: RECEIPT_COLS_80 },
    );
    expect(slip).toContain(tamilMarker("அன்னமித்ரா", "shop"));
    expect(slip).toContain("@@LOGO@@");
    expect(slip).not.toMatch(/RESTAURANT/);
  });

  it("rasters a Tamil+digits address (small), leaves English address as text", () => {
    const tamilAddress = "சில முகவரி சொற்கள் test street 638656 near market";
    const tamilSlip = formatReceiptSlip(
      {
        ...base,
        restaurantName: "அன்னமித்ரா",
        address: tamilAddress,
      },
      { cols: RECEIPT_COLS_80 },
    );
    expect(tamilSlip).toContain("@@TAMIL:small@@");
    expect(tamilSlip).toContain("638656");
    // Shop marker then address marker — no blank line between them.
    const markerLines = tamilSlip
      .split("\n")
      .filter((line) => line.startsWith("@@TAMIL"));
    expect(markerLines[0]).toContain(":shop@@");
    expect(markerLines[1]).toContain(":small@@");
    const shopAt = tamilSlip.indexOf(markerLines[0] ?? "");
    const addrAt = tamilSlip.indexOf(markerLines[1] ?? "");
    expect(tamilSlip.slice(shopAt, addrAt)).not.toMatch(/\n\n/);
    // No raw Tamil address line outside a marker.
    const plainLines = tamilSlip
      .split("\n")
      .filter((line) => !line.startsWith("@@"));
    expect(plainLines.some((line) => /[\u0B80-\u0BFF]/.test(line))).toBe(false);

    const englishSlip = formatReceiptSlip(
      {
        ...base,
        address: "1 Fixture Lane, Block 3",
      },
      { cols: RECEIPT_COLS_80 },
    );
    expect(englishSlip).toContain("1 Fixture Lane");
    expect(englishSlip).not.toContain("@@TAMIL:small@@");
  });

  it("hides zero tax and discount rows", () => {
    const slip = formatReceiptSlip(
      {
        ...base,
        cgstPaise: 0,
        sgstPaise: 0,
        discountPaise: 0,
        roundOffPaise: 0,
      },
      { cols: RECEIPT_COLS_80 },
    );
    expect(slip).not.toMatch(/CGST/);
    expect(slip).not.toMatch(/SGST/);
    expect(slip).not.toMatch(/Discount/);
    expect(slip).not.toMatch(/Round off/);
  });

  it("right-aligns Grand Total with Rs.", () => {
    const slip = formatReceiptSlip(base, { cols: RECEIPT_COLS_80 });
    const total = slip
      .split("\n")
      .find((line) => line.startsWith("Grand Total"));
    expect(total).toBeDefined();
    expect(total?.endsWith("Rs. 157.50")).toBe(true);
    expect(total?.length).toBe(RECEIPT_COLS_80);
  });
});

describe("Non-AC on the slips", () => {
  const nonAc = { ...base, serviceArea: "non_ac" as const, roomName: "Non-AC" };

  it("names the table on a Non-AC bill, if there is one", () => {
    expect(formatReceiptSlip({ ...nonAc, tableName: "NA-4" })).toContain(
      "Non-AC: NA-4",
    );
    const without = formatReceiptSlip({ ...nonAc, tableName: null });
    expect(without).toContain("Non-AC");
    expect(without).not.toContain("Non-AC:");
  });

  const ticket = {
    kotNo: 12,
    stationName: "Kitchen",
    restaurantName: "Annamithra",
    billNo: "TC/2026-27/000037",
    note: null,
    lines: [{ qty: 1, itemName: "Dosa", variantName: "", note: null }],
  };

  it("tells the kitchen the Non-AC table", () => {
    const text = formatKotSlip({
      ...ticket,
      tableName: "NA-4",
      roomName: "Non-AC",
    });
    expect(text).toContain("Table NA-4 (Non-AC)");
    expect(text).not.toContain("TOKEN");
  });

  it("shows a large token when there is no table", () => {
    for (const roomName of ["Non-AC", "Takeaway"]) {
      const text = formatKotSlip({ ...ticket, tableName: null, roomName });
      expect(text.split(/\n/)).toContain(roomName);
      expect(text.split(/\n/)).toContain("TOKEN 37");
    }
  });

  it("leaves an AC table's slip as it was", () => {
    const text = formatKotSlip({ ...ticket, tableName: "H3", roomName: null });
    expect(text.split(/\n/)).toContain("Table H3");
    expect(text).not.toContain("TOKEN");
  });
});

describe("formatReceiptSlip before payment", () => {
  const tender = { receivedPaise: 20000, changePaise: 4250 };

  it("asks for the amount due and has no payment, cash or points lines", () => {
    const text = formatReceiptSlip(
      { ...base, loyalty: { earnedPoints: 0, balancePoints: 12 } },
      { isProvisional: true, cashTender: tender },
    );
    expect(text).toMatch(/Amount due\s+Rs\. 157\.50/);
    expect(text).not.toContain("Grand Total");
    expect(text).not.toContain("Payment:");
    expect(text).not.toContain("Received");
    expect(text).not.toContain("Change");
    expect(text).not.toContain("Points");
    expect(text).toContain("Bill No.: TC/2026-27/000023");
  });

  it("leaves the paid bill as it was", () => {
    const text = formatReceiptSlip(base, { cashTender: tender });
    expect(text).toContain("Grand Total");
    expect(text).toContain("Payment: Cash");
    expect(text).toContain("Change");
    expect(text).not.toContain("Amount due");
  });
});

describe("a revised bill", () => {
  it("says which revision, replaces the earlier prints, and keeps its token", () => {
    const first = formatReceiptSlip(base, { isProvisional: true });
    const third = formatReceiptSlip(
      { ...base, revisionNo: 3 },
      { isProvisional: true },
    );
    expect(first).not.toContain("REVISED");
    expect(third).toContain("REVISED BILL (Rev 3)");
    expect(third).toContain("Replaces all earlier prints of this bill");
    const token = (slip: string) => /Token No\.: (\d+)/.exec(slip)?.[1];
    expect(token(third)).toBe(token(first));
    expect(third).toContain(`Bill No.: ${base.billNo}`);
  });

  it("keeps the marker on the paid bill too", () => {
    expect(formatReceiptSlip({ ...base, revisionNo: 2 })).toContain(
      "REVISED BILL (Rev 2)",
    );
  });
});

describe("a revision's kitchen slips", () => {
  it("say CANCELLED or ADDED, and REVISED with the revision", () => {
    const slip = {
      kotNo: 9,
      stationName: "Kitchen",
      restaurantName: "Annamithra",
      billNo: "TC/2026-27/000041",
      tableName: null,
      roomName: "Takeaway",
      note: null,
      revisionNo: 3,
      lines: [{ qty: 1, itemName: "Lime soda", variantName: "", note: null }],
    };
    const cancelled = formatKotSlip({ ...slip, kind: "cancel" });
    expect(cancelled).toContain("*** CANCELLED ***");
    expect(cancelled).toContain("REVISED (Rev 3)");
    expect(cancelled).toContain("TC/2026-27/000041");
    expect(formatKotSlip({ ...slip, kind: "added" })).toContain(
      "*** ADDED ***",
    );
    // The same token as every earlier slip of this bill, also at a table.
    expect(cancelled).toContain("TOKEN 41");
    expect(
      formatKotSlip({ ...slip, kind: "added", tableName: "T1" }),
    ).toContain("TOKEN 41");
    expect(formatKotSlip({ ...slip, revisionNo: null })).not.toContain(
      "REVISED",
    );
  });
});

describe("formatKotSlip", () => {
  it("leads with the shop name and Order: bill_no (no Bill line)", () => {
    const slip = formatKotSlip(
      {
        kotNo: 101,
        stationName: "Kitchen",
        restaurantName: "Annamithra",
        billNo: "TC/2026-27/000031",
        tableName: null,
        roomName: "Takeaway",
        note: null,
        lines: [
          {
            qty: 2,
            itemName: "Test dosa",
            variantName: "Regular",
            note: null,
          },
        ],
      },
      RECEIPT_COLS_80,
    );
    const lines = slip.trimEnd().split("\n");
    expect(lines[0]?.trim()).toBe("ANNAMITHRA");
    expect(slip).toContain("Order: TC/2026-27/000031");
    expect(slip).toContain("Takeaway");
    expect(slip).not.toContain("No table");
    expect(slip).not.toMatch(/^Bill /m);
    expect(slip).not.toMatch(/\bBill TC\//);
    expect(slip).toContain("KOT 101");
    expect(slip).toContain("2x Test dosa");
    expect(
      lines
        .filter((line) => !line.startsWith("@@"))
        .every((line) => line.length <= RECEIPT_COLS_80),
    ).toBe(true);
  });

  it("rasters a Tamil shop name on the KOT (no UTF-8 mojibake)", () => {
    const slip = formatKotSlip(
      {
        kotNo: 109,
        stationName: "Kitchen",
        restaurantName: "அன்னமித்ரா",
        billNo: "TC/2026-27/000038",
        tableName: null,
        roomName: null,
        note: null,
        lines: [
          {
            qty: 1,
            itemName: "Test dosa",
            variantName: "Regular",
            note: null,
          },
        ],
      },
      RECEIPT_COLS_80,
    );
    expect(slip).toContain(tamilMarker("அன்னமித்ரா", "shop"));
    expect(slip).not.toMatch(/RESTAURANT/);
    expect(slip).toContain("KOT 109");
  });
});
