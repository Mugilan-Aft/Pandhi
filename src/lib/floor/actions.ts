"use server";

import { z } from "zod";

import type { StaffRole } from "@/lib/auth/nav";
import { requireStaff } from "@/lib/auth/dal";
import { createClient } from "@/lib/db/server";

const floorRoles = [
  "owner",
  "manager",
  "cashier",
  "captain",
] as const satisfies readonly StaffRole[];

const idSchema = z.uuid();

function failure(error: { message: string } | null): string | null {
  return error ? error.message : null;
}

async function floorClient() {
  await requireStaff(floorRoles);
  return createClient();
}

export async function openTable(tableId: string) {
  const db = await floorClient();
  const parsed = idSchema.safeParse(tableId);
  if (!parsed.success) {
    return { bill: null, error: "Choose a table." };
  }
  const { data, error } = await db.schema("app").rpc("open_table", {
    p_table_id: parsed.data,
  });
  return { bill: data, error: failure(error) };
}

export async function moveTable(billId: string, toTableId: string) {
  const db = await floorClient();
  const parsed = z
    .object({ billId: idSchema, toTableId: idSchema })
    .safeParse({ billId, toTableId });
  if (!parsed.success) {
    return { error: "Choose a table." };
  }
  const { error } = await db.schema("app").rpc("move_table", {
    p_bill_id: parsed.data.billId,
    p_to_table_id: parsed.data.toTableId,
  });
  return { error: failure(error) };
}

export async function mergeTables(targetBillId: string, sourceBillId: string) {
  const db = await floorClient();
  const parsed = z
    .object({ targetBillId: idSchema, sourceBillId: idSchema })
    .safeParse({ targetBillId, sourceBillId });
  if (!parsed.success) {
    return { error: "Choose two bills." };
  }
  const { error } = await db.schema("app").rpc("merge_tables", {
    p_target_bill_id: parsed.data.targetBillId,
    p_source_bill_id: parsed.data.sourceBillId,
  });
  return { error: failure(error) };
}

export async function splitBill(
  billId: string,
  lineIds: string[],
  toTableId: string,
) {
  const db = await floorClient();
  const parsed = z
    .object({
      billId: idSchema,
      lineIds: z.array(idSchema).min(1),
      toTableId: idSchema,
    })
    .safeParse({ billId, lineIds, toTableId });
  if (!parsed.success) {
    return { error: "Choose items and a table." };
  }
  const { error } = await db.schema("app").rpc("split_bill", {
    p_bill_id: parsed.data.billId,
    p_line_ids: parsed.data.lineIds,
    p_to_table_id: parsed.data.toTableId,
  });
  return { error: failure(error) };
}

export async function transferItems(
  fromBillId: string,
  toBillId: string,
  lineIds: string[],
) {
  const db = await floorClient();
  const parsed = z
    .object({
      fromBillId: idSchema,
      toBillId: idSchema,
      lineIds: z.array(idSchema).min(1),
    })
    .safeParse({ fromBillId, toBillId, lineIds });
  if (!parsed.success) {
    return { error: "Choose items and a bill." };
  }
  const { error } = await db.schema("app").rpc("transfer_lines", {
    p_from_bill_id: parsed.data.fromBillId,
    p_to_bill_id: parsed.data.toBillId,
    p_line_ids: parsed.data.lineIds,
  });
  return { error: failure(error) };
}

const reserveSchema = z.object({
  tableId: idSchema,
  guestName: z.string().trim().min(1).max(80),
  phone: z.string().trim().min(8).max(20),
  partySize: z.coerce.number().int().min(1).max(99),
  reservedFor: z.string().trim().min(1),
});

export async function reserveTable(input: unknown) {
  const db = await floorClient();
  const parsed = reserveSchema.safeParse(input);
  if (!parsed.success) {
    return {
      error: "Enter guest name, phone, party size, and date/time.",
    };
  }
  const timestamp = new Date(parsed.data.reservedFor);
  if (Number.isNaN(timestamp.getTime())) {
    return { error: "Enter a valid reservation date and time." };
  }
  const { error } = await db.schema("app").rpc("reserve_table", {
    p_table_id: parsed.data.tableId,
    p_guest_name: parsed.data.guestName,
    p_phone: parsed.data.phone,
    p_party_size: parsed.data.partySize,
    p_reserved_for: timestamp.toISOString(),
  });
  return { error: failure(error) };
}

export async function updateReservation(input: unknown) {
  const db = await floorClient();
  const parsed = reserveSchema
    .extend({ reservationId: idSchema })
    .safeParse(input);
  if (!parsed.success) {
    return {
      error: "Enter guest name, phone, party size, and date/time.",
    };
  }
  const timestamp = new Date(parsed.data.reservedFor);
  if (Number.isNaN(timestamp.getTime())) {
    return { error: "Enter a valid reservation date and time." };
  }
  const { error } = await db.schema("app").rpc("update_reservation", {
    p_reservation_id: parsed.data.reservationId,
    p_table_id: parsed.data.tableId,
    p_guest_name: parsed.data.guestName,
    p_phone: parsed.data.phone,
    p_party_size: parsed.data.partySize,
    p_reserved_for: timestamp.toISOString(),
  });
  return { error: failure(error) };
}

export async function markReservationNoShow(reservationId: string) {
  const db = await floorClient();
  const parsed = idSchema.safeParse(reservationId);
  if (!parsed.success) {
    return { error: "Choose a reservation." };
  }
  const { error } = await db.schema("app").rpc("mark_reservation_no_show", {
    p_reservation_id: parsed.data,
  });
  return { error: failure(error) };
}

export async function setReservationGraceMinutes(minutes: unknown) {
  await requireStaff(["owner", "manager"]);
  const parsed = z.coerce.number().int().min(1).max(240).safeParse(minutes);
  if (!parsed.success) {
    return { error: "Grace period must be between 1 and 240 minutes." };
  }
  const db = await createClient();
  const { error } = await db
    .schema("app")
    .rpc("set_reservation_grace_minutes", {
      p_minutes: parsed.data,
    });
  return { error: failure(error) };
}

export async function releaseTable(tableId: string) {
  const db = await floorClient();
  const parsed = idSchema.safeParse(tableId);
  if (!parsed.success) {
    return { error: "Choose a table." };
  }
  const { error } = await db.schema("app").rpc("release_table", {
    p_table_id: parsed.data,
  });
  return { error: failure(error) };
}

export async function cancelEmptyBill(billId: string) {
  const db = await floorClient();
  const parsed = idSchema.safeParse(billId);
  if (!parsed.success) {
    return { error: "Choose an open bill." };
  }
  const { error } = await db.schema("app").rpc("cancel_empty_bill", {
    p_bill_id: parsed.data,
  });
  return { error: failure(error) };
}

export async function clearBillRequest(tableId: string) {
  const db = await floorClient();
  const parsed = idSchema.safeParse(tableId);
  if (!parsed.success) {
    return { error: "Choose a table." };
  }
  const { error } = await db.schema("app").rpc("clear_bill_request", {
    p_table_id: parsed.data,
  });
  return { error: failure(error) };
}

export async function rotateTableQr(tableId: string) {
  const db = await floorClient();
  const parsed = idSchema.safeParse(tableId);
  if (!parsed.success) {
    return { token: null, error: "Choose a table." };
  }
  const { data, error } = await db.schema("app").rpc("rotate_table_qr", {
    p_table_id: parsed.data,
  });
  return { token: data, error: failure(error) };
}

export async function requestTableBill(token: string) {
  const parsed = z.string().trim().min(1).max(80).safeParse(token);
  if (!parsed.success) {
    return { error: "This table link is not valid." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("request_bill", {
    p_qr_token: parsed.data,
  });
  return { error: failure(error) };
}
