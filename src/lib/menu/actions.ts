"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";

import { requireStaff } from "@/lib/auth/dal";
import { parseMenuCsv } from "@/lib/menu/csv";
import { guestPhotoProblem } from "@/lib/menu/guest-photos";
import { menuImageError } from "@/lib/menu/image";
import {
  addonGroupSchema,
  addonSchema,
  discountRuleSchema,
  menuItemSchema,
  menuVariantSchema,
  namedEntitySchema,
  orderPriceSchema,
  dishSchema,
  roomPricesFromBaseSchema,
  quoteItemSchema,
} from "@/lib/menu/schema";
import { createClient } from "@/lib/db/server";
import { resolveStorageBaseUrl } from "@/lib/restaurant/logo";
import { deleteObject, putObject } from "@/lib/storage/objects";
import type { Json } from "@/lib/db/database.types";

const savedDishSchema = z.object({
  item_id: z.uuid(),
  variant_id: z.uuid(),
});

async function menuClient() {
  await requireStaff(["owner", "manager"]);
  return createClient();
}

function failure(error: { message: string } | null): string | null {
  return error ? error.message : null;
}

export async function saveStation(input: { id: string | null; name: string }) {
  const db = await menuClient();
  const parsed = namedEntitySchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Station name is required." };
  }
  const { error } = await db.schema("app").rpc("save_station", {
    p_id: parsed.data.id as string,
    p_name: parsed.data.name,
  });
  if (error) {
    return { error: failure(error) ?? "Station was not saved." };
  }
  revalidatePath("/admin/menu");
  return { error: null };
}

export async function saveCategory(input: { id: string | null; name: string }) {
  const db = await menuClient();
  const parsed = namedEntitySchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Category name is required." };
  }
  const { error } = await db.schema("app").rpc("save_menu_category", {
    p_id: parsed.data.id as string,
    p_name: parsed.data.name,
  });
  if (error) {
    return { error: failure(error) ?? "Category was not saved." };
  }
  revalidatePath("/admin/menu");
  return { error: null };
}

async function resolveStationId(
  db: Awaited<ReturnType<typeof menuClient>>,
  stationId: string | null | undefined,
): Promise<string | null> {
  if (stationId && z.uuid().safeParse(stationId).success) {
    return stationId;
  }
  const { data: existing } = await db
    .from("stations")
    .select("id")
    .order("name")
    .limit(1);
  if (existing?.[0]?.id) {
    return existing[0].id;
  }
  const { data: created } = await db
    .schema("app")
    .rpc("save_station", { p_id: null as unknown as string, p_name: "Main" });
  return typeof created === "string" ? created : null;
}

export async function saveMenuItem(input: z.input<typeof menuItemSchema>) {
  const db = await menuClient();
  const parsed = menuItemSchema.safeParse(input);
  if (!parsed.success) {
    return { error: parsed.error.issues[0]?.message ?? "Item was not saved." };
  }
  const stationId = await resolveStationId(db, input.stationId);
  if (!stationId) {
    return { error: "Item was not saved." };
  }
  const { data, error } = await db.schema("app").rpc("save_menu_item", {
    p_id: parsed.data.id as string,
    p_name: parsed.data.name,
    p_category_id: parsed.data.categoryId as string,
    p_station_id: stationId,
    p_diet: parsed.data.diet,
    p_hsn_code: parsed.data.hsnCode,
    p_tax_rate_bp: parsed.data.taxRateBp,
    p_tax_inclusive: parsed.data.taxInclusive,
    p_image_path: parsed.data.imagePath,
    p_active: parsed.data.active,
    p_available: parsed.data.available,
    p_sku: parsed.data.sku,
  });
  if (error || !data) {
    return { error: failure(error) ?? "Item was not saved." };
  }
  revalidatePath("/admin/menu");
  return { error: null, id: data };
}

export async function saveVariant(input: z.input<typeof menuVariantSchema>) {
  const db = await menuClient();
  const parsed = menuVariantSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Enter a variant name and a price in paise." };
  }
  const { data, error } = await db.schema("app").rpc("save_variant", {
    p_id: parsed.data.id as string,
    p_item_id: parsed.data.itemId,
    p_name: parsed.data.name,
    p_price_paise: parsed.data.pricePaise,
    p_sku: parsed.data.sku,
  });
  if (error || !data) {
    return { error: failure(error) ?? "Variant was not saved." };
  }
  revalidatePath("/admin/menu");
  return { error: null, id: data };
}

export async function saveAddonGroup(input: z.input<typeof addonGroupSchema>) {
  const db = await menuClient();
  const parsed = addonGroupSchema.safeParse(input);
  if (!parsed.success || parsed.data.maxSelect < parsed.data.minSelect) {
    return {
      error:
        "Add-on limits must be zero or more, and the max must cover the min.",
    };
  }
  const { data, error } = await db.schema("app").rpc("save_addon_group", {
    p_id: parsed.data.id as string,
    p_item_id: parsed.data.itemId,
    p_name: parsed.data.name,
    p_min_select: parsed.data.minSelect,
    p_max_select: parsed.data.maxSelect,
  });
  if (error || !data) {
    return { error: failure(error) ?? "Add-on group was not saved." };
  }
  revalidatePath("/admin/menu");
  return { error: null, id: data };
}

export async function saveAddon(input: z.input<typeof addonSchema>) {
  const db = await menuClient();
  const parsed = addonSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Enter an add-on name and a price in paise." };
  }
  const { data, error } = await db.schema("app").rpc("save_addon", {
    p_id: parsed.data.id as string,
    p_group_id: parsed.data.groupId,
    p_name: parsed.data.name,
    p_price_paise: parsed.data.pricePaise,
  });
  if (error || !data) {
    return { error: failure(error) ?? "Add-on was not saved." };
  }
  revalidatePath("/admin/menu");
  return { error: null, id: data };
}

export async function setOrderPrice(input: z.input<typeof orderPriceSchema>) {
  const db = await menuClient();
  const parsed = orderPriceSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Enter a price in paise." };
  }
  const { error } = await db.schema("app").rpc("set_order_price", {
    p_order_type: parsed.data.orderType,
    p_variant_id: parsed.data.variantId as string,
    p_addon_id: parsed.data.addonId as string,
    p_price_paise: parsed.data.pricePaise,
  });
  if (error) {
    return { error: failure(error) ?? "Price was not saved." };
  }
  revalidatePath("/admin/menu");
  return { error: null };
}

/** Saves a dish with its price in each room, all or nothing. */
export async function saveDish(
  input: z.input<typeof dishSchema>,
): Promise<
  { itemId: string; variantId: string; error: null } | { error: string }
> {
  const db = await menuClient();
  const parsed = dishSchema.safeParse(input);
  if (!parsed.success) {
    return { error: parsed.error.issues[0]?.message ?? "Item was not saved." };
  }
  const dish = parsed.data;
  const stationId = await resolveStationId(db, dish.stationId);
  if (!stationId) {
    return { error: "Item was not saved." };
  }
  const { data, error } = await db.schema("app").rpc("save_dish", {
    p_id: dish.id as string,
    p_name: dish.name,
    p_category_id: dish.categoryId as string,
    p_station_id: stationId,
    p_diet: dish.diet,
    p_hsn_code: dish.hsnCode,
    p_tax_rate_bp: dish.taxRateBp,
    p_tax_inclusive: dish.taxInclusive,
    p_image_path: dish.imagePath,
    p_active: dish.active,
    p_available: dish.available,
    p_sku: dish.sku,
    p_price_paise: dish.pricePaise,
    p_room_prices: dish.roomPrices.map((room) => ({
      floor_id: room.floorId,
      price_paise: room.pricePaise,
    })),
  });
  const saved = savedDishSchema.safeParse(data);
  if (error || !saved.success) {
    return { error: failure(error) ?? "Item was not saved." };
  }
  revalidatePath("/admin/menu");
  return {
    itemId: saved.data.item_id,
    variantId: saved.data.variant_id,
    error: null,
  };
}

export async function setRoomPricesFromBase(
  input: z.input<typeof roomPricesFromBaseSchema>,
) {
  const db = await menuClient();
  const parsed = roomPricesFromBaseSchema.safeParse(input);
  if (!parsed.success) {
    return {
      count: 0,
      error: parsed.error.issues[0]?.message ?? "Check the percentage.",
    };
  }
  const { data, error } = await db
    .schema("app")
    .rpc("set_room_prices_from_base", {
      p_floor_id: parsed.data.floorId,
      p_percent_bp: parsed.data.percentBp,
    });
  if (error) {
    return { count: 0, error: failure(error) ?? "Room prices were not saved." };
  }
  revalidatePath("/admin/menu");
  return { count: data ?? 0, error: null };
}

export async function quoteItem(input: {
  variantId: string;
  addonIds: string[];
}) {
  const db = await menuClient();
  const parsed = quoteItemSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Choose a variant to quote." };
  }
  const [dineIn, delivery] = await Promise.all(
    (["dine_in", "delivery"] as const).map((orderType) =>
      db.schema("app").rpc("quote_menu_line", {
        p_variant_id: parsed.data.variantId,
        p_addon_ids: parsed.data.addonIds,
        p_order_type: orderType,
      }),
    ),
  );
  const dineInTotal = readTotal(dineIn.data);
  const deliveryTotal = readTotal(delivery.data);
  if (
    dineIn.error ||
    delivery.error ||
    dineInTotal === null ||
    deliveryTotal === null
  ) {
    return { error: "Quote was not available." };
  }
  return {
    error: null,
    dineInPaise: dineInTotal,
    deliveryPaise: deliveryTotal,
  };
}

export async function saveDiscount(input: z.input<typeof discountRuleSchema>) {
  const db = await menuClient();
  const parsed = discountRuleSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Check the discount name, amount, and time window." };
  }
  const { error } = await db.schema("app").rpc("save_discount_rule", {
    p_id: parsed.data.id as string,
    p_name: parsed.data.name,
    p_kind: parsed.data.kind,
    p_percent_bp: parsed.data.percentBp as number,
    p_flat_paise: parsed.data.flatPaise as number,
    p_scope: parsed.data.scope,
    p_menu_item_id: parsed.data.menuItemId as string,
    p_category_id: parsed.data.categoryId as string,
    p_valid_from: parsed.data.validFrom as string,
    p_valid_until: parsed.data.validUntil as string,
    p_start_minute: parsed.data.startMinute as number,
    p_end_minute: parsed.data.endMinute as number,
    p_requires_manager_approval: parsed.data.requiresManagerApproval,
    p_caps: parsed.data.caps.map((cap) => ({
      role: cap.role,
      max_paise: cap.maxPaise,
    })),
  });
  if (error) {
    return { error: failure(error) ?? "Discount was not saved." };
  }
  revalidatePath("/admin/menu");
  return { error: null };
}

export async function previewMenuCsv(text: string) {
  const db = await menuClient();
  const parsed = parseMenuCsv(text);
  if ("error" in parsed) {
    return { error: parsed.error, rows: [], valid: false };
  }
  const { data, error } = await db.schema("app").rpc("preview_menu_csv", {
    p_rows: parsed.rows,
  });
  if (error || !data || typeof data !== "object" || Array.isArray(data)) {
    return { error: "Preview failed.", rows: [], valid: false };
  }
  const rows = Array.isArray(data.rows) ? data.rows : [];
  return {
    error: null,
    valid: data.valid === true,
    rows: rows.flatMap((row) => {
      if (!row || typeof row !== "object" || Array.isArray(row)) {
        return [];
      }
      const index = row.index;
      const errors = row.errors;
      return [
        {
          index: typeof index === "number" ? index : 0,
          errors: Array.isArray(errors)
            ? errors.filter((item) => typeof item === "string")
            : [],
          itemName:
            parsed.rows[typeof index === "number" ? index : 0]?.item_name ?? "",
        },
      ];
    }),
  };
}

export async function importMenuCsv(text: string) {
  const db = await menuClient();
  const parsed = parseMenuCsv(text);
  if ("error" in parsed) {
    return { error: parsed.error };
  }
  const { data, error } = await db.schema("app").rpc("import_menu_csv", {
    p_rows: parsed.rows,
  });
  if (error || !data || typeof data !== "object" || Array.isArray(data)) {
    return { error: failure(error) ?? "Import failed." };
  }
  if (data.valid !== true) {
    return { error: "Fix the preview errors before importing." };
  }
  revalidatePath("/admin/menu");
  return {
    error: null,
    imported:
      typeof data.imported === "number" ? data.imported : parsed.rows.length,
  };
}

export async function exportMenuCsv() {
  const db = await menuClient();
  const { data, error } = await db.schema("app").rpc("export_menu_csv");
  if (error || !data) {
    return { error: "Export failed.", csv: "" };
  }
  return { error: null, csv: data };
}

export async function uploadMenuImage(itemId: string, formData: FormData) {
  const staff = await requireStaff(["owner", "manager"]);
  const parsedId = z.uuid().safeParse(itemId);
  const file = formData.get("image");
  if (!parsedId.success || !(file instanceof File)) {
    return { error: "Choose an image for a saved item." };
  }
  const imageError = menuImageError(file);
  if (imageError) {
    return { error: imageError };
  }
  const db = await createClient();
  const extension =
    file.type === "image/png"
      ? "png"
      : file.type === "image/webp"
        ? "webp"
        : "jpg";
  const path = `${staff.restaurantId}/${parsedId.data}/${crypto.randomUUID()}.${extension}`;
  const bytes = new Uint8Array(await file.arrayBuffer());
  const { error: uploadError } = await putObject({
    bucket: "menu",
    key: path,
    body: bytes,
    contentType: file.type,
    overwrite: false,
  });
  if (uploadError) {
    return { error: "Image was not uploaded." };
  }
  const saved = await setItemImage(db, parsedId.data, path);
  if (saved.error) {
    return { error: "Image was uploaded, but the item was not updated." };
  }
  revalidatePath("/admin/menu");
  return { error: null, path };
}

let loggedPhotoProblem: string | null = null;

/** Why guests cannot see dish photos, for the menu editor. Null when fine. */
export async function checkGuestPhotos(): Promise<string | null> {
  const db = await menuClient();
  const [{ data: tables }, { data: items }] = await Promise.all([
    db
      .from("dining_tables")
      .select("name, qr_token")
      .eq("active", true)
      .not("floor_id", "is", null)
      .limit(1),
    db
      .from("menu_items")
      .select("id, image_path")
      .eq("active", true)
      .not("image_path", "is", null)
      .limit(50),
  ]);
  const table = tables?.[0];
  const problem = await guestPhotoProblem({
    storageBase: resolveStorageBaseUrl(),
    menuSite: process.env.NEXT_PUBLIC_APP_URL?.trim(),
    table: table ? { name: table.name, token: table.qr_token } : null,
    // A full address is served as it is, so it would prove nothing.
    itemWithPhoto:
      items?.find(({ image_path: path }) => path && !/^https?:/i.test(path))
        ?.id ?? null,
  });
  if (problem && problem !== loggedPhotoProblem) {
    console.warn(`[menu] ${problem}`);
  }
  loggedPhotoProblem = problem;
  return problem;
}

/** Changes only the photo of an item, through the same save RPC. */
async function setItemImage(
  db: Awaited<ReturnType<typeof createClient>>,
  itemId: string,
  path: string,
): Promise<{ error: string | null; previous: string | null }> {
  const { data: item, error: readError } = await db
    .from("menu_items")
    .select(
      "name, category_id, station_id, diet, hsn_code, tax_rate_bp, tax_inclusive, active, available, sku, image_path",
    )
    .eq("id", itemId)
    .single();
  if (readError || !item) {
    return { error: "The item was not found.", previous: null };
  }
  const { error } = await db.schema("app").rpc("save_menu_item", {
    p_id: itemId,
    p_name: item.name,
    p_category_id: item.category_id as string,
    p_station_id: item.station_id,
    p_diet: item.diet,
    p_hsn_code: item.hsn_code ?? "",
    p_tax_rate_bp: item.tax_rate_bp,
    p_tax_inclusive: item.tax_inclusive,
    p_image_path: path,
    p_active: item.active,
    p_available: item.available,
    p_sku: item.sku ?? "",
  });
  return { error: error?.message ?? null, previous: item.image_path };
}

/** Takes the photo off an item, and deletes the file this item owned. */
export async function removeMenuImage(itemId: string) {
  const staff = await requireStaff(["owner", "manager"]);
  const parsedId = z.uuid().safeParse(itemId);
  if (!parsedId.success) {
    return { error: "The item was not found." };
  }
  const saved = await setItemImage(await createClient(), parsedId.data, "");
  if (saved.error) {
    return { error: "The photo was not removed." };
  }
  if (saved.previous?.startsWith(`${staff.restaurantId}/${parsedId.data}/`)) {
    const { error } = await deleteObject({
      bucket: "menu",
      key: saved.previous,
    });
    if (error) {
      console.warn("[menu] the removed photo's file was not deleted");
    }
  }
  revalidatePath("/admin/menu");
  return { error: null };
}

export async function deleteMenuItem(itemId: string) {
  const db = await menuClient();
  const parsedId = z.uuid().safeParse(itemId);
  if (!parsedId.success) {
    return { error: "Item was not found." };
  }
  const { data: item, error: readError } = await db
    .from("menu_items")
    .select(
      "id, name, category_id, station_id, diet, hsn_code, tax_rate_bp, tax_inclusive, image_path, available, sku",
    )
    .eq("id", parsedId.data)
    .maybeSingle();
  if (readError || !item) {
    return { error: failure(readError) ?? "Item was not found." };
  }
  const { error } = await db.schema("app").rpc("save_menu_item", {
    p_id: item.id,
    p_name: item.name,
    p_category_id: item.category_id ?? "",
    p_station_id: item.station_id,
    p_diet: item.diet,
    p_hsn_code: item.hsn_code ?? "",
    p_tax_rate_bp: item.tax_rate_bp,
    p_tax_inclusive: item.tax_inclusive,
    p_image_path: item.image_path ?? "",
    p_active: false,
    p_available: item.available,
    p_sku: item.sku ?? "",
  });
  if (error) {
    return { error: failure(error) ?? "Item could not be removed." };
  }
  revalidatePath("/admin/menu");
  revalidatePath("/pos");
  return { error: null };
}

function readTotal(value: Json | null): number | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    return null;
  }
  const total = value.total_paise;
  if (typeof total === "number") {
    return total;
  }
  if (typeof total === "string" && /^[0-9]+$/.test(total)) {
    return Number(total);
  }
  return null;
}
