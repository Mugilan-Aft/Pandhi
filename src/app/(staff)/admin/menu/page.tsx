import { Suspense } from "react";
import { connection } from "next/server";

import {
  MenuEditor,
  type DiscountDraft,
  type MenuItemDraft,
} from "@/app/(staff)/admin/menu/menu-editor";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { createClient } from "@/lib/db/server";
import { compareRooms, roomTitle, toFloorRoom } from "@/lib/floor/admin-schema";
import { roomPricesToStart } from "@/lib/menu/items";
import { PageLoader } from "@/components/staff/page-loader";

export default function MenuPage() {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <MenuContent />
    </Suspense>
  );
}

async function MenuContent() {
  await connection();
  await requireStaff(ROUTE_ACCESS["/admin/menu"], "/admin/menu");
  const db = await createClient();

  const [
    items,
    stations,
    categories,
    variants,
    groups,
    addons,
    rules,
    caps,
    priceLists,
    priceItems,
    roomLists,
    allRooms,
  ] = await Promise.all([
    db
      .from("menu_items")
      .select(
        "id, name, station_id, category_id, diet, sku, hsn_code, tax_rate_bp, tax_inclusive, active, available, image_path",
      )
      .eq("active", true)
      .order("name"),
    db.from("stations").select("id, name").order("name"),
    db.from("menu_categories").select("id, name").order("name"),
    db
      .from("menu_item_variants")
      .select("id, item_id, name, price_paise")
      .eq("active", true)
      .order("sort_order")
      .order("created_at"),
    db.from("addon_groups").select("id, item_id, name, min_select, max_select"),
    db.from("addons").select("id, group_id, name, price_paise"),
    db
      .from("discount_rules")
      .select(
        "id, name, kind, scope, percent_bp, flat_paise, menu_item_id, category_id, start_minute, end_minute, requires_manager_approval",
      )
      .order("name"),
    db.from("discount_role_caps").select("rule_id, role, max_paise"),
    db.from("price_lists").select("id, order_type").is("floor_id", null),
    db
      .from("price_list_items")
      .select("price_list_id, variant_id, addon_id, price_paise"),
    db
      .from("price_lists")
      .select("id, floor_id")
      .eq("order_type", "dine_in")
      .not("floor_id", "is", null),
    db
      .from("floors")
      .select("id, name, sort_order, service_mode")
      .order("sort_order")
      .order("name"),
  ]);

  const rooms = (allRooms.data ?? []).map(toFloorRoom).sort(compareRooms);
  // Each item's own price in a room (room price lists).
  const roomByList = new Map(
    (roomLists.data ?? []).map((list) => [list.id, list.floor_id as string]),
  );
  const roomPriceByVariant = new Map<string, Record<string, number>>();
  for (const row of priceItems.data ?? []) {
    const roomId = roomByList.get(row.price_list_id);
    if (!roomId || !row.variant_id) {
      continue;
    }
    roomPriceByVariant.set(row.variant_id, {
      ...(roomPriceByVariant.get(row.variant_id) ?? {}),
      [roomId]: row.price_paise,
    });
  }

  const deliveryList = (priceLists.data ?? []).find(
    (list) => list.order_type === "delivery",
  );

  // A general dine-in price from an older version; no screen edits it.
  const dineInList = (priceLists.data ?? []).find(
    (list) => list.order_type === "dine_in",
  );
  const dineInByVariant = new Map(
    (priceItems.data ?? [])
      .filter(
        (row) =>
          row.price_list_id === dineInList?.id && row.variant_id !== null,
      )
      .map((row) => [row.variant_id as string, row.price_paise]),
  );

  const deliveryPriceByVariant = new Map<string, number>(
    (priceItems.data ?? [])
      .filter(
        (row) =>
          row.price_list_id === deliveryList?.id &&
          row.variant_id !== null &&
          row.addon_id === null,
      )
      .map((row) => [row.variant_id as string, row.price_paise]),
  );

  const variantsByItem = new Map<
    string,
    {
      id: string;
      name: string;
      pricePaise: number;
      deliveryPaise: number | null;
      roomPaise: Record<string, number>;
    }[]
  >();
  for (const v of variants.data ?? []) {
    const list = variantsByItem.get(v.item_id) ?? [];
    list.push({
      id: v.id,
      name: v.name,
      pricePaise: v.price_paise,
      deliveryPaise: deliveryPriceByVariant.get(v.id) ?? null,
      roomPaise: roomPricesToStart(
        rooms,
        roomPriceByVariant.get(v.id) ?? {},
        dineInByVariant.get(v.id) ?? null,
      ),
    });
    variantsByItem.set(v.item_id, list);
  }

  const addonsByGroup = new Map<
    string,
    { id: string; name: string; pricePaise: number }[]
  >();
  for (const a of addons.data ?? []) {
    const list = addonsByGroup.get(a.group_id) ?? [];
    list.push({ id: a.id, name: a.name, pricePaise: a.price_paise });
    addonsByGroup.set(a.group_id, list);
  }

  const groupsByItem = new Map<
    string,
    {
      id: string;
      name: string;
      minSelect: number;
      maxSelect: number;
      addons: { id: string; name: string; pricePaise: number }[];
    }[]
  >();
  for (const g of groups.data ?? []) {
    const list = groupsByItem.get(g.item_id) ?? [];
    list.push({
      id: g.id,
      name: g.name,
      minSelect: g.min_select,
      maxSelect: g.max_select,
      addons: addonsByGroup.get(g.id) ?? [],
    });
    groupsByItem.set(g.item_id, list);
  }

  const itemDrafts: MenuItemDraft[] = (items.data ?? []).map((item) => ({
    id: item.id,
    name: item.name,
    stationId: item.station_id,
    categoryId: item.category_id,
    diet: item.diet,
    hsnCode: item.hsn_code ?? "",
    taxRateBp: item.tax_rate_bp,
    taxInclusive: item.tax_inclusive,
    sku: item.sku ?? "",
    active: item.active,
    available: item.available,
    imagePath: item.image_path ?? null,
    variants: variantsByItem.get(item.id) ?? [],
    groups: groupsByItem.get(item.id) ?? [],
  }));

  const discountDrafts: DiscountDraft[] = (rules.data ?? []).map((rule) => ({
    id: rule.id,
    name: rule.name,
    kind: rule.kind,
    percentBp: rule.percent_bp,
    flatPaise: rule.flat_paise,
    scope: rule.scope,
    menuItemId: rule.menu_item_id,
    categoryId: rule.category_id,
    startMinute: rule.start_minute,
    endMinute: rule.end_minute,
    requiresManagerApproval: rule.requires_manager_approval,
    cashierMaxPaise:
      (caps.data ?? []).find(
        (cap) => cap.rule_id === rule.id && cap.role === "cashier",
      )?.max_paise ?? null,
  }));

  return (
    <MenuEditor
      stations={stations.data ?? []}
      categories={categories.data ?? []}
      rules={(rules.data ?? []).map((rule) => ({
        id: rule.id,
        name: rule.name,
        kind: rule.kind,
        scope: rule.scope,
      }))}
      itemDrafts={itemDrafts}
      discountDrafts={discountDrafts}
      rooms={rooms.map((room) => ({ id: room.id, name: roomTitle(room) }))}
    />
  );
}
