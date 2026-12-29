import { describe, expect, it } from "vitest";

import {
  addItemsSchema,
  approveBillSchema,
  billActionSchema,
  billRequestSchema,
  placeOrderSchema,
  previewBillSchema,
  settleBillSchema,
  toLinePayload,
  toPaymentPayload,
} from "@/lib/billing/schema";

const line = {
  variantId: "11111111-1111-4111-8111-11111111aa04",
  addonIds: ["11111111-1111-4111-8111-11111111aa06"],
  qty: 1,
};

const billId = "11111111-1111-4111-8111-11111111d001";
const discountId = "11111111-1111-4111-8111-11111111aa0e";
const channelId = "11111111-1111-4111-8111-11111111c0a1";

describe("billing validation schemas", () => {
  it("rejects a line that tries to name its own price", () => {
    const parsed = placeOrderSchema.safeParse({
      tableId: null,
      orderType: "takeaway",
      lines: [{ ...line, unitPrice: 1, lineTotal: 1 }],
      customerId: null,
      terminalId: null,
      discountIds: [],
    });

    expect(parsed.success).toBe(false);
  });

  it("enforces quantity and line limits on placeOrder, addItems, and previewBill", () => {
    expect(
      previewBillSchema.safeParse({
        lines: [line],
        orderType: "dine_in",
        discountIds: [discountId],
        customerId: null,
      }).success,
    ).toBe(true);
    // The AC room re-quotes at its own prices.
    expect(
      previewBillSchema.safeParse({
        lines: [line],
        orderType: "dine_in",
        discountIds: [],
        floorId: "11111111-1111-4111-8111-1111111111f1",
      }).success,
    ).toBe(true);
    expect(
      previewBillSchema.safeParse({
        lines: [],
        orderType: "dine_in",
        discountIds: [],
      }).success,
    ).toBe(false);
    expect(
      addItemsSchema.safeParse({
        billId,
        lines: [{ ...line, qty: 0 }],
      }).success,
    ).toBe(false);
    expect(
      addItemsSchema.safeParse({
        billId,
        lines: [{ ...line, qty: 1000 }],
      }).success,
    ).toBe(false);
    expect(
      placeOrderSchema.safeParse({
        tableId: null,
        orderType: "dine_in",
        lines: [line],
        customerId: null,
        terminalId: null,
        discountIds: Array.from({ length: 11 }, () => discountId),
      }).success,
    ).toBe(false);
  });

  it("sends only the variant, add-ons, and quantity", () => {
    expect(toLinePayload([line])).toEqual([
      {
        variant_id: line.variantId,
        addon_ids: line.addonIds,
        qty: 1,
      },
    ]);
  });

  it("validates split payments including loyalty and UPI metadata", () => {
    expect(
      settleBillSchema.safeParse({
        billId,
        payments: [
          { method: "cash", amountPaise: 5000, reference: "drawer-1" },
          {
            method: "upi",
            amountPaise: 4000,
            channelId,
            utrLast4: "4321",
          },
          { method: "loyalty", amountPaise: 3000 },
        ],
      }).success,
    ).toBe(true);

    expect(
      toPaymentPayload([
        { method: "upi", amountPaise: 4000, channelId, utrLast4: "4321" },
      ]),
    ).toEqual([
      {
        method: "upi",
        amount_paise: 4000,
        reference: "",
        channel_id: channelId,
        utr_last4: "4321",
        no_utr_reason: "",
      },
    ]);
    expect(
      toPaymentPayload([
        {
          method: "upi",
          amountPaise: 4000,
          channelId,
          noUtrReason: "Merchant app is slow",
        },
      ]),
    ).toEqual([
      {
        method: "upi",
        amount_paise: 4000,
        reference: "",
        channel_id: channelId,
        utr_last4: "",
        no_utr_reason: "Merchant app is slow",
      },
    ]);
  });

  it("rejects a settlement payload that includes a total, zero amount, or bad UTR", () => {
    expect(
      settleBillSchema.safeParse({
        billId,
        payments: [{ method: "cash", amountPaise: 14000, total: 1 }],
      }).success,
    ).toBe(false);
    expect(
      settleBillSchema.safeParse({
        billId,
        payments: [{ method: "cash", amountPaise: 0 }],
      }).success,
    ).toBe(false);
    expect(
      settleBillSchema.safeParse({
        billId,
        payments: [{ method: "upi", amountPaise: 5000, utrLast4: "12a4" }],
      }).success,
    ).toBe(false);
  });

  it("validates bill void/return/edit and approval schemas", () => {
    expect(
      billActionSchema.safeParse({
        billId,
        reasonCode: "wrong_table",
        reason: "Wrong table selected",
      }).success,
    ).toBe(true);
    expect(
      billActionSchema.safeParse({
        billId,
        reasonCode: "wrong_table",
        reason: "   ",
      }).success,
    ).toBe(false);
    expect(approveBillSchema.safeParse({ requestId: billId }).success).toBe(
      true,
    );
    expect(
      settleBillSchema.safeParse({
        billId,
        payments: [{ method: "cash", amountPaise: 100 }],
        changeReason: "ok",
      }).success,
    ).toBe(false);
    expect(
      billRequestSchema.safeParse({
        billId,
        action: "void",
        reasonCode: "duplicate",
        reason: "Double punched",
      }).success,
    ).toBe(true);
  });
});
