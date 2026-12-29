import { connection } from "next/server";

import { TablesHub } from "@/app/(staff)/tables/tables-hub";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { loadFloor } from "@/lib/floor/load";
import type { TableRequestEntry } from "@/lib/floor/reservations";
import { createClient } from "@/lib/db/server";

export type TablesHubTab = "floor" | "requests";

function readTableInfo(value: unknown): {
  id: string | null;
  name: string;
  floorId: string | null;
} {
  if (Array.isArray(value)) {
    return readTableInfo(value[0]);
  }
  if (value && typeof value === "object") {
    const row = value as {
      id?: unknown;
      name?: unknown;
      floor_id?: unknown;
    };
    return {
      id: typeof row.id === "string" ? row.id : null,
      name: typeof row.name === "string" ? row.name : "Table",
      floorId: typeof row.floor_id === "string" ? row.floor_id : null,
    };
  }
  return { id: null, name: "Table", floorId: null };
}

export default function TablesPage({
  searchParams,
}: {
  searchParams: Promise<{ tab?: string }>;
}) {
  // tables/loading.tsx is this page's Suspense boundary.
  return <TablesContent searchParams={searchParams} />;
}

async function TablesContent({
  searchParams,
}: {
  searchParams: Promise<{ tab?: string }>;
}) {
  await connection();
  const staff = await requireStaff(ROUTE_ACCESS["/tables"], "/tables");
  const query = await searchParams;
  const initialTab: TablesHubTab =
    query.tab === "requests" ? query.tab : "floor";

  const db = await createClient();
  const [floor, serviceRes, waitingOrdersRes, restaurantRes] = await Promise.all([
    loadFloor(db),
    db
      .from("service_requests")
      .select(
        "id, table_id, kind, created_at, acknowledged_at, dining_tables(name, floor_id)",
      )
      .eq("restaurant_id", staff.restaurantId)
      .eq("status", "open")
      .order("created_at", { ascending: true }),
    db
      .from("customer_orders")
      .select(
        "id, table_id, order_ref, created_at, dining_tables(name, floor_id)",
      )
      .eq("restaurant_id", staff.restaurantId)
      .eq("status", "waiting")
      .order("created_at", { ascending: true }),
    db
      .from("restaurants")
      .select("name")
      .eq("id", staff.restaurantId)
      .maybeSingle(),
  ]);

  const floorNameById = new Map(
    floor.rooms.map((room) => [room.id, room.name]),
  );

  const requests: TableRequestEntry[] = [
    ...(serviceRes.data ?? []).map((row) => {
      const table = readTableInfo(row.dining_tables);
      return {
        id: row.id,
        entryType: "service_request" as const,
        tableId: row.table_id,
        tableName: table.name,
        floorName: table.floorId
          ? (floorNameById.get(table.floorId) ?? null)
          : null,
        kindLabel:
          row.kind === "request_bill" ? "Bill requested" : "Call staff",
        createdAt: row.created_at,
        acknowledgedAt: row.acknowledged_at,
      };
    }),
    ...(waitingOrdersRes.data ?? []).map((row) => {
      const table = readTableInfo(row.dining_tables);
      return {
        id: row.id,
        entryType: "customer_order" as const,
        tableId: row.table_id,
        tableName: table.name,
        floorName: table.floorId
          ? (floorNameById.get(table.floorId) ?? null)
          : null,
        kindLabel: "QR order waiting approval",
        createdAt: row.created_at,
        acknowledgedAt: null,
      };
    }),
  ];

  const tablesRole =
    staff.role === "owner" ||
    staff.role === "manager" ||
    staff.role === "cashier" ||
    staff.role === "captain"
      ? staff.role
      : null;

  return (
    <TablesHub
      restaurantId={staff.restaurantId}
      role={tablesRole}
      initialTab={initialTab}
      initialRooms={floor.rooms}
      initialTables={floor.tables}
      variants={floor.variants}
      initialRequests={requests}
      restaurantName={restaurantRes.data?.name ?? "Restaurant"}
    />
  );
}
