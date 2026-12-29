import { describe, expect, it } from "vitest";

import { PRODUCT_CREDIT } from "@/lib/brand";
import type { Receipt } from "@/lib/pos/schema";
import {
  RECEIPT_COLS_80,
  formatReceiptSlip,
} from "@/lib/pos/receipt-slip";

/** Exact amounts from the 5 Dec 2026 16:55 IST photo of TC/2026-27/000023. */
const photoBill: Receipt = {
  restaurantName: "Annamithra",
  legalName: null,
  address: "1 Fixture Lane",
  phone: null,
  gstin: "33AABCU9603R1ZX",
  fssai: null,
  billId: "11111111-1111-4111-8111-1111111111b1",
  billNo: "TC/2026-27/000023",
  note: null,
  tableName: null,
  roomName: "Non-AC",
  orderType: "dine_in",
  subtotalPaise: 15000,
  discountPaise: 0,
  roundOffPaise: 0,
  totalPaise: 15000,
  taxablePaise: 15000,
  cgstPaise: 0,
  sgstPaise: 0,
  igstPaise: 0,
  lines: [],
  payments: [
    {
      id: "11111111-1111-4111-8111-1111111111p1",
      method: "cash",
      amountPaise: 15000,
      providerPaymentId: null,
    },
  ],
  billFooter: "Nandri! Meendum Varugha!",
  timeZone: "Asia/Kolkata",
  settledAt: "2026-12-05T11:24:00Z",
  cashierName: "Owner",
  items: [
    {
      itemName: "Test dosa",
      variantName: "Regular",
      addons: [],
      note: null,
      qty: 1,
      taxRateBp: 0,
      ratePaise: 10000,
      amountPaise: 10000,
    },
    {
      itemName: "Test soda",
      variantName: "Regular",
      addons: [],
      note: null,
      qty: 1,
      taxRateBp: 0,
      ratePaise: 5000,
      amountPaise: 5000,
    },
  ],
  receiptCols: RECEIPT_COLS_80,
};

describe("photo bill TC/2026-27/000023", () => {
  it("formats the Velvet slip the photo should have printed", () => {
    const slip = formatReceiptSlip(photoBill, {
      cols: RECEIPT_COLS_80,
      cashTender: { receivedPaise: 15000, changePaise: 0 },
    });
    const lines = slip.trimEnd().split("\n");
    expect(
      lines
        .filter((line) => !line.startsWith("@@"))
        .every((line) => line.length <= RECEIPT_COLS_80),
    ).toBe(true);
    expect(slip).toContain("ANNAMITHRA");
    expect(slip).toContain("1 Fixture Lane");
    expect(slip).toContain("GST-33AABCU9603R1ZX");
    expect(slip).toContain("Token No.: 23");
    expect(slip).toContain("Bill No.: TC/2026-27/000023");
    expect(slip).toContain("Test dosa");
    expect(slip).toContain("Test soda");
    expect(slip).toContain("Total Qty: 2");
    expect(slip).toContain("Sub Total");
    expect(slip).toContain("150.00");
    expect(slip).toContain("Grand Total");
    expect(slip).toContain("Rs. 150.00");
    expect(slip).toContain("Payment: Cash");
    expect(slip).toContain("Nandri! Meendum Varugha!");
    expect(slip).not.toContain("Powered by The Plot Infotech");
    expect(slip).not.toMatch(/TAX INVOICE/);
    expect(slip).not.toMatch(/FreshTrack/);
    expect(slip).not.toMatch(/\bKOT\b/);
    expect(slip).not.toMatch(/CGST/);
    expect(slip).not.toMatch(/SGST/);
    expect(slip).not.toMatch(/Received/);
    expect(slip).not.toMatch(/Change/);
  });
});
