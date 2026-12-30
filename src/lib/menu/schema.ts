import { parsePercent } from "@/lib/forms/units";
import { z } from "zod";

import type { Database } from "@/lib/db/database.types";

type Diet = Database["public"]["Enums"]["diet_kind"];
type DiscountKind = Database["public"]["Enums"]["discount_kind"];
type DiscountScope = Database["public"]["Enums"]["discount_scope"];
type OrderType = Database["public"]["Enums"]["order_type"];
type StaffRole = Database["public"]["Enums"]["staff_role"];

export const diets = [
  "veg",
  "non_veg",
  "egg",
] as const satisfies readonly Diet[];

export const discountKinds = [
  "percent",
  "flat",
] as const satisfies readonly DiscountKind[];

export const discountScopes = [
  "item",
  "category",
  "bill",
] as const satisfies readonly DiscountScope[];

/** Order types a menu price can be set for; aggregators are not offered. */
export const orderTypes = [
  "dine_in",
  "takeaway",
  "delivery",
] as const satisfies readonly OrderType[];

export const staffRoles = [
  "owner",
  "manager",
  "cashier",
  "captain",
  "kitchen",
  "inventory",
] as const satisfies readonly StaffRole[];

export const namedEntitySchema = z.object({
  id: z.uuid().nullable(),
  name: z.string().trim().min(1),
});

export const menuItemSchema = z.object({
  id: z.uuid().nullable(),
  name: z.string().trim().min(1, "Item name is required."),
  categoryId: z.uuid().nullable(),
  stationId: z.uuid().nullable(),
  diet: z.enum(diets),
  hsnCode: z.string(),
  taxRateBp: z.number().int().min(0).max(10000),
  taxInclusive: z.boolean(),
  imagePath: z.string(),
  active: z.boolean(),
  available: z.boolean(),
  sku: z.string(),
});

export const menuVariantSchema = z.object({
  id: z.uuid().nullable(),
  itemId: z.uuid(),
  name: z.string().trim().min(1),
  pricePaise: z.number().int().nonnegative(),
  sku: z.string(),
});

export const addonGroupSchema = z.object({
  id: z.uuid().nullable(),
  itemId: z.uuid(),
  name: z.string().trim().min(1),
  minSelect: z.number().int().nonnegative(),
  maxSelect: z.number().int().nonnegative(),
});

export const addonSchema = z.object({
  id: z.uuid().nullable(),
  groupId: z.uuid(),
  name: z.string().trim().min(1),
  pricePaise: z.number().int().nonnegative(),
});

export const orderPriceSchema = z.object({
  orderType: z.enum(orderTypes),
  variantId: z.uuid().nullable(),
  addonId: z.uuid().nullable(),
  pricePaise: z.number().int().nonnegative(),
});

/**
 * A dish with its prices, saved together. `pricePaise` is for takeaway and
 * for rooms without their own price; a null room price means it has none.
 */
export const dishSchema = menuItemSchema.extend({
  stationId: z.string().nullable().optional(),
  pricePaise: z.number().int().nonnegative(),
  roomPrices: z
    .array(
      z.object({
        floorId: z.uuid(),
        pricePaise: z.number().int().nonnegative().nullable(),
      }),
    )
    .max(50),
});

/**
 * Room price = base price plus a percentage. The percentage is only parsed
 * into basis points here; the prices are computed in Postgres.
 */
export const roomPricesFromBaseSchema = z
  .object({
    floorId: z.uuid(),
    percent: z.string(),
  })
  .transform((value, context) => {
    const percentBp = parsePercent(value.percent);
    if (percentBp === null) {
      context.addIssue({
        code: "custom",
        message: "Enter a percentage such as 10.",
      });
      return z.NEVER;
    }
    return { floorId: value.floorId, percentBp };
  });

export const quoteItemSchema = z.object({
  variantId: z.uuid(),
  addonIds: z.array(z.uuid()),
});

export const discountRuleSchema = z.object({
  id: z.uuid().nullable(),
  name: z.string().trim().min(1),
  kind: z.enum(discountKinds),
  percentBp: z.number().int().min(0).max(10000).nullable(),
  flatPaise: z.number().int().nonnegative().nullable(),
  scope: z.enum(discountScopes),
  menuItemId: z.uuid().nullable(),
  categoryId: z.uuid().nullable(),
  validFrom: z.string().nullable(),
  validUntil: z.string().nullable(),
  startMinute: z.number().int().min(0).max(1439).nullable(),
  endMinute: z.number().int().min(0).max(1439).nullable(),
  requiresManagerApproval: z.boolean(),
  caps: z.array(
    z.object({
      role: z.enum(staffRoles),
      maxPaise: z.number().int().nonnegative(),
    }),
  ),
});
