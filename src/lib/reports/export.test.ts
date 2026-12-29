import { describe, expect, it } from "vitest";

import { gstCsv, reportToCsv, rupeeCell } from "@/lib/reports/export";

describe("report export helpers", () => {
  it("formats paise values as plain rupee cells including negatives", () => {
    expect(rupeeCell(0)).toBe("0.00");
    expect(rupeeCell(5)).toBe("0.05");
    expect(rupeeCell(14000)).toBe("140.00");
    expect(rupeeCell(-1505)).toBe("-15.05");
  });

  it("escapes CSV commas and quotes while keeping server totals intact", () => {
    const csv = reportToCsv({
      kind: "daily_sales",
      from: "2026-11-25",
      to: "2026-11-25",
      totalCount: 1,
      totals: {},
      assumptions: [],
      rows: [{ label: 'Annamithra, "Main"', totalPaise: 14000 }],
    });
    expect(csv).toBe('label,totalPaise\n"Annamithra, ""Main""",14000');
  });

  it("renders GST detail CSV rows from server breakup fields", () => {
    const csv = gstCsv("GSTIN-1", {
      kind: "gst_detail",
      from: "2026-11-25",
      to: "2026-11-25",
      totalCount: 1,
      totals: {},
      assumptions: [],
      rows: [
        {
          billNo: "HC/2026-27/000001",
          businessDate: "2026-11-25",
          rateBp: 500,
          taxablePaise: 10000,
          cgstPaise: 250,
          sgstPaise: 250,
          igstPaise: 0,
          invoicePaise: 10500,
        },
      ],
    });
    expect(csv.split("\n")[1]).toBe(
      "GSTIN-1,HC/2026-27/000001,2026-11-25,500,100.00,2.50,2.50,0.00,105.00",
    );
  });
});
