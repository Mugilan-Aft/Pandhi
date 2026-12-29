"use server";

import { z } from "zod";

import type { StaffRole } from "@/lib/auth/nav";
import { requireStaff } from "@/lib/auth/dal";
import { createClient } from "@/lib/db/server";
import type { KitchenTicket } from "@/lib/pos/kot-queue";

const kitchenRoles = [
  "owner",
  "manager",
  "cashier",
  "captain",
  "kitchen",
] as const satisfies readonly StaffRole[];

const slipSchema = z.object({
  kotId: z.uuid(),
  kotNo: z.number().int().positive(),
  /** customer_qr | counter | captain — AC QR slips print at settlement too. */
  source: z.enum(["customer_qr", "counter", "captain"]).optional(),
  /** Set after a successful till print — settlement skips these. */
  printedAt: z.string().nullable().optional(),
  /** added / cancel: what changed when the bill was edited before payment. */
  kind: z.enum(["order", "added", "cancel"]).optional(),
  /** Rev n of a bill revised before payment, on its added / cancel tickets. */
  revisionNo: z.number().int().nullable().optional(),
  stationName: z.string(),
  /** Restaurant profile name for the KOT header. */
  restaurantName: z.string(),
  billNo: z.string(),
  tableName: z.string().nullable(),
  /** "Non-AC", "Takeaway", or the room of a bill without a table. */
  roomName: z.string().nullable().optional(),
  note: z.string().nullable(),
  lines: z.array(
    z.object({
      /** The bill line, so the KOT queue knows what it has printed. */
      id: z.string().optional(),
      qty: z.number().int(),
      itemName: z.string(),
      variantName: z.string(),
      note: z.string().nullable(),
    }),
  ),
});

export type KotSlip = z.infer<typeof slipSchema>;

type KotTicketRow = {
  id: string;
  kot_no: number;
  bill_id: string;
  station_id: string;
  source: string | null;
  printed_at: string | null;
  kind?: string | null;
  revision_no?: number | null;
};

async function buildSlipsForTickets(
  db: Awaited<ReturnType<typeof createClient>>,
  tickets: KotTicketRow[],
  billIdHint?: string,
): Promise<{ slips: KotSlip[]; error: string | null }> {
  if (tickets.length === 0) {
    return { slips: [], error: null };
  }
  const billIds = [...new Set(tickets.map((ticket) => ticket.bill_id))];
  const { data: bills, error: billError } = await db
    .from("bills")
    .select(
      "id, bill_no, note, table_id, floor_id, service_area, order_type, restaurant_id, status",
    )
    .in("id", billIds);
  if (billError) {
    return { slips: [], error: billError.message };
  }
  const billById = new Map((bills ?? []).map((bill) => [bill.id, bill]));
  const ticketIds = tickets.map((ticket) => ticket.id);
  const tableIds = [
    ...new Set(
      (bills ?? [])
        .map((bill) => bill.table_id)
        .filter((id): id is string => typeof id === "string"),
    ),
  ];
  const floorIds = [
    ...new Set(
      (bills ?? [])
        .filter((bill) => !bill.table_id && bill.floor_id)
        .map((bill) => bill.floor_id as string),
    ),
  ];
  const restaurantIds = [
    ...new Set(
      (bills ?? [])
        .map((bill) => bill.restaurant_id)
        .filter((id): id is string => typeof id === "string"),
    ),
  ];
  const items = await db
    .from("kot_items")
    .select("kot_id, bill_line_id, qty, item_name, variant_name, note")
    .in("kot_id", ticketIds);
  // By line, not by bill: a cancelled item is on the bill that was edited.
  const lineIds = [
    ...new Set(
      (items.data ?? []).flatMap((item) =>
        item.bill_line_id ? [item.bill_line_id] : [],
      ),
    ),
  ];
  const [stations, lines, tables, floors, restaurants] = await Promise.all([
    db.from("stations").select("id, name"),
    lineIds.length > 0
      ? db
          .from("bill_lines")
          .select("id, bill_id, item_name, variant_name, qty, note, kind")
          .in("id", lineIds)
      : Promise.resolve({
          data: [] as {
            id: string;
            bill_id: string;
            item_name: string;
            variant_name: string;
            qty: number;
            note: string | null;
            kind: string;
          }[],
        }),
    tableIds.length > 0
      ? db.from("dining_tables").select("id, name").in("id", tableIds)
      : Promise.resolve({ data: [] as { id: string; name: string }[] }),
    floorIds.length > 0
      ? db.from("floors").select("id, name").in("id", floorIds)
      : Promise.resolve({ data: [] as { id: string; name: string }[] }),
    restaurantIds.length > 0
      ? db.from("restaurants").select("id, name").in("id", restaurantIds)
      : Promise.resolve({ data: [] as { id: string; name: string }[] }),
  ]);
  const stationName = new Map(
    (stations.data ?? []).map((station) => [station.id, station.name]),
  );
  const lineById = new Map((lines.data ?? []).map((line) => [line.id, line]));
  const tableName = new Map(
    (tables.data ?? []).map((table) => [table.id, table.name]),
  );
  const floorName = new Map(
    (floors.data ?? []).map((floor) => [floor.id, floor.name]),
  );
  const restaurantName = new Map(
    (restaurants.data ?? []).map((row) => [row.id, row.name]),
  );
  const slips = tickets.map((ticket) => {
    const bill = billById.get(ticket.bill_id);
    // A Non-AC table says so; an AC table is just its name.
    const roomLabel =
      bill?.service_area === "non_ac"
        ? "Non-AC"
        : bill?.table_id
          ? null
          : bill?.order_type === "takeaway"
            ? "Takeaway"
            : bill?.floor_id
              ? (floorName.get(bill.floor_id) ?? null)
              : null;
    return {
      kotId: ticket.id,
      kotNo: ticket.kot_no,
      source:
        ticket.source === "customer_qr" ||
        ticket.source === "counter" ||
        ticket.source === "captain"
          ? ticket.source
          : undefined,
      printedAt: ticket.printed_at,
      kind:
        ticket.kind === "added" || ticket.kind === "cancel"
          ? ticket.kind
          : "order",
      revisionNo: ticket.revision_no ?? null,
      stationName: stationName.get(ticket.station_id) ?? "Station",
      restaurantName:
        (bill?.restaurant_id
          ? restaurantName.get(bill.restaurant_id)?.trim()
          : null) || "Restaurant",
      billNo: bill?.bill_no ?? "",
      tableName: bill?.table_id ? (tableName.get(bill.table_id) ?? null) : null,
      roomName: roomLabel,
      note: bill?.note ?? null,
      lines: (items.data ?? [])
        .filter((item) => item.kot_id === ticket.id)
        .flatMap((item) => {
          const line = item.bill_line_id
            ? lineById.get(item.bill_line_id)
            : undefined;
          if (!line) {
            // Removed by a later revision: the ticket says what it said.
            return item.item_name
              ? [
                  {
                    qty: item.qty ?? 0,
                    itemName: item.item_name,
                    variantName: item.variant_name ?? "",
                    note: item.note,
                  },
                ]
              : [];
          }
          if (line.kind !== "item") {
            return [];
          }
          return [
            {
              id: line.id,
              // An edit sends only the difference: part of the line.
              qty: item.qty ?? line.qty,
              itemName: line.item_name,
              variantName: line.variant_name,
              note: line.note,
            },
          ];
        }),
    };
  });
  const parsedSlips = z.array(slipSchema).safeParse(slips);
  if (!parsedSlips.success) {
    return {
      slips: [] as KotSlip[],
      error: billIdHint
        ? "The tickets could not be read."
        : "The tickets could not be read.",
    };
  }
  return { slips: parsedSlips.data, error: null };
}

export async function listKots(billId: string) {
  await requireStaff(kitchenRoles);
  const parsed = z.uuid().safeParse(billId);
  if (!parsed.success) {
    return { slips: [] as KotSlip[], error: "Bill was not found." };
  }
  const db = await createClient();
  const { data: tickets, error } = await db
    .from("kots")
    .select(
      "id, kot_no, bill_id, station_id, source, printed_at, kind, revision_no",
    )
    .eq("bill_id", parsed.data)
    .order("kot_no");
  if (error) {
    return { slips: [] as KotSlip[], error: error.message };
  }
  return buildSlipsForTickets(
    db,
    (tickets ?? []) as KotTicketRow[],
    parsed.data,
  );
}

/**
 * Every ticket since `since`, with what the KOT queue needs to decide about
 * it. The queue applies the rules (src/lib/pos/kot-queue.ts).
 */
export async function listKitchenTickets(
  since: string,
): Promise<
  | { enabled: boolean; tickets: KitchenTicket[]; error: null }
  | { error: string }
> {
  const staff = await requireStaff(kitchenRoles);
  const from = z.iso.datetime().safeParse(since);
  if (!from.success) {
    return { error: "Unknown start time." };
  }
  const db = await createClient();
  const [settings, rows] = await Promise.all([
    db
      .from("restaurants")
      .select("print_counter_kot")
      .eq("id", staff.restaurantId)
      .maybeSingle(),
    db
      .from("kots")
      .select(
        "id, kot_no, bill_id, station_id, source, printed_at, kind, revision_no, created_at",
      )
      .gte("created_at", from.data)
      .order("created_at")
      .limit(500),
  ]);
  if (settings.error || rows.error) {
    return { error: (settings.error ?? rows.error)?.message ?? "Not read." };
  }
  const tickets = rows.data ?? [];
  if (tickets.length === 0) {
    return {
      enabled: settings.data?.print_counter_kot ?? true,
      tickets: [],
      error: null,
    };
  }
  const billIds = [...new Set(tickets.map((ticket) => ticket.bill_id))];
  const [built, bills, replacements] = await Promise.all([
    buildSlipsForTickets(db, tickets as KotTicketRow[]),
    db
      .from("bills")
      .select("id, order_type, service_area, status, replaces_bill_id")
      .in("id", billIds),
    // A bill that was edited: its replacement tells the kitchen what changed.
    db.from("bills").select("replaces_bill_id").in("replaces_bill_id", billIds),
  ]);
  if (built.error || bills.error || replacements.error) {
    return {
      error:
        built.error ??
        bills.error?.message ??
        replacements.error?.message ??
        "Not read.",
    };
  }
  const replaced = new Set(
    (replacements.data ?? []).flatMap((row) => row.replaces_bill_id ?? []),
  );
  const billById = new Map((bills.data ?? []).map((bill) => [bill.id, bill]));
  const rowById = new Map(tickets.map((ticket) => [ticket.id, ticket]));
  return {
    enabled: settings.data?.print_counter_kot ?? true,
    error: null,
    tickets: built.slips.flatMap((slip) => {
      const row = rowById.get(slip.kotId);
      const bill = row ? billById.get(row.bill_id) : undefined;
      return row && bill
        ? [
            {
              slip,
              createdAt: row.created_at,
              orderType: bill.order_type,
              serviceArea: bill.service_area,
              status: bill.status,
              replacesBillId: bill.replaces_bill_id,
              isReplaced: replaced.has(bill.id),
            },
          ]
        : [];
    }),
  };
}

/**
 * Unprinted customer_qr tickets on open table bills — printed by the till on
 * arrival (and again from Requests if the first print missed).
 */
export async function listUnprintedQrKots() {
  await requireStaff(kitchenRoles);
  const db = await createClient();
  const { data: openBills, error: billError } = await db
    .from("bills")
    .select("id")
    .eq("status", "open")
    .eq("order_type", "dine_in");
  if (billError) {
    return { slips: [] as KotSlip[], error: billError.message };
  }
  const billIds = (openBills ?? []).map((bill) => bill.id);
  if (billIds.length === 0) {
    return { slips: [] as KotSlip[], error: null };
  }
  const { data: tickets, error } = await db
    .from("kots")
    .select("id, kot_no, bill_id, station_id, source, printed_at")
    .in("bill_id", billIds)
    .eq("source", "customer_qr")
    .is("printed_at", null)
    .order("created_at");
  if (error) {
    return { slips: [] as KotSlip[], error: error.message };
  }
  return buildSlipsForTickets(db, (tickets ?? []) as KotTicketRow[]);
}

export async function markKotPrinted(kotId: string) {
  await requireStaff(kitchenRoles);
  const parsed = z.uuid().safeParse(kotId);
  if (!parsed.success) {
    return { error: "Kitchen ticket was not found." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("mark_kot_printed", {
    p_kot_id: parsed.data,
  });
  if (error) {
    return { error: error.message };
  }
  if (
    data &&
    typeof data === "object" &&
    "error" in data &&
    typeof (data as { error?: unknown }).error === "string"
  ) {
    return { error: (data as { error: string }).error };
  }
  return { error: null };
}
