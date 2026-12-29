import { describe, expect, it } from "vitest";

import {
  findCustomerSchema,
  paymentRemainderSchema,
  requestDiscountSchema,
  placeRegisterSchema,
  receiptSchema,
  tenderResultSchema,
} from "@/lib/pos/schema";

const variantId = "11111111-1111-4111-8111-11111111aa04";
const billId = "11111111-1111-4111-8111-11111111d001";
const ruleId = "11111111-1111-4111-8111-11111111aa0f";

describe("POS register validation schemas", () => {
  it("validates register order placement and rejects client prices", () => {
    expect(
      placeRegisterSchema.safeParse({
        tableId: null,
        orderType: "dine_in",
        lines: [{ variantId, addonIds: [], qty: 2, note: "Less oil" }],
        customerId: null,
        terminalId: null,
        discountIds: [ruleId],
        orderNote: "Birthday table",
      }).success,
    ).toBe(true);

    // A Non-AC dine-in bill names its room instead of a table.
    expect(
      placeRegisterSchema.safeParse({
        tableId: null,
        floorId: "11111111-1111-4111-8111-1111111111f1",
        orderType: "dine_in",
        lines: [{ variantId, addonIds: [], qty: 1 }],
        customerId: null,
        terminalId: null,
        discountIds: [],
        orderNote: "",
      }).success,
    ).toBe(true);

    expect(
      placeRegisterSchema.safeParse({
        tableId: null,
        orderType: "dine_in",
        lines: [{ variantId, addonIds: [], qty: 1, unitPrice: 1 }],
        customerId: null,
        terminalId: null,
        discountIds: [],
        orderNote: "",
      }).success,
    ).toBe(false);
  });

  it("validates a discount request, tender, remainder, and customer lookup", () => {
    const asked = { ruleId, orderRef: "line-a", subtotalPaise: 12000 };
    expect(
      requestDiscountSchema.safeParse({ ...asked, reason: "Regular guest" })
        .success,
    ).toBe(true);
    expect(
      requestDiscountSchema.safeParse({ ...asked, reason: " a " }).success,
    ).toBe(false);
    expect(
      paymentRemainderSchema.safeParse({
        duePaise: 12000,
        amounts: [6000, 6000],
      }).success,
    ).toBe(true);
    expect(
      paymentRemainderSchema.safeParse({
        duePaise: 12000,
        amounts: [0],
      }).success,
    ).toBe(false);
    expect(
      tenderResultSchema.safeParse({
        duePaise: 6000,
        tenderedPaise: 10000,
      }).success,
    ).toBe(true);
    expect(
      findCustomerSchema.safeParse({ phone: "9000000001", name: "Guest" })
        .success,
    ).toBe(true);
    expect(
      findCustomerSchema.safeParse({ phone: "123", name: "Guest" }).success,
    ).toBe(false);
  });

  it("validates server receipt snapshots", () => {
    expect(
      receiptSchema.safeParse({
        restaurantName: "Annamithra",
        legalName: "Annamithra",
        address: "1 Temple Street",
        gstin: "33AABCU9603R1ZX",
        fssai: "12345678901234",
        billId,
        billNo: "HC/2026-27/000001",
        note: null,
        tableName: "H1",
        orderType: "dine_in",
        subtotalPaise: 12000,
        discountPaise: 0,
        roundOffPaise: 0,
        totalPaise: 12000,
        taxablePaise: 12000,
        cgstPaise: 0,
        sgstPaise: 0,
        igstPaise: 0,
        lines: [
          {
            kind: "item",
            itemName: "Masala dosa",
            variantName: "Regular",
            qty: 1,
            note: null,
            lineTotalPaise: 12000,
            stationName: "Kitchen",
          },
        ],
        payments: [
          {
            id: "11111111-1111-4111-8111-11111111c0e1",
            method: "cash",
            amountPaise: 12000,
            providerPaymentId: null,
          },
        ],
      }).success,
    ).toBe(true);
  });
});
