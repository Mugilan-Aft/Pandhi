import { getPool } from "@/lib/db";
import { menuImageUrl } from "@/lib/images";
import { areaOf } from "@/lib/place";
import type { Diet, PublicAddon, PublicItem, PublicMenu } from "@/lib/types";

export type MenuResult =
  { ok: true; menu: PublicMenu } | { ok: false; reason: "invalid" | "empty" };

type TableRow = {
  restaurant_id: string;
  restaurant_name: string;
  table_name: string;
  floor_name: string | null;
  floor_id: string;
  active: boolean;
  service_mode: string | null;
};

type ItemRow = {
  item_id: string;
  variant_id: string;
  name: string;
  diet: Diet;
  category_name: string | null;
  image_path: string | null;
  available: boolean;
  price_paise: string | number;
};

type AddonRow = {
  item_id: string;
  id: string;
  name: string;
  group_name: string;
  min_select: number;
  max_select: number;
  price_paise: string | number;
};

const uuid =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function cleanToken(value: unknown): string | null {
  if (typeof value !== "string") {
    return null;
  }
  const token = value.trim();
  if (token.length < 8 || token.length > 80) {
    return null;
  }
  return token;
}

export function cleanTableCode(value: unknown): string | null {
  if (typeof value !== "string") {
    return null;
  }
  const code = value.trim();
  if (code.length < 1 || code.length > 40) {
    return null;
  }
  return code;
}

/**
 * Resolve one QR token to its active table's name, in any room.
 * Used for /t/<token> compatibility links from older QR cards.
 */
export async function tableCodeFromToken(
  token: string,
): Promise<string | null> {
  const qr = cleanToken(token);
  if (!qr) {
    return null;
  }
  const pool = getPool();
  const table = await pool.query<Pick<TableRow, "table_name" | "active">>(
    `select
       t.name as table_name,
       t.active
     from public.dining_tables as t
     where t.qr_token = $1
     limit 1`,
    [qr],
  );
  const seated = table.rows[0];
  if (!seated || !seated.active) {
    return null;
  }
  return seated.table_name;
}

/**
 * Active menu for one table. Prices come from Postgres (the room's
 * dine-in price list when one exists, otherwise the variant price).
 */
export async function loadPublicMenu(
  tableCode: string,
  token: string,
): Promise<MenuResult> {
  const code = cleanTableCode(tableCode);
  const qr = cleanToken(token);
  if (!code || !qr) {
    return { ok: false, reason: "invalid" };
  }
  const pool = getPool();
  const table = await pool.query<TableRow>(
    `select
       t.restaurant_id,
       r.name as restaurant_name,
       t.name as table_name,
       f.name as floor_name,
       t.floor_id,
       t.active,
       f.service_mode
     from public.dining_tables as t
     join public.restaurants as r on r.id = t.restaurant_id
     left join public.floors as f on f.id = t.floor_id
     where t.qr_token = $1
       and lower(t.name) = lower($2)`,
    [qr, code],
  );
  const seated = table.rows[0];
  if (!seated || !seated.active) {
    return { ok: false, reason: "invalid" };
  }
  const items = await pool.query<ItemRow>(
    `select
       i.id as item_id,
       v.id as variant_id,
       i.name,
       i.diet::text as diet,
       c.name as category_name,
       i.image_path,
       i.available,
       app.menu_price_paise(
         i.restaurant_id,
         'dine_in'::public.order_type,
         v.id,
         null,
         v.price_paise,
         $2::uuid
       ) as price_paise
     from public.menu_items as i
     left join public.menu_categories as c
       on c.id = i.category_id and c.active
     join lateral (
       select id, price_paise
       from public.menu_item_variants
       where item_id = i.id and restaurant_id = i.restaurant_id and active
       order by sort_order, created_at, id
       limit 1
     ) as v on true
     where i.restaurant_id = $1
       and i.active
     order by c.name nulls last, i.name`,
    [seated.restaurant_id, seated.floor_id],
  );
  const addons = await pool.query<AddonRow>(
    `select
       i.id as item_id,
       a.id,
       a.name,
       g.name as group_name,
       g.min_select,
       g.max_select,
       app.menu_price_paise(
         i.restaurant_id,
         'dine_in'::public.order_type,
         null,
         a.id,
         a.price_paise,
         $2::uuid
       ) as price_paise
     from public.menu_items as i
     join public.addon_groups as g
       on g.item_id = i.id and g.restaurant_id = i.restaurant_id and g.active
     join public.addons as a
       on a.group_id = g.id and a.restaurant_id = i.restaurant_id and a.active
     where i.restaurant_id = $1
       and i.active
     order by g.name, a.name`,
    [seated.restaurant_id, seated.floor_id],
  );
  const addonsByItem = new Map<string, PublicAddon[]>();
  for (const row of addons.rows) {
    const list = addonsByItem.get(row.item_id) ?? [];
    list.push({
      id: row.id,
      name: row.name,
      groupName: row.group_name,
      minSelect: row.min_select,
      maxSelect: row.max_select,
      pricePaise: Number(row.price_paise),
    });
    addonsByItem.set(row.item_id, list);
  }
  const menuItems: PublicItem[] = items.rows
    .filter((row) => uuid.test(row.variant_id))
    .map((row) => ({
      id: row.item_id,
      variantId: row.variant_id,
      name: row.name,
      diet: row.diet,
      category: row.category_name ?? "Menu",
      pricePaise: Number(row.price_paise),
      imageUrl: menuImageUrl(row.image_path),
      available: row.available,
      addons: addonsByItem.get(row.item_id) ?? [],
    }));
  if (menuItems.length === 0) {
    return {
      ok: true,
      menu: {
        restaurantName: seated.restaurant_name,
        tableName: seated.table_name,
        floorName: seated.floor_name,
        area: areaOf(seated.service_mode),
        items: [],
      },
    };
  }
  return {
    ok: true,
    menu: {
      restaurantName: seated.restaurant_name,
      tableName: seated.table_name,
      floorName: seated.floor_name,
      area: areaOf(seated.service_mode),
      items: menuItems,
    },
  };
}
