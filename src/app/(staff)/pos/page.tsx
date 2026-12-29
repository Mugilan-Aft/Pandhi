import { Banner } from "@astryxdesign/core/Banner";
import { VStack } from "@astryxdesign/core/Stack";
import { cookies } from "next/headers";
import { connection } from "next/server";

import { Register } from "@/app/(staff)/pos/register";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { orderTypes, type OrderType } from "@/lib/billing/schema";
import { getSupabaseStoragePublicUrl } from "@/lib/env";
import { loadFloor } from "@/lib/floor/load";
import { readInventorySnapshot } from "@/lib/inventory/schema";
import { shiftDeskSchema } from "@/lib/shifts/schema";
import { createReadClient } from "@/lib/db/server";
import { browserStorageBase } from "@/lib/storage/public-proxy";

function menuImageUrl(path: string | null): string | null {
  if (!path) {
    return null;
  }
  if (
    path.startsWith("https://") ||
    path.startsWith("http://") ||
    path.startsWith("/")
  ) {
    return path;
  }
  const base = (
    browserStorageBase(getSupabaseStoragePublicUrl()) ?? ""
  ).replace(/\/$/, "");
  const encoded = path
    .split("/")
    .map((part) => encodeURIComponent(part))
    .join("/");
  return `${base}/menu/${encoded}`;
}

export default function PosPage({
  searchParams,
}: {
  searchParams: Promise<{
    settleBill?: string | string[];
    openBill?: string | string[];
  }>;
}) {
  // pos/loading.tsx is this page's Suspense boundary. A second one here
  // would swap one loader for another mid-load and make it blink.
  return <PosContent searchParams={searchParams} />;
}

async function PosContent({
  searchParams,
}: {
  searchParams: Promise<{
    settleBill?: string | string[];
    openBill?: string | string[];
  }>;
}) {
  await connection();
  const { settleBill, openBill } = await searchParams;
  const settleBillId = typeof settleBill === "string" ? settleBill : null;
  const openBillId = typeof openBill === "string" ? openBill : null;
  const staff = await requireStaff(ROUTE_ACCESS["/pos"], "/pos");
  const db = await createReadClient(staff.userId);
  const cookieStore = await cookies();
  const selectedTerminal = cookieStore.get("pos-terminal")?.value ?? null;
  // The shift desk needs the terminal; it runs alongside the other reads
  // instead of after them.
  const shiftQuery = (async () => {
    const terminalId =
      selectedTerminal ??
      (await db.from("terminals").select("id").order("name").limit(1)).data?.[0]
        ?.id ??
      null;
    if (!terminalId) {
      return { terminalId, data: null };
    }
    const { data } = await db
      .schema("app")
      .rpc("shift_desk", { p_terminal_id: terminalId });
    return { terminalId, data };
  })();
  const [
    floor,
    categories,
    menuItems,
    variants,
    groups,
    addons,
    discounts,
    channelRows,
    priceLists,
    listPrices,
    openBills,
    stockSnapshot,
    recipes,
    recipeLines,
    topDiscounts,
    counterRooms,
    whatsapp,
    kitchenSettings,
    shiftRow,
  ] = await Promise.all([
    loadFloor(db),
    db.from("menu_categories").select("id, name").order("name"),
    db
      .from("menu_items")
      .select("id, name, category_id, diet, image_path, available")
      .eq("active", true)
      .order("name"),
    db
      .from("menu_item_variants")
      .select("id, item_id, name, price_paise")
      .eq("active", true)
      .order("sort_order"),
    db
      .from("addon_groups")
      .select("id, item_id, name, min_select, max_select")
      .eq("active", true),
    db.from("addons").select("id, group_id, name").eq("active", true),
    db
      .from("discount_rules")
      .select("id, name, requires_manager_approval")
      .eq("active", true)
      .order("name"),
    db
      .from("payment_channels")
      .select("id, type, label, vpa, config")
      .eq("enabled", true)
      .order("label"),
    db
      .from("price_lists")
      .select("id, order_type")
      .is("floor_id", null)
      .eq("active", true),
    db
      .from("price_list_items")
      .select("price_list_id, variant_id, price_paise"),
    db
      .from("bills")
      .select("id, bill_no, total_paise")
      .eq("status", "open")
      .order("bill_no"),
    db.schema("app").rpc("inventory_snapshot"),
    db.from("recipes").select("id, menu_item_id, variant_id"),
    db.from("recipe_lines").select("recipe_id, item_id"),
    db.schema("app").rpc("top_pos_discounts", { p_limit: 3 }),
    // Non-AC rooms: counter service, the bill carries the room, no table.
    db
      .from("floors")
      .select("id, name")
      .eq("service_mode", "counter")
      .order("sort_order")
      .order("name"),
    db
      .from("feature_flags")
      .select("enabled")
      .eq("key", "whatsapp")
      .maybeSingle(),
    db
      .from("restaurants")
      .select("print_counter_kot")
      .eq("id", staff.restaurantId)
      .maybeSingle(),
    shiftQuery,
  ]);

  // Without the menu the register is unusable; an empty grid ("No matching
  // items") would hide the failure. Throw so the page shows "Reconnecting..."
  // and loads again.
  const menuError = categories.error ?? menuItems.error ?? variants.error;
  if (menuError) {
    throw new Error(`The menu could not be loaded: ${menuError.message}`);
  }

  const terminalId = shiftRow.terminalId;
  const shiftDesk = shiftDeskSchema.safeParse(shiftRow.data);
  const stock = readInventorySnapshot(stockSnapshot.data);
  const lowInventory = new Set(
    (stock?.items ?? []).filter((item) => item.low).map((item) => item.id),
  );
  const lowRecipes = new Set(
    (recipeLines.data ?? [])
      .filter((line) => lowInventory.has(line.item_id))
      .map((line) => line.recipe_id),
  );
  const variantItem = new Map(
    (variants.data ?? []).map((variant) => [variant.id, variant.item_id]),
  );
  const lowMenuIds = new Set<string>();
  for (const recipe of recipes.data ?? []) {
    if (!lowRecipes.has(recipe.id)) {
      continue;
    }
    if (recipe.menu_item_id) {
      lowMenuIds.add(recipe.menu_item_id);
    }
    if (recipe.variant_id) {
      const itemId = variantItem.get(recipe.variant_id);
      if (itemId) {
        lowMenuIds.add(itemId);
      }
    }
  }
  const listOrder = new Map(
    (priceLists.data ?? []).map((list) => [list.id, list.order_type]),
  );
  const priceByVariant = new Map<string, Partial<Record<OrderType, number>>>();
  for (const row of listPrices.data ?? []) {
    if (!row.variant_id) {
      continue;
    }
    const orderType = listOrder.get(row.price_list_id);
    if (!orderType) {
      continue;
    }
    const current = priceByVariant.get(row.variant_id) ?? {};
    current[orderType] = row.price_paise;
    priceByVariant.set(row.variant_id, current);
  }
  const enabledOrderTypes = orderTypes.filter((type) =>
    (priceLists.data ?? []).some((list) => list.order_type === type),
  );
  const items = (menuItems.data ?? []).map((item) => {
    const itemVariants = (variants.data ?? []).filter(
      (variant) => variant.item_id === item.id,
    );
    const first = itemVariants[0];
    return {
      id: item.id,
      name: item.name,
      categoryId: item.category_id,
      diet: item.diet,
      imageUrl: menuImageUrl(item.image_path),
      available: item.available,
      low: lowMenuIds.has(item.id),
      fallbackPrice: first?.price_paise ?? 0,
      priceByOrder: first ? (priceByVariant.get(first.id) ?? {}) : {},
      variants: itemVariants.map((variant) => ({
        id: variant.id,
        name: variant.name,
      })),
      groups: (groups.data ?? [])
        .filter((group) => group.item_id === item.id)
        .map((group) => ({
          id: group.id,
          name: group.name,
          min: group.min_select,
          max: group.max_select,
          addons: (addons.data ?? [])
            .filter((addon) => addon.group_id === group.id)
            .map((addon) => ({ id: addon.id, name: addon.name })),
        })),
    };
  });

  return (
    <VStack gap={2}>
      {channelRows.error ? (
        <Banner
          status="error"
          title={channelRows.error.message}
          collapsible={false}
        />
      ) : null}
      <Register
        categories={(categories.data ?? []).map((category) => ({
          id: category.id,
          name: category.name,
        }))}
        items={items}
        enabledOrderTypes={
          enabledOrderTypes.length > 0
            ? [...enabledOrderTypes]
            : [...orderTypes]
        }
        openBills={(openBills.data ?? []).map((bill) => ({
          id: bill.id,
          billNo: bill.bill_no,
          totalPaise: bill.total_paise,
        }))}
        settleBillId={settleBillId}
        openBillId={openBillId}
        discounts={(discounts.data ?? []).map((rule) => ({
          id: rule.id,
          name: rule.name,
          requiresManager: rule.requires_manager_approval,
        }))}
        topDiscountIds={
          Array.isArray(topDiscounts.data)
            ? topDiscounts.data.flatMap((entry) =>
                entry &&
                typeof entry === "object" &&
                "id" in entry &&
                typeof entry.id === "string"
                  ? [entry.id]
                  : [],
              )
            : []
        }
        tables={floor.tables}
        rooms={floor.rooms}
        floorVariants={floor.variants}
        terminalId={terminalId}
        hasOpenShift={Boolean(shiftDesk.success && shiftDesk.data.openShift)}
        role={
          staff.role === "manager" || staff.role === "cashier"
            ? staff.role
            : "owner"
        }
        whatsappOn={whatsapp.data?.enabled === true}
        cashierId={staff.userId}
        printCounterKot={kitchenSettings.data?.print_counter_kot ?? true}
        counterRooms={(counterRooms.data ?? []).map((room) => ({
          id: room.id,
          name: room.name,
        }))}
        channels={(channelRows.data ?? [])
          .filter((channel) => channel.type !== "razorpay")
          .map((channel) => {
            const config =
              channel.config && typeof channel.config === "object"
                ? (channel.config as { payee_name?: string })
                : {};
            return {
              id: channel.id,
              type: channel.type,
              label: channel.label,
              vpa: channel.vpa,
              payeeName: config.payee_name ?? "Restaurant",
            };
          })}
      />
    </VStack>
  );
}
