import { describe, expect, it } from "vitest";

import { formatChangePercent } from "@/lib/reports/format";
import {
  bulkBillSchema,
  dashboardBoardSchema,
  dashboardSchema,
  isCronAuthorized,
  reportSchema,
} from "@/lib/reports/schema";

describe("report schemas", () => {
  it("keeps profit equal to revenue minus recipe cost minus expenses", () => {
    const report = reportSchema.parse({
      kind: "pnl",
      from: "2026-11-25",
      to: "2026-11-25",
      totalCount: 5,
      totals: {
        revenuePaise: 10000,
        billCount: 1,
        cogsPaise: 2000,
        expensePaise: 1500,
        profitPaise: 6500,
      },
      rows: [{ id: "profit", label: "Profit", amountPaise: 6500 }],
      assumptions: ["Revenue is settled bills only."],
    });
    expect(report.totals.revenuePaise).toBe(10000);
    expect(report.totals.profitPaise).toBe(6500);
  });

  it("reads the dashboard numbers the database returned", () => {
    const dashboard = dashboardSchema.parse({
      businessDate: "2026-11-25",
      salesPaise: 10000,
      billCount: 2,
      averageBillPaise: 5000,
      topItems: [],
      paymentMix: [{ id: "cash", label: "cash", amountPaise: 10000 }],
      orderMix: [],
      openTables: [{ id: "table", name: "H1", status: "occupied" }],
      lowStock: [],
      voids: [],
    });
    expect(dashboard.businessDate).toBe("2026-11-25");
    expect(dashboard.averageBillPaise).toBe(5000);
  });
});

describe("dashboard board", () => {
  it("reads the settled totals and the chart series the database returned", () => {
    const board = dashboardBoardSchema.parse({
      range: "day",
      businessDate: "2026-11-26",
      from: "2026-11-26",
      to: "2026-11-26",
      revenuePaise: 12000,
      revenueChangePercent: 2,
      openOrders: 1,
      kitchenLabel: "Good",
      kitchenWithin: 4,
      kitchenTotal: 5,
      todayBillCount: 2,
      todayBillChangePercent: null,
      categories: ["Mains"],
      points: [{ label: "09:00", amounts: [12000], changes: [2] }],
      score: 80,
      complaintCount: 1,
      orderCount: 2,
      complaints: [],
      items: [{ name: "Dosa", units: 3 }],
      transactions: [],
    });
    expect(board.revenuePaise).toBe(12000);
    expect(board.orderCount).toBe(2);
    expect(formatChangePercent(board.revenueChangePercent)).toBe("+2%");
    expect(formatChangePercent(null)).toBe("No comparison");
  });
});

describe("isCronAuthorized", () => {
  it("accepts only the bearer secret", () => {
    expect(
      isCronAuthorized("Bearer nightly-secret-1", "nightly-secret-1"),
    ).toBe(true);
    expect(isCronAuthorized("Bearer wrong-secret-11", "nightly-secret-1")).toBe(
      false,
    );
    expect(isCronAuthorized(null, "nightly-secret-1")).toBe(false);
    expect(isCronAuthorized("Bearer nightly-secret-1", "short")).toBe(false);
  });
});

describe("bulkBillSchema", () => {
  it("parses settled bill actions, payments, and lines for Reports > Bills", () => {
    const parsed = bulkBillSchema.parse({
      restaurantName: "Annamithra",
      legalName: null,
      gstin: "GSTIN-1",
      fssai: "FSSAI-1",
      address: "1 Harbor Road",
      totalCount: 1,
      shown: 1,
      bills: [
        {
          billId: "11111111-1111-4111-8111-11111111d001",
          billNo: "HC/2026-27/000001",
          businessDate: "2026-11-28",
          orderType: "dine_in",
          tableName: "H1",
          note: null,
          subtotalPaise: 12000,
          roundOffPaise: 0,
          totalPaise: 12000,
          discountPaise: 0,
          taxBreakup: { taxable_paise: 12000, cgst_paise: 0, sgst_paise: 0 },
          lines: [
            {
              kind: "item",
              name: "Dosa",
              variant: "Plain",
              note: null,
              qty: 1,
              amountPaise: 12000,
            },
          ],
          payments: [
            {
              id: "11111111-1111-4111-8111-11111111e001",
              method: "cash",
              amountPaise: 12000,
              providerPaymentId: null,
            },
          ],
        },
      ],
    });
    expect(parsed.bills[0]?.billId).toBe(
      "11111111-1111-4111-8111-11111111d001",
    );
    expect(parsed.bills[0]?.payments?.[0]?.method).toBe("cash");
  });
});
