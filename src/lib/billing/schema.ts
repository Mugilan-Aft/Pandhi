import { z } from "zod";

import type { Database, Json } from "@/lib/db/database.types";

export type OrderType = Database["public"]["Enums"]["order_type"];
export type PaymentMethod = Database["public"]["Enums"]["payment_method"];

/**
 * The order types staff can take. "aggregator" stays in the database enum for
 * bills recorded before aggregator channels were removed, but no staff screen
 * or input accepts it.
 */
export const orderTypes = [
  "dine_in",
  "takeaway",
  "delivery",
] as const satisfies readonly OrderType[];

export const paymentMethods = [
  "cash",
  "card",
  "upi",
  "wallet",
  "loyalty",
  "other",
] as const satisfies readonly Database["public"]["Enums"]["payment_method"][];

const billLineSchema = z
  .object({
    variantId: z.uuid(),
    addonIds: z.array(z.uuid()).max(30),
    qty: z.number().int().min(1).max(999),
  })
  .strict();

const paymentSchema = z
  .object({
    method: z.enum(paymentMethods),
    amountPaise: z.number().int().positive(),
    reference: z.string().trim().max(80).optional(),
    channelId: z.uuid().optional(),
    utrLast4: z
      .string()
      .regex(/^[0-9]{4}$/)
      .optional(),
    /** UPI without a UTR: why. The server requires it and logs it. */
    noUtrReason: z.string().trim().min(1).max(200).optional(),
  })
  .strict();

export const placeOrderSchema = z
  .object({
    tableId: z.uuid().nullable(),
    orderType: z.enum(orderTypes),
    lines: z.array(billLineSchema).min(1).max(80),
    customerId: z.uuid().nullable(),
    terminalId: z.uuid().nullable(),
    discountIds: z.array(z.uuid()).max(10),
  })
  .strict();

export const addItemsSchema = z
  .object({
    billId: z.uuid(),
    lines: z.array(billLineSchema).min(1).max(80),
  })
  .strict();

export const previewBillSchema = z
  .object({
    lines: z.array(billLineSchema).min(1).max(80),
    orderType: z.enum(orderTypes),
    discountIds: z.array(z.uuid()).max(10),
    customerId: z.uuid().nullable().optional(),
    /** The room; an AC room may price items differently. */
    floorId: z.uuid().nullable().optional(),
  })
  .strict();

export const settleBillSchema = z
  .object({
    billId: z.uuid(),
    payments: z.array(paymentSchema).min(1).max(8),
    /** Only when the bill changed after it was printed: why. */
    changeReason: z.string().trim().min(3).max(200).optional(),
    /** The revision the payment screen showed (docs/bill-revisions.md). */
    expectedRevision: z.number().int().min(1).optional(),
  })
  .strict();

export const billReasonCodes = [
  "wrong_item",
  "wrong_table",
  "customer_changed_mind",
  "quality",
  "duplicate",
  "other",
] as const;

export const billActionSchema = z
  .object({
    billId: z.uuid(),
    reasonCode: z.enum(billReasonCodes),
    reason: z.string().trim().min(1).max(200),
  })
  .strict();

export const approveBillSchema = z
  .object({
    requestId: z.uuid(),
  })
  .strict();

export const billRequestSchema = z
  .object({
    billId: z.uuid(),
    action: z.enum(["void", "return", "edit"]),
    reasonCode: z.enum(billReasonCodes),
    reason: z.string().trim().min(1).max(200),
  })
  .strict();

export type PlaceOrderInput = z.infer<typeof placeOrderSchema>;
export type AddItemsInput = z.infer<typeof addItemsSchema>;
export type PreviewBillInput = z.infer<typeof previewBillSchema>;
export type SettleBillInput = z.infer<typeof settleBillSchema>;
export type BillActionInput = z.infer<typeof billActionSchema>;
export type BillRequestInput = z.infer<typeof billRequestSchema>;

export function toLinePayload(lines: z.infer<typeof billLineSchema>[]): Json {
  return lines.map((line) => ({
    variant_id: line.variantId,
    addon_ids: line.addonIds,
    qty: line.qty,
  }));
}

export function toPaymentPayload(
  payments: z.infer<typeof paymentSchema>[],
): Json {
  return payments.map((payment) => ({
    method: payment.method,
    amount_paise: payment.amountPaise,
    reference: payment.reference ?? "",
    channel_id: payment.channelId ?? "",
    utr_last4: payment.utrLast4 ?? "",
    no_utr_reason: payment.noUtrReason ?? "",
  }));
}
