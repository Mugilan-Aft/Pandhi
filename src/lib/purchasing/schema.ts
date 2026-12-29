import { z } from "zod";

const qtyText = z.string().regex(/^\d+(\.\d+)?$/);

export const purchaseOrderStatusSchema = z.enum([
  "draft",
  "sent",
  "partially_received",
  "closed",
]);

export const purchaseOrderStatusLabel: Record<
  z.infer<typeof purchaseOrderStatusSchema>,
  string
> = {
  draft: "Draft",
  sent: "Sent",
  partially_received: "Partially received",
  closed: "Closed",
};

export const priceKindSchema = z.enum(["quote", "receipt", "return"]);

export const priceKindLabel: Record<z.infer<typeof priceKindSchema>, string> = {
  quote: "Quote",
  receipt: "Receipt",
  return: "Return",
};

export function paymentTermsLabel(days: number): string {
  if (days === 0) {
    return "Due on receipt";
  }
  return `Net ${days}`;
}

const vendorSchema = z
  .object({
    id: z.uuid(),
    name: z.string(),
    gstin: z.string(),
    paymentTermsDays: z.number().int(),
    active: z.boolean(),
    contactName: z.string(),
    phone: z.string(),
    email: z.string(),
  })
  .strict();

const itemSchema = z
  .object({
    id: z.uuid(),
    name: z.string(),
    purchaseUnit: z.string(),
  })
  .strict();

const orderSchema = z
  .object({
    id: z.uuid(),
    poNo: z.string(),
    vendorId: z.uuid(),
    vendorName: z.string(),
    status: purchaseOrderStatusSchema,
    totalPaise: z.number().int(),
    orderedOn: z.string(),
  })
  .strict();

const openLineSchema = z
  .object({
    orderId: z.uuid(),
    poNo: z.string(),
    lineId: z.uuid(),
    itemId: z.uuid(),
    itemName: z.string(),
    purchaseUnit: z.string(),
    orderedQty: qtyText,
    receivedQty: qtyText,
    remainingQty: qtyText,
    unitCostPaise: z.number().int(),
  })
  .strict();

const receiptSchema = z
  .object({
    id: z.uuid(),
    grnNo: z.string(),
    poNo: z.string(),
    vendorName: z.string(),
    totalPaise: z.number().int(),
  })
  .strict();

const returnLineSchema = z
  .object({
    lineId: z.uuid(),
    grnNo: z.string(),
    itemName: z.string(),
    purchaseUnit: z.string(),
    receivedQty: qtyText,
    returnedQty: qtyText,
    remainingQty: qtyText,
    unitCostPaise: z.number().int(),
  })
  .strict();

const historySchema = z
  .object({
    id: z.uuid(),
    vendorId: z.uuid(),
    vendorName: z.string(),
    itemName: z.string(),
    unitCostPaise: z.number().int(),
    qty: qtyText,
    kind: priceKindSchema,
    recordedOn: z.string(),
  })
  .strict();

const returnSchema = z
  .object({
    id: z.uuid(),
    grnNo: z.string(),
    itemName: z.string(),
    qty: qtyText,
    costPaise: z.number().int(),
    reason: z.string(),
  })
  .strict();

export const purchasingSnapshotSchema = z
  .object({
    vendors: z.array(vendorSchema),
    items: z.array(itemSchema),
    orders: z.array(orderSchema),
    openLines: z.array(openLineSchema),
    receipts: z.array(receiptSchema),
    returnLines: z.array(returnLineSchema),
    history: z.array(historySchema),
    returns: z.array(returnSchema),
  })
  .strict();

const documentLineSchema = z
  .object({
    lineId: z.uuid(),
    itemId: z.uuid(),
    itemName: z.string(),
    qty: qtyText,
    receivedQty: qtyText,
    purchaseUnit: z.string(),
    unitCostPaise: z.number().int(),
    lineTotalPaise: z.number().int(),
  })
  .strict();

export const purchaseOrderDocumentSchema = z
  .object({
    id: z.uuid(),
    restaurantName: z.string(),
    legalName: z.string(),
    address: z.string(),
    gstin: z.string(),
    poNo: z.string(),
    status: purchaseOrderStatusSchema,
    orderedOn: z.string(),
    paymentTermsDays: z.number().int(),
    vendorName: z.string(),
    vendorGstin: z.string(),
    contactName: z.string(),
    phone: z.string(),
    email: z.string(),
    notes: z.string(),
    totalPaise: z.number().int(),
    lines: z.array(documentLineSchema),
  })
  .strict();

export type PurchasingSnapshot = z.infer<typeof purchasingSnapshotSchema>;
export type PurchaseOrderDocument = z.infer<typeof purchaseOrderDocumentSchema>;

export function readPurchasingSnapshot(value: unknown) {
  const parsed = purchasingSnapshotSchema.safeParse(value);
  return parsed.success ? parsed.data : null;
}

export function readPurchaseOrder(value: unknown) {
  const parsed = purchaseOrderDocumentSchema.safeParse(value);
  return parsed.success ? parsed.data : null;
}
