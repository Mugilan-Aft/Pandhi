import { z } from "zod";

const cellSchema = z.union([z.string(), z.number(), z.null()]);

export const dashboardSchema = z
  .object({
    businessDate: z.string(),
    salesPaise: z.number().int(),
    billCount: z.number().int(),
    averageBillPaise: z.number().int(),
    topItems: z.array(
      z
        .object({
          id: z.string(),
          name: z.string(),
          qty: z.number().int(),
          amountPaise: z.number().int(),
        })
        .strict(),
    ),
    paymentMix: z.array(
      z
        .object({
          id: z.string(),
          label: z.string(),
          amountPaise: z.number().int(),
        })
        .strict(),
    ),
    orderMix: z.array(
      z
        .object({
          id: z.string(),
          label: z.string(),
          billCount: z.number().int(),
          amountPaise: z.number().int(),
        })
        .strict(),
    ),
    openTables: z.array(
      z
        .object({
          id: z.string(),
          name: z.string(),
          status: z.string(),
        })
        .strict(),
    ),
    lowStock: z.array(
      z
        .object({
          id: z.string(),
          name: z.string(),
          onHand: z.string(),
          minLevel: z.string(),
          unit: z.string(),
        })
        .strict(),
    ),
    voids: z.array(
      z
        .object({
          id: z.string(),
          billNo: z.string(),
          status: z.string(),
          amountPaise: z.number().int(),
        })
        .strict(),
    ),
  })
  .strict();

export type DashboardToday = z.infer<typeof dashboardSchema>;

export const boardRanges = ["day", "month", "year", "all", "custom"] as const;

export type BoardRange = (typeof boardRanges)[number];

const boardPointSchema = z
  .object({
    label: z.string(),
    amounts: z.array(z.number().int()),
    changes: z.array(z.number().int().nullable()),
  })
  .strict();

export const dashboardBoardSchema = z
  .object({
    range: z.enum(boardRanges),
    businessDate: z.string(),
    from: z.string(),
    to: z.string(),
    revenuePaise: z.number().int(),
    revenueChangePercent: z.number().int().nullable(),
    openOrders: z.number().int(),
    kitchenLabel: z.enum(["Good", "Fair", "Slow"]).nullable(),
    kitchenWithin: z.number().int(),
    kitchenTotal: z.number().int(),
    todayBillCount: z.number().int(),
    todayBillChangePercent: z.number().int().nullable(),
    categories: z.array(z.string()),
    points: z.array(boardPointSchema),
    score: z.number().int().nullable(),
    complaintCount: z.number().int(),
    orderCount: z.number().int(),
    complaints: z.array(
      z
        .object({
          id: z.string(),
          source: z.enum(["feedback", "bill"]),
          title: z.string(),
          detail: z.string(),
        })
        .strict(),
    ),
    items: z.array(
      z
        .object({
          name: z.string(),
          units: z.number().int(),
        })
        .strict(),
    ),
    transactions: z.array(
      z
        .object({
          id: z.string(),
          billNo: z.string(),
          customerName: z.string(),
          phone: z.string().nullable(),
          items: z.string(),
          totalPaise: z.number().int(),
          status: z.string(),
          categories: z.array(z.string()),
        })
        .strict(),
    ),
  })
  .strict();

export type DashboardBoard = z.infer<typeof dashboardBoardSchema>;

export const reportKinds = [
  "sales",
  "item",
  "category",
  "hourly",
  "gst",
  "discount",
  "payment",
  "void",
  "shift",
  "staff",
  "valuation",
  "consumption",
  "purchase",
  "wastage",
  "expense",
  "pnl",
] as const;

export type ReportKind = (typeof reportKinds)[number];

export const reportKindLabel: Record<ReportKind, string> = {
  sales: "Sales summary",
  item: "Item-wise",
  category: "Category-wise",
  hourly: "Hourly",
  gst: "GST summary",
  discount: "Discount",
  payment: "Payment mode",
  void: "Void and return",
  shift: "Shift",
  staff: "Staff performance",
  valuation: "Inventory valuation",
  consumption: "Consumption vs sales",
  purchase: "Purchase",
  wastage: "Wastage",
  expense: "Expense",
  pnl: "Profit and loss",
};

const totalsSchema = z
  .object({
    salesPaise: z.number().int().optional(),
    billCount: z.number().int().optional(),
    averageBillPaise: z.number().int().optional(),
    discountPaise: z.number().int().optional(),
    taxablePaise: z.number().int().optional(),
    cgstPaise: z.number().int().optional(),
    sgstPaise: z.number().int().optional(),
    igstPaise: z.number().int().optional(),
    revenuePaise: z.number().int().optional(),
    cogsPaise: z.number().int().optional(),
    expensePaise: z.number().int().optional(),
    profitPaise: z.number().int().optional(),
    purchasePaise: z.number().int().optional(),
    wastagePaise: z.number().int().optional(),
    valuationPaise: z.number().int().optional(),
  })
  .strict();

export const reportSchema = z
  .object({
    kind: z.string(),
    from: z.string(),
    to: z.string(),
    totalCount: z.number().int(),
    totals: totalsSchema,
    rows: z.array(z.record(z.string(), cellSchema)),
    assumptions: z.array(z.string()),
  })
  .strict();

export type ReportResult = z.infer<typeof reportSchema>;

export const directorySchema = z
  .object({
    terminals: z.array(z.object({ id: z.string(), name: z.string() }).strict()),
    staff: z.array(
      z
        .object({
          userId: z.string(),
          displayName: z.string().default(""),
          role: z.string(),
          email: z.string().nullable(),
        })
        .strict(),
    ),
  })
  .strict();

export type ReportDirectory = z.infer<typeof directorySchema>;

export const bulkBillSchema = z
  .object({
    restaurantName: z.string(),
    legalName: z.string().nullable().optional(),
    gstin: z.string().nullable(),
    fssai: z.string().nullable(),
    address: z.string().nullable(),
    phone: z.string().nullable().optional(),
    totalCount: z.number().int(),
    shown: z.number().int(),
    bills: z.array(
      z
        .object({
          billId: z.string(),
          billNo: z.string(),
          businessDate: z.string(),
          orderType: z.string(),
          tableName: z.string().nullable().optional(),
          note: z.string().nullable().optional(),
          subtotalPaise: z.number().int().optional(),
          roundOffPaise: z.number().int().optional(),
          totalPaise: z.number().int(),
          discountPaise: z.number().int(),
          taxBreakup: z.record(z.string(), z.number().int()),
          lines: z.array(
            z
              .object({
                kind: z.string().optional(),
                name: z.string(),
                variant: z.string(),
                note: z.string().nullable().optional(),
                qty: z.number().int(),
                amountPaise: z.number().int(),
              })
              .strict(),
          ),
          payments: z
            .array(
              z
                .object({
                  id: z.string(),
                  method: z.string(),
                  amountPaise: z.number().int(),
                  providerPaymentId: z.string().nullable(),
                })
                .strict(),
            )
            .optional(),
        })
        .strict(),
    ),
  })
  .strict();

export type BulkBills = z.infer<typeof bulkBillSchema>;

export function isCronAuthorized(
  header: string | null,
  secret: string | undefined,
): boolean {
  return (
    typeof secret === "string" &&
    secret.length >= 16 &&
    header === `Bearer ${secret}`
  );
}

/** One staff member's exceptions: count and value of each kind of action. */
export const exceptionRowSchema = z
  .object({
    staffId: z.string().nullable(),
    name: z.string(),
    role: z.string().nullable(),
    discountCount: z.number().int(),
    discountPaise: z.number().int(),
    editCount: z.number().int(),
    editPaise: z.number().int(),
    deleteCount: z.number().int(),
    deletePaise: z.number().int(),
    returnCount: z.number().int(),
    returnPaise: z.number().int(),
    refundCount: z.number().int(),
    refundPaise: z.number().int(),
    wastageCount: z.number().int(),
    wastagePaise: z.number().int(),
    upiNoUtrCount: z.number().int(),
    upiNoUtrPaise: z.number().int(),
    printChangeCount: z.number().int(),
    printChangePaise: z.number().int(),
  })
  .strict();

export const exceptionSummarySchema = z
  .object({
    from: z.string(),
    to: z.string(),
    rows: z.array(exceptionRowSchema),
  })
  .strict();

export type ExceptionRow = z.infer<typeof exceptionRowSchema>;
export type ExceptionSummary = z.infer<typeof exceptionSummarySchema>;

/** The exception kinds, in the order the report shows them. */
export const exceptionKinds = [
  { key: "discount", label: "Discounts" },
  { key: "edit", label: "Bill edits" },
  { key: "delete", label: "Deleted bills" },
  { key: "return", label: "Returns" },
  { key: "refund", label: "Refunds" },
  { key: "wastage", label: "Wastage" },
  { key: "upiNoUtr", label: "UPI without UTR" },
  { key: "printChange", label: "Changed after print" },
] as const;

export type ExceptionKind = (typeof exceptionKinds)[number]["key"];

export function exceptionCell(
  row: ExceptionRow,
  kind: ExceptionKind,
): { count: number; paise: number } {
  const counts: Record<ExceptionKind, [number, number]> = {
    discount: [row.discountCount, row.discountPaise],
    edit: [row.editCount, row.editPaise],
    delete: [row.deleteCount, row.deletePaise],
    return: [row.returnCount, row.returnPaise],
    refund: [row.refundCount, row.refundPaise],
    wastage: [row.wastageCount, row.wastagePaise],
    upiNoUtr: [row.upiNoUtrCount, row.upiNoUtrPaise],
    printChange: [row.printChangeCount, row.printChangePaise],
  };
  const [count, paise] = counts[kind];
  return { count, paise };
}
