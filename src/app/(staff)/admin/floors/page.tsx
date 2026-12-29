import { Suspense } from "react";
import { connection } from "next/server";

import {
  FloorManager,
  type ManagedFloor,
  type ManagedTable,
} from "@/app/(staff)/admin/floors/floor-manager";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { createClient } from "@/lib/db/server";
import { PageLoader } from "@/components/staff/page-loader";
import { visibleTableStatus } from "@/lib/floor/table-status";

export default function AdminFloorsPage() {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <AdminFloorsContent />
    </Suspense>
  );
}

async function AdminFloorsContent() {
  await connection();
  const staff = await requireStaff(
    ROUTE_ACCESS["/admin/floors"],
    "/admin/floors",
  );
  const db = await createClient();

  const [floorsRes, tablesRes, billedRes, restaurantRes] = await Promise.all([
    db
      .from("floors")
      .select("id, name, sort_order, service_mode")
      .order("sort_order")
      .order("name"),
    db
      .from("dining_tables")
      .select("id, floor_id, name, seats, status, active, qr_token, sort_order")
      .order("sort_order")
      .order("name"),
    db.schema("app").rpc("tables_with_bills"),
    db
      .from("restaurants")
      .select("name")
      .eq("id", staff.restaurantId)
      .maybeSingle(),
  ]);

  const billedIds = new Set(
    Array.isArray(billedRes.data) ? billedRes.data : [],
  );

  const floors: ManagedFloor[] = (floorsRes.data ?? []).map((floor) => ({
    id: floor.id,
    name: floor.name,
    sortOrder: floor.sort_order,
    serviceMode:
      floor.service_mode === "counter"
        ? ("counter" as const)
        : ("table" as const),
  }));

  const tables: ManagedTable[] = (tablesRes.data ?? []).flatMap((table) =>
    table.floor_id
      ? [
          {
            id: table.id,
            floorId: table.floor_id,
            name: table.name,
            seats: table.seats,
            status: visibleTableStatus(table.status),
            active: table.active,
            qrToken: table.qr_token,
            sortOrder: table.sort_order,
            hasBills: billedIds.has(table.id),
          },
        ]
      : [],
  );

  return (
    <FloorManager
      restaurantName={restaurantRes.data?.name ?? "Restaurant"}
      initialFloors={floors}
      initialTables={tables}
    />
  );
}
