import { describe, expect, it } from "vitest";

import {
  billTokenNo,
  formatBillDateShort,
  formatBillDateTime,
  formatBillTime,
  formatColumnAmount,
  formatRateBp,
  gstRateLabels,
  paymentMethodName,
} from "@/lib/pos/receipt-format";

describe("formatBillDateTime", () => {
  it("prints the restaurant's local time as DD/MM/YYYY hh:mm AM/PM", () => {
    expect(formatBillDateTime("2026-12-01T07:35:00Z", "Asia/Kolkata")).toBe(
      "01/12/2026 01:05 PM",
    );
  });

  it("uses 12 for the hour after midnight and before noon", () => {
    expect(formatBillDateTime("2026-12-01T18:40:00Z", "Asia/Kolkata")).toBe(
      "02/12/2026 12:10 AM",
    );
    expect(formatBillDateTime("2026-12-01T06:30:00Z", "Asia/Kolkata")).toBe(
      "01/12/2026 12:00 PM",
    );
  });

  it("follows the given timezone across the date line", () => {
    expect(formatBillDateTime("2026-12-31T20:00:00Z", "Asia/Kolkata")).toBe(
      "01/01/2027 01:30 AM",
    );
  });

  it("prints nothing for an unreadable time", () => {
    expect(formatBillDateTime("not a date", "Asia/Kolkata")).toBe("");
  });
});

describe("formatBillDateShort / formatBillTime / billTokenNo", () => {
  it("splits date and time for the compact header", () => {
    expect(formatBillDateShort("2026-12-01T07:35:00Z", "Asia/Kolkata")).toBe(
      "01/12/26",
    );
    expect(formatBillTime("2026-12-01T07:35:00Z", "Asia/Kolkata")).toBe(
      "01:05 PM",
    );
  });

  it("uses the trailing bill sequence as the token", () => {
    expect(billTokenNo("TC/2026-27/000027")).toBe("27");
    expect(billTokenNo("000001")).toBe("1");
  });
});

describe("gstRateLabels", () => {
  it("halves one shared rate for CGST and SGST", () => {
    expect(gstRateLabels([500, 500, 0])).toEqual({
      cgst: "2.5%",
      sgst: "2.5%",
      igst: "5%",
    });
    expect(gstRateLabels([1800])).toEqual({
      cgst: "9%",
      sgst: "9%",
      igst: "18%",
    });
  });

  it("names no rate when taxed items carry different rates or none", () => {
    expect(gstRateLabels([500, 1800])).toEqual({
      cgst: null,
      sgst: null,
      igst: null,
    });
    expect(gstRateLabels([0, 0])).toEqual({
      cgst: null,
      sgst: null,
      igst: null,
    });
  });
});

describe("receipt text", () => {
  it("prints column amounts without the rupee sign", () => {
    expect(formatColumnAmount(12000)).toBe("120.00");
    expect(formatColumnAmount(123456789)).toBe("12,34,567.89");
    expect(formatColumnAmount(-50)).toBe("-0.50");
  });

  it("prints rates and payment names", () => {
    expect(formatRateBp(250)).toBe("2.5%");
    expect(formatRateBp(1200)).toBe("12%");
    expect(paymentMethodName("upi")).toBe("UPI");
    expect(paymentMethodName("cash")).toBe("Cash");
  });
});
