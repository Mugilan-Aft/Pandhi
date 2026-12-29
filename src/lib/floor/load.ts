import type { NeonPostgrestClient } from "@neon/postgrest-js";

import type {
  FloorRoom,
  FloorTable,
  FloorVariant,
  TableReservation,
  TableStatus,
} from "@/app/(staff)/floor-map";
import type { Database } from "@/lib/db/database.types";
import { itemLabel } from "@/lib/menu/variant-label";
import { compareRooms, toFloorRoom } from "@/lib/floor/admin-schema";
import { visibleTableStatus } from "@/lib/floor/table-status";

type Client = NeonPostgrestClient<Database, "public">;

export async function loadFloor(db: Client): Promise<{
  rooms: FloorRoom[];
  tables: FloorTable[];
  variants: FloorVariant[];
  graceMinutes: number;
  timeZone: string;
}> {
  await db.schema("app").rpc("expire_stale_reservations");

  const [floors, tables, reservations, restaurants, variants, items] =
    await Promise.all([
      db
        .from("floors")
        .select("id, name, sort_order, service_mode")
        .order("sort_order")
        .order("name"),
      db
        .from("dining_tables")
        .select(
          "id, floor_id, name, seats, status, qr_token, sort_order, active",
        )
        .eq("active", true)
        .order("sort_order"),
      db
        .from("reservations")
        .select(
          "id, table_id, guest_name, phone, party_size, reserved_for, grace_minutes",
        )
        .eq("status", "active"),
      db
        .from("restaurants")
        .select("reservation_grace_minutes, timezone")
        .limit(1)
        .maybeSingle(),
      db
        .from("menu_item_variants")
        .select("id, name, item_id")
        .eq("active", true)
        .order("name"),
      db.from("menu_items").select("id, name"),
    ]);

  const itemName = new Map(
    (items.data ?? []).map((item) => [item.id, item.name]),
  );
  const reservationByTable = new Map<string, TableReservation>();
  for (const row of reservations.data ?? []) {
    reservationByTable.set(row.table_id, {
      id: row.id,
      guestName: row.guest_name,
      phone: row.phone,
      partySize: row.party_size,
      reservedFor: row.reserved_for,
      graceMinutes: row.grace_minutes,
    });
  }

  return {
    rooms: (floors.data ?? []).map(toFloorRoom).sort(compareRooms),
    tables: (tables.data ?? []).flatMap((table) =>
      table.floor_id
        ? [
            {
              id: table.id,
              floorId: table.floor_id,
              name: table.name,
              seats: table.seats,
              active: table.active,
              status: visibleTableStatus(table.status as TableStatus),
              qrToken: table.qr_token,
              sortOrder: table.sort_order,
              reservation: reservationByTable.get(table.id) ?? null,
            },
          ]
        : [],
    ),
    variants: (variants.data ?? []).map((variant) => ({
      id: variant.id,
      label: itemLabel(itemName.get(variant.item_id) ?? "Item", variant.name),
    })),
    graceMinutes: restaurants.data?.reservation_grace_minutes ?? 15,
    timeZone: restaurants.data?.timezone ?? "Asia/Kolkata",
  };
}
