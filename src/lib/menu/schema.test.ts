import { describe, expect, it } from "vitest";

import {
  dishSchema,
  addonGroupSchema,
  addonSchema,
  discountRuleSchema,
  menuItemSchema,
  menuVariantSchema,
  orderPriceSchema,
  roomPricesFromBaseSchema,
} from "@/lib/menu/schema";

const itemId = "11111111-1111-4111-8111-11111111aa03";
const categoryId = "11111111-1111-4111-8111-11111111aa02";
const stationId = "11111111-1111-4111-8111-11111111aa01";
const variantId = "11111111-1111-4111-8111-11111111aa04";
const groupId = "11111111-1111-4111-8111-11111111aa05";

describe("discountRuleSchema", () => {
  const baseDiscount = {
    id: null,
    name: "Staff meal 10%",
    kind: "percent" as const,
    percentBp: 1000,
    flatPaise: null,
    scope: "bill" as const,
    menuItemId: null,
    categoryId: null,
    validFrom: "2026-11-01",
    validUntil: "2026-12-31",
    startMinute: 540,
    endMinute: 1320,
    requiresManagerApproval: false,
    caps: [
      { role: "cashier" as const, maxPaise: 5000 },
      { role: "manager" as const, maxPaise: 50000 },
    ],
  };

  it("accepts valid percentage and flat discount rules with role caps", () => {
    expect(discountRuleSchema.safeParse(baseDiscount).success).toBe(true);
    expect(
      discountRuleSchema.safeParse({
        ...baseDiscount,
        kind: "flat",
        percentBp: null,
        flatPaise: 5000,
        scope: "item",
        menuItemId: itemId,
        requiresManagerApproval: true,
      }).success,
    ).toBe(true);
  });

  it("rejects out-of-range percentages, negative caps, or invalid minutes", () => {
    expect(
      discountRuleSchema.safeParse({ ...baseDiscount, percentBp: 10001 })
        .success,
    ).toBe(false);
    expect(
      discountRuleSchema.safeParse({ ...baseDiscount, flatPaise: -1 }).success,
    ).toBe(false);
    expect(
      discountRuleSchema.safeParse({ ...baseDiscount, endMinute: 1440 })
        .success,
    ).toBe(false);
    expect(
      discountRuleSchema.safeParse({
        ...baseDiscount,
        caps: [{ role: "cashier", maxPaise: -10 }],
      }).success,
    ).toBe(false);
    expect(
      discountRuleSchema.safeParse({ ...baseDiscount, name: "   " }).success,
    ).toBe(false);
  });
});

describe("menu validation schemas", () => {
  it("validates menu items and tax rate bounds", () => {
    const validItem = {
      id: null,
      name: "Masala dosa",
      categoryId,
      stationId,
      diet: "veg" as const,
      hsnCode: "996331",
      taxRateBp: 500,
      taxInclusive: false,
      imagePath: "",
      active: true,
      available: true,
      sku: "DOSA-1",
    };
    expect(menuItemSchema.safeParse(validItem).success).toBe(true);
    expect(
      menuItemSchema.safeParse({ ...validItem, taxRateBp: 10001 }).success,
    ).toBe(false);
    expect(
      menuItemSchema.safeParse({ ...validItem, taxRateBp: -1 }).success,
    ).toBe(false);
    expect(menuItemSchema.safeParse({ ...validItem, name: " " }).success).toBe(
      false,
    );
  });

  it("validates variants, addon groups, addons, and order prices", () => {
    expect(
      menuVariantSchema.safeParse({
        id: null,
        itemId,
        name: "Regular",
        pricePaise: 12000,
        sku: "REG",
      }).success,
    ).toBe(true);
    expect(
      menuVariantSchema.safeParse({
        id: null,
        itemId,
        name: "Regular",
        pricePaise: -1,
        sku: "REG",
      }).success,
    ).toBe(false);
    expect(
      addonGroupSchema.safeParse({
        id: null,
        itemId,
        name: "Extras",
        minSelect: 0,
        maxSelect: 2,
      }).success,
    ).toBe(true);
    expect(
      addonSchema.safeParse({
        id: null,
        groupId,
        name: "Ghee",
        pricePaise: 2000,
      }).success,
    ).toBe(true);
    expect(
      orderPriceSchema.safeParse({
        orderType: "delivery",
        variantId,
        addonId: null,
        pricePaise: 11000,
      }).success,
    ).toBe(true);
  });
});

describe("room prices", () => {
  const floorId = "11111111-1111-4111-8111-1111111111f1";

  it("takes a room price in paise, or null to fall back", () => {
    const dish = (pricePaise: number | null) =>
      dishSchema.safeParse({
        id: null,
        name: "Dosa",
        categoryId: null,
        stationId: floorId,
        diet: "veg",
        hsnCode: "",
        taxRateBp: 500,
        taxInclusive: false,
        imagePath: "",
        active: true,
        available: true,
        sku: "",
        pricePaise: 10000,
        roomPrices: [{ floorId, pricePaise }],
      }).success;
    expect(dish(15000)).toBe(true);
    expect(dish(null)).toBe(true);
    expect(dish(12.5)).toBe(false);
    expect(dish(-1)).toBe(false);
  });

  it("takes a whole percentage as basis points within limits", () => {
    expect(
      roomPricesFromBaseSchema.parse({ floorId, percent: "10" }).percentBp,
    ).toBe(1000);
    expect(
      roomPricesFromBaseSchema.parse({ floorId, percent: "12.5" }).percentBp,
    ).toBe(1250);
    expect(
      roomPricesFromBaseSchema.safeParse({ floorId, percent: "abc" }).success,
    ).toBe(false);
  });
});
