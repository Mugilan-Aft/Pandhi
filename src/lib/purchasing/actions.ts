"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";

import { requireStaff } from "@/lib/auth/dal";
import {
  readPurchaseOrder,
  readPurchasingSnapshot,
  type PurchaseOrderDocument,
  type PurchasingSnapshot,
} from "@/lib/purchasing/schema";
import { createClient } from "@/lib/db/server";

const purchasingRoles = ["owner", "manager", "inventory"] as const;
const positiveQty = z.string().regex(/^[0-9]+(\.[0-9]{1,6})?$/);
const clientKey = z.string().trim().min(8).max(80);

const orderLineSchema = z
  .object({
    itemId: z.uuid(),
    qty: positiveQty,
    unitCostPaise: z.number().int().nonnegative(),
  })
  .strict();

const receiptLineSchema = z
  .object({
    lineId: z.uuid(),
    qty: positiveQty,
    unitCostPaise: z.number().int().nonnegative(),
  })
  .strict();

const knownErrors = [
  "Enter a quantity",
  "Enter a quantity above zero",
  "Enter a cost",
  "A reason is required",
  "Item was not found",
  "Enter a vendor name",
  "Enter a 15-character GSTIN",
  "Enter payment terms",
  "Enter a contact name",
  "Enter a shorter phone number",
  "Enter a valid email",
  "Vendor was not found",
  "This vendor is not active",
  "Add at least one line",
  "An order can have at most 40 lines",
  "Each item can appear once",
  "This order was not found",
  "This order can no longer be edited",
  "Send the order before receiving it",
  "Send the order before closing it",
  "This order is closed",
  "That quantity is more than the order has left",
  "Each order line can be received once",
  "This order line was not found",
  "A receipt key is required",
  "That quantity is more than this receipt has left",
  "This receipt line was not found",
  "This action is not allowed for your role",
];

function publicError(error: { message: string } | null, fallback: string) {
  const message = error?.message ?? "";
  const known = knownErrors.find((item) => message.includes(item));
  if (!known) {
    return fallback;
  }
  return known.endsWith(".") ? known : `${known}.`;
}

function refreshPurchasing(orderId?: string) {
  revalidatePath("/admin/purchasing");
  revalidatePath("/admin/inventory");
  if (orderId) {
    revalidatePath(`/admin/purchasing/${orderId}`);
  }
}

export async function loadPurchasing(): Promise<
  { snapshot: PurchasingSnapshot } | { error: string }
> {
  await requireStaff(purchasingRoles);
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("purchasing_snapshot");
  const snapshot = error ? null : readPurchasingSnapshot(data);
  if (!snapshot) {
    return { error: publicError(error, "Purchasing could not be loaded.") };
  }
  return { snapshot };
}

export async function loadPurchaseOrder(
  orderId: string,
): Promise<{ document: PurchaseOrderDocument } | { error: string }> {
  await requireStaff(purchasingRoles);
  const parsed = z.uuid().safeParse(orderId);
  if (!parsed.success) {
    return { error: "This order was not found." };
  }
  const db = await createClient();
  const { data, error } = await db
    .schema("app")
    .rpc("purchase_order_document", { p_order_id: parsed.data });
  const document = error ? null : readPurchaseOrder(data);
  if (!document) {
    return { error: publicError(error, "This order was not found.") };
  }
  return { document };
}

export async function saveVendor(input: {
  vendorId: string | null;
  name: string;
  gstin: string;
  paymentTermsDays: string;
  contactName: string;
  phone: string;
  email: string;
}) {
  await requireStaff(purchasingRoles);
  const parsed = z
    .object({
      vendorId: z.uuid().nullable(),
      name: z.string().trim().min(1).max(120),
      gstin: z.string().trim().max(15),
      paymentTermsDays: z.string().regex(/^\d{1,3}$/),
      contactName: z.string().trim().min(1).max(120),
      phone: z.string().trim().max(20),
      email: z.string().trim().max(120),
    })
    .safeParse(input);
  const days = parsed.success
    ? Number(parsed.data.paymentTermsDays)
    : Number.NaN;
  if (!parsed.success || !Number.isInteger(days) || days > 365) {
    return { error: "Enter the vendor, GSTIN, payment terms, and a contact." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("save_vendor", {
    p_name: parsed.data.name,
    p_gstin: parsed.data.gstin,
    p_payment_terms_days: days,
    p_contact_name: parsed.data.contactName,
    p_phone: parsed.data.phone,
    p_email: parsed.data.email,
    ...(parsed.data.vendorId ? { p_vendor_id: parsed.data.vendorId } : {}),
  });
  if (error) {
    return { error: publicError(error, "The vendor was not saved.") };
  }
  refreshPurchasing();
  return { message: "Vendor saved." };
}

export async function savePurchaseOrder(input: {
  orderId: string | null;
  vendorId: string;
  clientKey: string;
  lines: { itemId: string; qty: string; unitCostPaise: number }[];
}) {
  await requireStaff(purchasingRoles);
  const parsed = z
    .object({
      orderId: z.uuid().nullable(),
      vendorId: z.uuid(),
      clientKey,
      lines: z.array(orderLineSchema).min(1).max(40),
    })
    .safeParse(input);
  if (!parsed.success) {
    return {
      error: "Add a vendor and at least one line with a quantity and cost.",
    };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("save_purchase_order", {
    p_vendor_id: parsed.data.vendorId,
    p_lines: parsed.data.lines,
    p_client_key: parsed.data.clientKey,
    ...(parsed.data.orderId ? { p_order_id: parsed.data.orderId } : {}),
  });
  const document = error ? null : readPurchaseOrder(data);
  if (!document) {
    return { error: publicError(error, "The order was not saved.") };
  }
  refreshPurchasing(document.id);
  return { message: `Draft ${document.poNo} saved.` };
}

export async function sendPurchaseOrder(orderId: string) {
  await requireStaff(purchasingRoles);
  const parsed = z.uuid().safeParse(orderId);
  if (!parsed.success) {
    return { error: "This order was not found." };
  }
  const db = await createClient();
  const { data, error } = await db
    .schema("app")
    .rpc("send_purchase_order", { p_order_id: parsed.data });
  const document = error ? null : readPurchaseOrder(data);
  if (!document) {
    return { error: publicError(error, "The order was not sent.") };
  }
  refreshPurchasing(document.id);
  return { message: `${document.poNo} sent.` };
}

export async function closePurchaseOrder(orderId: string) {
  await requireStaff(purchasingRoles);
  const parsed = z.uuid().safeParse(orderId);
  if (!parsed.success) {
    return { error: "This order was not found." };
  }
  const db = await createClient();
  const { data, error } = await db
    .schema("app")
    .rpc("close_purchase_order", { p_order_id: parsed.data });
  const document = error ? null : readPurchaseOrder(data);
  if (!document) {
    return { error: publicError(error, "The order was not closed.") };
  }
  refreshPurchasing(document.id);
  return { message: `${document.poNo} closed.` };
}

export async function postGoodsReceipt(input: {
  orderId: string;
  clientKey: string;
  lines: { lineId: string; qty: string; unitCostPaise: number }[];
}) {
  await requireStaff(purchasingRoles);
  const parsed = z
    .object({
      orderId: z.uuid(),
      clientKey,
      lines: z.array(receiptLineSchema).min(1).max(40),
    })
    .safeParse(input);
  if (!parsed.success) {
    return { error: "Choose an order line, a quantity, and a cost." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("post_goods_receipt", {
    p_order_id: parsed.data.orderId,
    p_lines: parsed.data.lines,
    p_client_key: parsed.data.clientKey,
  });
  if (error) {
    return { error: publicError(error, "The goods receipt was not posted.") };
  }
  refreshPurchasing(parsed.data.orderId);
  return { message: "Goods receipt posted." };
}

export async function returnPurchase(input: {
  lineId: string;
  qty: string;
  reason: string;
  clientKey: string;
}) {
  await requireStaff(purchasingRoles);
  const parsed = z
    .object({
      lineId: z.uuid(),
      qty: positiveQty,
      reason: z.string().trim().min(1).max(200),
      clientKey,
    })
    .safeParse(input);
  if (!parsed.success) {
    return { error: "Enter a quantity and a reason." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("return_purchase", {
    p_line_id: parsed.data.lineId,
    p_qty: parsed.data.qty,
    p_reason: parsed.data.reason,
    p_client_key: parsed.data.clientKey,
  });
  if (error) {
    return { error: publicError(error, "The purchase was not returned.") };
  }
  refreshPurchasing();
  return { message: "Purchase return recorded." };
}
