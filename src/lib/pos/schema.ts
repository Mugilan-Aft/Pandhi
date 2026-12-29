import { z } from "zod";

import { orderTypes } from "@/lib/billing/schema";

export const posLineSchema = z
  .object({
    variantId: z.uuid(),
    addonIds: z.array(z.uuid()).max(30),
    qty: z.number().int().min(1).max(999),
    note: z.string().trim().max(120).optional(),
  })
  .strict();

export const placeRegisterSchema = z
  .object({
    tableId: z.uuid().nullable(),
    /** The room (AC or Non-AC). Optional; a table implies its own room. */
    floorId: z.uuid().nullable().optional(),
    /** Dine-in only: "ac" at a table, "non_ac" with no table. */
    serviceArea: z.enum(["ac", "non_ac"]).nullable().optional(),
    orderType: z.enum(orderTypes),
    lines: z.array(posLineSchema).min(1).max(80),
    customerId: z.uuid().nullable(),
    terminalId: z.uuid().nullable(),
    discountIds: z.array(z.uuid()).max(10),
    orderNote: z.string().trim().max(200),
  })
  .strict();

export const requestDiscountSchema = z
  .object({
    ruleId: z.uuid(),
    orderRef: z.string().min(1).max(80),
    subtotalPaise: z.number().int().nonnegative(),
    reason: z.string().trim().min(3).max(200),
  })
  .strict();

export const decideDiscountSchema = z
  .object({ requestId: z.uuid(), approve: z.boolean() })
  .strict();

export const paymentRemainderSchema = z
  .object({
    duePaise: z.number().int().nonnegative(),
    amounts: z.array(z.number().int().positive()).max(8),
  })
  .strict();

export const tenderResultSchema = z
  .object({
    duePaise: z.number().int().nonnegative(),
    tenderedPaise: z.number().int().nonnegative(),
  })
  .strict();

export const findCustomerSchema = z
  .object({
    phone: z.string().trim().min(8).max(20),
    name: z.string().trim().max(80),
  })
  .strict();

const money = z.number().int();

const receiptItemSchema = z.object({
  itemName: z.string(),
  variantName: z.string(),
  addons: z.array(z.string()),
  note: z.string().nullable(),
  qty: money,
  taxRateBp: money,
  ratePaise: money,
  amountPaise: money,
});

export const receiptSchema = z.object({
  restaurantName: z.string(),
  /** Set only when "Print logo on bill" is on and a logo is uploaded. */
  logoUrl: z.string().nullable().optional(),
  legalName: z.string().nullable(),
  address: z.string().nullable(),
  gstin: z.string().nullable(),
  fssai: z.string().nullable(),
  billId: z.uuid(),
  billNo: z.string(),
  /** Rev n of a bill revised before payment; 1 or absent: never revised. */
  revisionNo: z.number().int().min(1).optional(),
  note: z.string().nullable(),
  tableName: z.string().nullable(),
  /** The room of a bill without a table, such as "Non-AC Hall". */
  roomName: z.string().nullable().optional(),
  /** Dine-in only: ac at a table, non_ac with no table. */
  serviceArea: z.enum(["ac", "non_ac"]).nullable().optional(),
  orderType: z.string(),
  subtotalPaise: money,
  discountPaise: money,
  roundOffPaise: money,
  totalPaise: money,
  taxablePaise: money,
  cgstPaise: money,
  sgstPaise: money,
  igstPaise: money,
  lines: z.array(
    z.object({
      kind: z.string(),
      itemName: z.string(),
      variantName: z.string(),
      qty: money,
      note: z.string().nullable(),
      lineTotalPaise: money,
      stationName: z.string().nullable(),
    }),
  ),
  payments: z.array(
    z.object({
      id: z.uuid(),
      method: z.string(),
      amountPaise: money,
      providerPaymentId: z.string().nullable(),
    }),
  ),
  // Printed-bill details. Optional so a receipt built from a report row,
  // which lacks them, still type-checks.
  phone: z.string().nullable().optional(),
  billFooter: z.string().nullable().optional(),
  timeZone: z.string().optional(),
  settledAt: z.string().nullable().optional(),
  cashierName: z.string().nullable().optional(),
  customerName: z.string().nullable().optional(),
  customerPhone: z.string().nullable().optional(),
  servicePaise: money.optional(),
  packagingPaise: money.optional(),
  items: z.array(receiptItemSchema).optional(),
  loyalty: z
    .object({ earnedPoints: z.number().int(), balancePoints: z.number().int() })
    .nullable()
    .optional(),
  /** Characters per line on the thermal roll (Settings > Printer). */
  receiptCols: z.number().int().min(24).max(64).optional(),
});

export type Receipt = z.infer<typeof receiptSchema>;
export type ReceiptItem = z.infer<typeof receiptItemSchema>;

/** The server's receipt detail: each item line priced before tax. */
export const receiptDetailSchema = z.object({
  settled_at: z.string().nullable(),
  cashier_name: z.string().nullable(),
  customer_name: z.string().nullable(),
  customer_phone: z.string().nullable(),
  lines: z.array(
    z.object({
      item_name: z.string(),
      variant_name: z.string(),
      addons: z.array(z.string()),
      note: z.string().nullable(),
      qty: money,
      tax_rate_bp: money,
      rate_paise: money,
      amount_paise: money,
    }),
  ),
});
