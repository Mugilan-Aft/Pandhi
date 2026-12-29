import { z } from "zod";

const qtyText = z.string().regex(/^-?\d+(\.\d+)?$/);

export const inventoryItemSchema = z
  .object({
    id: z.uuid(),
    name: z.string(),
    itemType: z.enum(["raw", "semi_finished", "finished", "packaged"]),
    baseUnit: z.string(),
    purchaseUnit: z.string(),
    conversionFactor: qtyText,
    onHand: qtyText,
    minLevel: qtyText,
    avgCostPaise: z.number().int(),
    low: z.boolean(),
  })
  .strict();

export const stockCountSchema = z
  .object({
    id: z.uuid(),
    itemName: z.string(),
    baseUnit: z.string(),
    systemQty: qtyText,
    countedQty: qtyText,
    varianceQty: qtyText,
    note: z.string(),
  })
  .strict();

export const wastageReasonSchema = z.enum([
  "spoilage",
  "spillage",
  "expired",
  "staff_meal",
  "other",
]);

export const wastageTotalSchema = z
  .object({
    reason: wastageReasonSchema,
    qty: qtyText,
    costPaise: z.number().int(),
  })
  .strict();

export const wastageRequestSchema = z
  .object({
    id: z.uuid(),
    itemName: z.string(),
    baseUnit: z.string(),
    qty: qtyText,
    reason: wastageReasonSchema,
    costPaise: z.number().int(),
    note: z.string(),
    hasPhoto: z.boolean(),
  })
  .strict();

export const inventorySnapshotSchema = z
  .object({
    defaultWastageReason: wastageReasonSchema.default("spoilage"),
    items: z.array(inventoryItemSchema),
    counts: z.array(stockCountSchema),
    wastageByReason: z.array(wastageTotalSchema),
    pending: z.array(wastageRequestSchema),
  })
  .strict();

export const catalogMarginSchema = z
  .object({
    variant_id: z.uuid(),
    item_id: z.uuid(),
    price_paise: z.number().int(),
    cost_paise: z.number().int().nullable(),
    margin_paise: z.number().int().nullable(),
  })
  .strict();

export const catalogMarginsSchema = z.array(catalogMarginSchema);

export type InventorySnapshot = z.infer<typeof inventorySnapshotSchema>;
export type CatalogMargin = z.infer<typeof catalogMarginSchema>;

export function readInventorySnapshot(value: unknown) {
  const parsed = inventorySnapshotSchema.safeParse(value);
  return parsed.success ? parsed.data : null;
}

export function readCatalogMargins(value: unknown) {
  const parsed = catalogMarginsSchema.safeParse(value);
  return parsed.success ? parsed.data : null;
}
