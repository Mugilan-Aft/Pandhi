import { z } from "zod";

export const expenseDirectorySchema = z
  .object({
    approvalLimitPaise: z.number().int(),
    categories: z.array(
      z
        .object({
          id: z.uuid(),
          name: z.string(),
          active: z.boolean(),
        })
        .strict(),
    ),
    vendors: z.array(
      z
        .object({
          id: z.uuid(),
          name: z.string(),
        })
        .strict(),
    ),
    expenses: z.array(
      z
        .object({
          id: z.uuid(),
          categoryName: z.string(),
          vendorName: z.string().nullable(),
          amountPaise: z.number().int(),
          paymentMode: z.enum(["cash", "card", "upi", "other"]),
          status: z.enum(["pending", "approved", "rejected"]),
          note: z.string().nullable(),
          attachmentPath: z.string().nullable(),
          recurrence: z.enum(["none", "daily", "weekly", "monthly"]),
          nextDueOn: z.string().nullable(),
          isTemplate: z.boolean(),
          businessDate: z.string(),
          shiftId: z.string().nullable(),
        })
        .strict(),
    ),
  })
  .strict();

export type ExpenseDirectory = z.infer<typeof expenseDirectorySchema>;
