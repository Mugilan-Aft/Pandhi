import { z } from "zod";

/** What app.place_customer_order answers when the menu changed meanwhile. */
export const PRICES_CHANGED_MESSAGE =
  "Prices changed. Please check your order.";

const hexColour = z.string().regex(/^#[0-9A-Fa-f]{6}$/);
const safePath = z.string().regex(/^[A-Za-z0-9_./-]+$/);

export const customerLineSchema = z
  .object({
    variantId: z.uuid(),
    addonIds: z.array(z.uuid()).max(8),
    /** The price of one, with add-ons, as the phone showed it. */
    seenUnitPaise: z.number().int().nonnegative().optional(),
    qty: z.number().int().min(1).max(20),
  })
  .strict();

export const customerCartSchema = z.array(customerLineSchema).max(20);

export const placeCustomerOrderSchema = z
  .object({
    token: z.string().trim().min(1).max(80),
    lines: customerCartSchema.min(1),
  })
  .strict();

export const customerTokenSchema = z.string().trim().min(1).max(80);

export const customerOrderRefSchema = z.string().regex(/^[0-9a-f]{32}$/);

export const customerServiceSchema = z
  .object({
    token: customerTokenSchema,
    kind: z.enum(["call_staff", "request_bill"]),
  })
  .strict();

export const customerFeedbackSchema = z
  .object({
    token: customerTokenSchema,
    orderRef: customerOrderRefSchema,
    rating: z.number().int().min(1).max(5),
    comment: z.string().trim().max(500),
  })
  .strict();

const menuAddonSchema = z
  .object({
    id: z.uuid(),
    name: z.string(),
    groupName: z.string(),
    minSelect: z.number().int(),
    maxSelect: z.number().int(),
    pricePaise: z.number().int(),
  })
  .strict();

const menuItemSchema = z
  .object({
    id: z.uuid(),
    name: z.string(),
    diet: z.string(),
    categoryName: z.string().nullable(),
    /** False when the Menu tab has marked the item unavailable. */
    available: z.boolean().optional(),
    imagePath: z.string().nullable().optional(),
    imageUrl: z.string().nullable().optional(),
    variants: z.array(
      z
        .object({
          id: z.uuid(),
          name: z.string(),
          pricePaise: z.number().int(),
        })
        .strict(),
    ),
    addons: z.array(menuAddonSchema),
  })
  .strict();

export const customerMenuSchema = z
  .object({
    tableName: z.string().min(1),
    floorName: z.string().nullable().optional(),
    restaurantName: z.string().min(1),
    primary: hexColour.nullable(),
    logo: safePath.nullable(),
    razorpay: z.boolean(),
    needsApproval: z.boolean(),
    items: z.array(menuItemSchema),
  })
  .strict();

export const customerOrderSchema = z
  .object({
    orderRef: customerOrderRefSchema,
    billNo: z.string().optional(),
    state: z.enum([
      "waiting",
      "received",
      "new",
      "preparing",
      "ready",
      "served",
      "settled",
    ]),
    totalPaise: z.number().int(),
    lines: z.array(
      z
        .object({
          name: z.string(),
          variant: z.string(),
          qty: z.number().int(),
          lineTotalPaise: z.number().int(),
        })
        .strict(),
    ),
    canRate: z.boolean(),
    rated: z.boolean(),
    /** The guest asked for the bill and nobody has handled it yet. */
    billRequested: z.boolean().optional(),
  })
  .strict();

export type CustomerMenu = z.infer<typeof customerMenuSchema>;
export type CustomerOrder = z.infer<typeof customerOrderSchema>;
export type CustomerCartLine = z.infer<typeof customerLineSchema>;
