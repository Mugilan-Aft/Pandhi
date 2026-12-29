import { describe, expect, it } from "vitest";

import { restaurantBrand } from "@/themes/restaurant";
import {
  customerMenuSchema,
  customerOrderSchema,
  placeCustomerOrderSchema,
} from "@/lib/customer/schema";

const variantId = "11111111-1111-4111-8111-11111111aa13";

describe("customer order payloads", () => {
  it("reads a placed order as the database sends it", () => {
    // Refusing it would tell a guest that a saved order failed.
    expect(
      customerOrderSchema.safeParse({
        orderRef: "3b01d07f2759424aaebed5136e36cfc9",
        billNo: "HC/2026-27/000082",
        state: "new",
        totalPaise: 5000,
        lines: [
          {
            name: "Lime soda",
            variant: "Regular",
            qty: 1,
            lineTotalPaise: 5000,
          },
        ],
        canRate: false,
        rated: false,
        billRequested: false,
      }).success,
    ).toBe(true);
  });

  it("rejects a price or a phone number sent with the cart", () => {
    const parsed = placeCustomerOrderSchema.safeParse({
      token: "harbour-table-1",
      lines: [{ variantId, addonIds: [], qty: 1, pricePaise: 1 }],
      phone: "9000000001",
    });
    expect(parsed.success).toBe(false);
  });

  it("accepts a cart of variant, add-ons and quantity", () => {
    const parsed = placeCustomerOrderSchema.safeParse({
      token: "harbour-table-1",
      lines: [{ variantId, addonIds: [], qty: 1 }],
    });
    expect(parsed.success).toBe(true);
  });

  it("drops an order view that includes a phone number or a bill id", () => {
    const parsed = customerOrderSchema.safeParse({
      orderRef: "a".repeat(32),
      state: "new",
      totalPaise: 5000,
      lines: [
        {
          name: "Lime soda",
          variant: "Regular",
          qty: 1,
          lineTotalPaise: 5000,
        },
      ],
      canRate: false,
      rated: false,
      phone: "9000000001",
      billId: "11111111-1111-4111-8111-11111111d001",
    });
    expect(parsed.success).toBe(false);
  });

  it("drops a menu that includes another table or a phone number", () => {
    const parsed = customerMenuSchema.safeParse({
      tableName: "H1",
      restaurantName: "Annamithra",
      primary: restaurantBrand.primary,
      logo: "brand/harbour.svg",
      razorpay: false,
      needsApproval: false,
      items: [],
      phone: "9000000001",
      tables: ["H2"],
    });
    expect(parsed.success).toBe(false);
  });
});
