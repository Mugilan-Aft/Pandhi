import { z } from "zod";

export const shiftChecklistTaskSchema = z
  .object({
    id: z.uuid(),
    label: z.string(),
  })
  .strict();

export type ShiftChecklistTask = z.infer<typeof shiftChecklistTaskSchema>;

export const shiftChecklistsSchema = z
  .object({
    opening: z.array(shiftChecklistTaskSchema),
    closing: z.array(shiftChecklistTaskSchema),
  })
  .strict();

export type ShiftChecklists = z.infer<typeof shiftChecklistsSchema>;

export const cashDenominationsSchema = z
  .object({
    n500: z.number().int().min(0),
    n200: z.number().int().min(0),
    n100: z.number().int().min(0),
    n50: z.number().int().min(0),
    n20: z.number().int().min(0),
    n10: z.number().int().min(0),
    coinsPaise: z.number().int().min(0),
  })
  .strict();

export type CashDenominations = z.infer<typeof cashDenominationsSchema>;

export const shiftReportSchema = z
  .object({
    shiftId: z.uuid(),
    terminalId: z.uuid(),
    terminalName: z.string(),
    status: z.enum(["open", "closed"]),
    businessDate: z.string(),
    openedAt: z.string(),
    closedAt: z.string().nullable(),
    openingCashPaise: z.number().int(),
    cashPaymentsPaise: z.number().int(),
    cashDropsPaise: z.number().int(),
    cashExpensesPaise: z.number().int(),
    expectedCashPaise: z.number().int(),
    countedCashPaise: z.number().int().nullable(),
    variancePaise: z.number().int().nullable(),
    handoverNote: z.string().nullable(),
    openingChecklist: z.array(shiftChecklistTaskSchema).default([]),
    closingChecklist: z.array(shiftChecklistTaskSchema).default([]),
    closingDenominations: cashDenominationsSchema.nullable().optional(),
    paymentMix: z.array(
      z
        .object({
          method: z.string(),
          channelLabel: z.string().nullable(),
          amountPaise: z.number().int(),
        })
        .strict(),
    ),
  })
  .strict();

export type ShiftReport = z.infer<typeof shiftReportSchema>;

export const shiftDeskSchema = z
  .object({
    openShift: shiftReportSchema.nullable(),
    canEditChecklists: z.boolean().default(false),
    checklists: shiftChecklistsSchema.default({ opening: [], closing: [] }),
    recent: z.array(shiftReportSchema),
  })
  .strict();

export type ShiftDesk = z.infer<typeof shiftDeskSchema>;
