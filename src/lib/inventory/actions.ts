"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";

import { requireStaff } from "@/lib/auth/dal";
import {
  readInventorySnapshot,
  wastageReasonSchema,
  type InventorySnapshot,
} from "@/lib/inventory/schema";
import { menuImageError } from "@/lib/menu/image";
import { rupeesToPaise } from "@/lib/money/rupees";
import type { Json } from "@/lib/db/database.types";
import { createClient } from "@/lib/db/server";
import { putObject } from "@/lib/storage/objects";

const stockRoles = ["owner", "manager", "inventory", "cashier"] as const;
const countRoles = ["owner", "manager", "inventory"] as const;
const positiveQty = z.string().regex(/^[0-9]+(\.[0-9]{1,6})?$/);
const signedQty = z.string().regex(/^-?[0-9]+(\.[0-9]{1,6})?$/);
/** The functions keep this parameter for older tills and ignore it. */
const NO_PIN = "";

const knownErrors = [
  "Enter a quantity",
  "Enter a quantity above zero",
  "Enter a cost",
  "A reason is required",
  "Note is too long",
  "That wastage reason is not recognised",
  "Say what happened in the note",
  "Photo path is not valid",
  "Item was not found",
  "Only a semi-finished item has a production recipe",
  "This item has no production recipe",
  "This wastage request was not found",
  "This wastage request is already decided",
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

function refreshStock() {
  revalidatePath("/admin/inventory");
  revalidatePath("/admin/menu");
}

export async function loadInventory(): Promise<
  { snapshot: InventorySnapshot } | { error: string }
> {
  await requireStaff(stockRoles);
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("inventory_snapshot");
  const snapshot = error ? null : readInventorySnapshot(data);
  if (!snapshot) {
    return { error: publicError(error, "Stock could not be loaded.") };
  }
  return { snapshot };
}

export async function receiveStock(input: {
  itemId: string;
  purchaseQty: string;
  costRupees: string;
}) {
  await requireStaff(countRoles);
  const parsed = z
    .object({
      itemId: z.uuid(),
      purchaseQty: positiveQty,
      costRupees: z.string(),
    })
    .safeParse(input);
  const cost = parsed.success ? rupeesToPaise(parsed.data.costRupees) : null;
  if (!parsed.success || cost === null) {
    return { error: "Enter a purchase quantity and a cost." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("receive_stock", {
    p_item_id: parsed.data.itemId,
    p_purchase_qty: parsed.data.purchaseQty,
    p_total_cost_paise: cost,
  });
  if (error) {
    return { error: publicError(error, "Stock was not received.") };
  }
  refreshStock();
  return { message: "Purchase recorded." };
}

export async function adjustStock(input: {
  itemId: string;
  qty: string;
  reason: string;
}) {
  await requireStaff(countRoles);
  const parsed = z
    .object({
      itemId: z.uuid(),
      qty: signedQty,
      reason: z.string().trim().min(1).max(200),
    })
    .safeParse(input);
  if (!parsed.success) {
    return { error: "Enter a quantity and a reason." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("adjust_stock", {
    p_item_id: parsed.data.itemId,
    p_qty: parsed.data.qty,
    p_reason: parsed.data.reason,
  });
  if (error) {
    return { error: publicError(error, "Stock was not adjusted.") };
  }
  refreshStock();
  return { message: "Adjustment recorded." };
}

export async function countStock(input: {
  itemId: string;
  counted: string;
  note: string;
}) {
  await requireStaff(countRoles);
  const parsed = z
    .object({
      itemId: z.uuid(),
      counted: positiveQty.or(z.literal("0")),
      note: z.string().trim().max(500),
    })
    .safeParse(input);
  if (!parsed.success) {
    return { error: "Enter the counted quantity." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("record_stock_count", {
    p_item_id: parsed.data.itemId,
    p_counted: parsed.data.counted,
    p_note: parsed.data.note,
  });
  if (error) {
    return { error: publicError(error, "The count was not recorded.") };
  }
  refreshStock();
  return { message: "Count recorded." };
}

export async function countStockBatch(input: {
  entries: { itemId: string; counted: string }[];
  note: string;
}) {
  await requireStaff(countRoles);
  const parsed = z
    .object({
      entries: z
        .array(
          z.object({
            itemId: z.uuid(),
            counted: positiveQty.or(z.literal("0")),
          }),
        )
        .min(1)
        .max(500),
      note: z.string().trim().max(500),
    })
    .safeParse(input);
  if (!parsed.success) {
    return { error: "Enter a valid counted quantity for every item." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("record_stock_counts_batch", {
    p_entries: parsed.data.entries as unknown as Json,
    p_note: parsed.data.note,
  });
  if (error) {
    return { error: publicError(error, "The stock count was not recorded.") };
  }
  refreshStock();
  return {
    message: `Recorded physical count for ${parsed.data.entries.length} items.`,
  };
}

export async function produceStock(input: { itemId: string; qty: string }) {
  await requireStaff(countRoles);
  const parsed = z
    .object({ itemId: z.uuid(), qty: positiveQty })
    .safeParse(input);
  if (!parsed.success) {
    return { error: "Enter a production quantity." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("produce_batch", {
    p_item_id: parsed.data.itemId,
    p_qty: parsed.data.qty,
  });
  if (error) {
    return { error: publicError(error, "The batch was not produced.") };
  }
  refreshStock();
  return { message: "Batch produced." };
}

export async function uploadWastagePhoto(formData: FormData) {
  const staff = await requireStaff(stockRoles);
  const file = formData.get("photo");
  if (!(file instanceof File)) {
    return { error: "Choose a photo." };
  }
  const imageError = menuImageError(file);
  if (imageError) {
    return { error: imageError };
  }
  const extension =
    file.type === "image/png"
      ? "png"
      : file.type === "image/webp"
        ? "webp"
        : "jpg";
  const path = `${staff.restaurantId}/${crypto.randomUUID()}.${extension}`;
  const bytes = new Uint8Array(await file.arrayBuffer());
  const { error } = await putObject({
    bucket: "wastage",
    key: path,
    body: bytes,
    contentType: file.type,
    overwrite: false,
  });
  if (error) {
    return { error: "Photo was not uploaded." };
  }
  return { path };
}

export async function recordWastage(input: {
  itemId: string;
  qty: string;
  reason: string;
  note: string;
  photoPath: string;
}) {
  await requireStaff(stockRoles);
  const parsed = z
    .object({
      itemId: z.uuid(),
      qty: positiveQty,
      reason: wastageReasonSchema,
      note: z.string().trim().max(500),
      photoPath: z.string(),
    })
    .safeParse(input);
  if (!parsed.success) {
    return { error: "Enter a quantity and a wastage reason." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("record_wastage", {
    p_item_id: parsed.data.itemId,
    p_qty: parsed.data.qty,
    p_reason: parsed.data.reason,
    p_note: parsed.data.note,
    p_photo_path: parsed.data.photoPath,
    p_pin: NO_PIN,
  });
  if (error) {
    return { error: publicError(error, "Wastage was not recorded.") };
  }
  refreshStock();
  const message =
    data &&
    typeof data === "object" &&
    "message" in data &&
    typeof data.message === "string"
      ? data.message
      : "Wastage recorded.";
  return { message };
}

export async function approveWastage(input: { requestId: string }) {
  await requireStaff(["owner", "manager"]);
  const parsed = z.object({ requestId: z.uuid() }).safeParse(input);
  if (!parsed.success) {
    return { error: "Choose a request." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("approve_wastage", {
    p_request_id: parsed.data.requestId,
    p_pin: NO_PIN,
  });
  if (error) {
    return { error: publicError(error, "Wastage was not approved.") };
  }
  refreshStock();
  const message =
    data &&
    typeof data === "object" &&
    "message" in data &&
    typeof data.message === "string"
      ? data.message
      : "Wastage recorded.";
  return { message };
}
