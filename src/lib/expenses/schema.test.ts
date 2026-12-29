import { describe, expect, it } from "vitest";

import { expenseDirectorySchema } from "@/lib/expenses/schema";

const categoryId = "11111111-1111-4111-8111-11111111e301";
const expenseId = "11111111-1111-4111-8111-11111111e311";

describe("expenseDirectorySchema", () => {
  it("validates expense directory rows with integer paise", () => {
    expect(
      expenseDirectorySchema.safeParse({
        approvalLimitPaise: 50000,
        categories: [{ id: categoryId, name: "Dairy", active: true }],
        vendors: [],
        expenses: [
          {
            id: expenseId,
            categoryName: "Dairy",
            vendorName: null,
            amountPaise: 15000,
            paymentMode: "cash",
            status: "approved",
            note: "Morning milk",
            attachmentPath: null,
            recurrence: "daily",
            nextDueOn: "2026-11-26",
            isTemplate: false,
            businessDate: "2026-11-25",
            shiftId: null,
          },
        ],
      }).success,
    ).toBe(true);
  });

  it("rejects non-integer paise or invalid payment modes", () => {
    expect(
      expenseDirectorySchema.safeParse({
        approvalLimitPaise: 50000,
        categories: [],
        vendors: [],
        expenses: [
          {
            id: expenseId,
            categoryName: "Dairy",
            vendorName: null,
            amountPaise: 150.5,
            paymentMode: "crypto",
            status: "approved",
            note: null,
            attachmentPath: null,
            recurrence: "none",
            nextDueOn: null,
            isTemplate: false,
            businessDate: "2026-11-25",
            shiftId: null,
          },
        ],
      }).success,
    ).toBe(false);
  });
});
