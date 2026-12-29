import { Suspense } from "react";
import { headers } from "next/headers";
import { connection } from "next/server";
import QRCode from "qrcode";

import {
  QrSheet,
  type QrCard,
} from "@/app/(staff)/admin/floors/qr-sheet/qr-sheet";
import { PageLoader } from "@/components/staff/page-loader";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { createClient } from "@/lib/db/server";
import { logoUrl } from "@/lib/restaurant/logo";
import {
  groupTablesByFloor,
  roomTitle,
  toFloorRoom,
} from "@/lib/floor/admin-schema";
import { tableOrderUrl, TABLE_QR_PX } from "@/lib/floor/table-qr";

export default function QrSheetPage() {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <QrSheetContent />
    </Suspense>
  );
}

/** The site the QR codes point to, as the browser reached it. */
async function siteOrigin(): Promise<string> {
  const incoming = await headers();
  const host =
    incoming.get("x-forwarded-host") ?? incoming.get("host") ?? "localhost";
  const proto =
    incoming.get("x-forwarded-proto") ??
    (host.startsWith("localhost") ? "http" : "https");
  return `${proto}://${host}`;
}

async function QrSheetContent() {
  await connection();
  const staff = await requireStaff(
    ROUTE_ACCESS["/admin/floors"],
    "/admin/floors/qr-sheet",
  );
  const db = await createClient();
  const [restaurant, rooms, tables] = await Promise.all([
    db
      .from("restaurants")
      .select("name, logo_path")
      .eq("id", staff.restaurantId)
      .maybeSingle(),
    db
      .from("floors")
      .select("id, name, sort_order, service_mode")
      .order("sort_order")
      .order("name"),
    db
      .from("dining_tables")
      .select("id, floor_id, name, qr_token, sort_order")
      .eq("active", true)
      .order("sort_order")
      .order("name"),
  ]);

  const origin = await siteOrigin();
  const groups = groupTablesByFloor(
    (rooms.data ?? []).map(toFloorRoom),
    (tables.data ?? []).flatMap((table) =>
      table.floor_id
        ? [
            {
              id: table.id,
              floorId: table.floor_id,
              name: table.name,
              sortOrder: table.sort_order,
              qrToken: table.qr_token,
            },
          ]
        : [],
    ),
  );
  const cards: QrCard[] = await Promise.all(
    groups.flatMap(({ room, tables: roomTables }) =>
      roomTables.map(async (table) => ({
        id: table.id,
        tableName: table.name,
        room: roomTitle(room),
        qrSrc: await QRCode.toDataURL(
          tableOrderUrl(table.qrToken, origin).url,
          { width: TABLE_QR_PX, margin: 2, errorCorrectionLevel: "M" },
        ),
      })),
    ),
  );

  return (
    <QrSheet
      restaurantName={restaurant.data?.name ?? "Restaurant"}
      logoSrc={logoUrl(restaurant.data?.logo_path)}
      isPublic={tableOrderUrl("check", origin).forPrint}
      cards={cards}
    />
  );
}
