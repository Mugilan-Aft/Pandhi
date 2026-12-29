"use server";

import { revalidatePath } from "next/cache";

import { requireOwnerArea } from "@/lib/auth/owner-area";
import { createClient } from "@/lib/db/server";
import {
  imageSize,
  isStoredLogo,
  logoFileError,
  logoKey,
  logoSizeError,
  logoUrl,
  sniffLogoType,
} from "@/lib/restaurant/logo";
import {
  kitchenSettingsSchema,
  printerSettingsSchema,
  restaurantProfileSchema,
  type KitchenSettings,
  type PrinterSettings,
  type RestaurantProfile,
} from "@/lib/restaurant/schema";
import { deleteObject, putObject } from "@/lib/storage/objects";

/** Saves the details printed on every bill. Owner only. */
export async function saveRestaurantProfile(
  input: unknown,
): Promise<{ profile: RestaurantProfile | null; error: string | null }> {
  await requireOwnerArea();
  const parsed = restaurantProfileSchema.safeParse(input);
  if (!parsed.success) {
    return {
      profile: null,
      error: parsed.error.issues[0]?.message ?? "Check the restaurant profile.",
    };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("save_restaurant_profile", {
    p_name: parsed.data.name,
    p_legal_name: parsed.data.legalName,
    p_address: parsed.data.address,
    p_phone: parsed.data.phone,
    p_gstin: parsed.data.gstin,
    p_fssai: parsed.data.fssai,
    p_bill_footer: parsed.data.billFooter,
    p_print_logo: parsed.data.printLogo,
  });
  if (error) {
    return { profile: null, error: error.message };
  }
  // The shell shows the restaurant name on every staff page.
  revalidatePath("/", "layout");
  return { profile: parsed.data, error: null };
}

/** Settings > Kitchen: counter kitchen slips. */
export async function saveKitchenSettings(
  input: unknown,
): Promise<{ settings: KitchenSettings | null; error: string | null }> {
  await requireOwnerArea();
  const parsed = kitchenSettingsSchema.safeParse(input);
  if (!parsed.success) {
    return { settings: null, error: "Check the kitchen settings." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("save_kitchen_settings", {
    // Deprecated: it filtered the removed kitchen display.
    p_show_counter_orders: false,
    p_print_counter_kot: parsed.data.printCounterKot,
  });
  if (error) {
    return { settings: null, error: error.message };
  }
  revalidatePath("/pos");
  return { settings: parsed.data, error: null };
}

/** Settings > Printer: characters per line from the test ruler. */
export async function savePrinterSettings(
  input: unknown,
): Promise<{ settings: PrinterSettings | null; error: string | null }> {
  await requireOwnerArea();
  const parsed = printerSettingsSchema.safeParse(input);
  if (!parsed.success) {
    return {
      settings: null,
      error: parsed.error.issues[0]?.message ?? "Check the printer settings.",
    };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("save_receipt_cols", {
    p_cols: parsed.data.receiptCols,
  });
  if (error) {
    return { settings: null, error: error.message };
  }
  revalidatePath("/admin/restaurant");
  revalidatePath("/pos");
  return { settings: parsed.data, error: null };
}

/** Sets or clears the logo, then deletes the file it replaced. */
async function storeLogoPath(path: string | null): Promise<string | null> {
  const db = await createClient();
  // Without a path the function clears the logo.
  const { data, error } = await db
    .schema("app")
    .rpc("save_restaurant_logo", path ? { p_logo_path: path } : {});
  if (error) {
    return error.message;
  }
  const previous =
    data && typeof data === "object" && !Array.isArray(data)
      ? (data as { previous?: unknown }).previous
      : null;
  if (
    typeof previous === "string" &&
    previous !== path &&
    isStoredLogo(previous)
  ) {
    // A failed clean-up leaves an unused file; the logo itself is saved.
    await deleteObject({ bucket: "menu", key: previous });
  }
  // The header shows the logo on every staff page.
  revalidatePath("/", "layout");
  return null;
}

/**
 * Uploads the shop logo (already cropped square in the browser). Owner
 * only. The server checks the type from the bytes, the size and the pixel
 * dimensions again; it never trusts the browser's checks.
 */
export async function uploadRestaurantLogo(
  formData: FormData,
): Promise<{ logoUrl: string | null; error: string | null }> {
  const staff = await requireOwnerArea();
  const file = formData.get("logo");
  if (!(file instanceof File)) {
    return { logoUrl: null, error: "Choose a logo image." };
  }
  const fileError = logoFileError(file);
  if (fileError) {
    return { logoUrl: null, error: fileError };
  }
  const bytes = new Uint8Array(await file.arrayBuffer());
  const type = sniffLogoType(bytes);
  const size = imageSize(bytes);
  if (!type || !size) {
    return {
      logoUrl: null,
      error: "Use a PNG, JPG or WebP image. SVG is not accepted.",
    };
  }
  const sizeError = logoSizeError(size);
  if (sizeError) {
    return { logoUrl: null, error: sizeError };
  }
  const key = logoKey(staff.restaurantId, Date.now(), type);
  const { error: uploadError } = await putObject({
    bucket: "menu",
    key,
    body: bytes,
    contentType: type,
    overwrite: false,
  });
  if (uploadError) {
    return { logoUrl: null, error: "The logo was not uploaded. Try again." };
  }
  const saveError = await storeLogoPath(key);
  if (saveError) {
    await deleteObject({ bucket: "menu", key });
    return { logoUrl: null, error: saveError };
  }
  return { logoUrl: logoUrl(key), error: null };
}

/** Removes the shop logo; the first letter of the name shows instead. */
export async function removeRestaurantLogo(): Promise<{
  error: string | null;
}> {
  await requireOwnerArea();
  return { error: await storeLogoPath(null) };
}
