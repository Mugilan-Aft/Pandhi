"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";

import { requireStaff } from "@/lib/auth/dal";
import {
  bulkTablesSchema,
  floorReorderSchema,
  floorSaveSchema,
  tableSaveSchema,
} from "@/lib/floor/admin-schema";
import { createClient } from "@/lib/db/server";

const idSchema = z.uuid();

function revalidateFloorPaths() {
  revalidatePath("/admin/floors");
  revalidatePath("/tables");
  revalidatePath("/pos");
  revalidatePath("/captain");
}

export async function saveFloor(input: unknown) {
  await requireStaff(["owner", "manager"]);
  const parsed = floorSaveSchema.safeParse(input);
  if (!parsed.success) {
    return {
      floor: null,
      error: parsed.error.issues[0]?.message ?? "Check floor details.",
    };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("save_floor", {
    p_floor_id: (parsed.data.id ?? undefined) as string,
    p_name: parsed.data.name,
    p_service_mode: parsed.data.serviceMode,
  });
  if (error) {
    return { floor: null, error: error.message };
  }
  revalidateFloorPaths();
  return { floor: data, error: null };
}

export async function reorderFloors(floorIds: unknown) {
  await requireStaff(["owner", "manager"]);
  const parsed = floorReorderSchema.safeParse({ floorIds });
  if (!parsed.success) {
    return {
      error: parsed.error.issues[0]?.message ?? "Choose floors to reorder.",
    };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("reorder_floors", {
    p_floor_ids: parsed.data.floorIds,
  });
  if (error) {
    return { error: error.message };
  }
  revalidateFloorPaths();
  return { error: null };
}

export async function deleteFloor(floorId: string) {
  await requireStaff(["owner", "manager"]);
  const parsed = idSchema.safeParse(floorId);
  if (!parsed.success) {
    return { error: "Floor was not found." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("delete_floor", {
    p_floor_id: parsed.data,
  });
  if (error) {
    return { error: error.message };
  }
  revalidateFloorPaths();
  return { error: null };
}

export async function saveTable(input: unknown) {
  await requireStaff(["owner", "manager"]);
  const parsed = tableSaveSchema.safeParse(input);
  if (!parsed.success) {
    return {
      table: null,
      error: parsed.error.issues[0]?.message ?? "Check table details.",
    };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("save_table", {
    p_table_id: (parsed.data.id ?? undefined) as string,
    p_floor_id: parsed.data.floorId,
    p_name: parsed.data.name,
    p_seats: parsed.data.seats,
  });
  if (error) {
    return { table: null, error: error.message };
  }
  revalidateFloorPaths();
  return { table: data, error: null };
}

/** Hard-deletes a table that has never had a bill (owner or manager). */
export async function deleteTable(tableId: string) {
  await requireStaff(["owner", "manager"]);
  const parsed = idSchema.safeParse(tableId);
  if (!parsed.success) {
    return { error: "Table was not found." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("delete_table", {
    p_table_id: parsed.data,
  });
  if (error) {
    return { error: error.message };
  }
  revalidateFloorPaths();
  return { error: null };
}

export async function createTablesBulk(input: unknown) {
  await requireStaff(["owner", "manager"]);
  const parsed = bulkTablesSchema.safeParse(input);
  if (!parsed.success) {
    return {
      count: 0,
      error: parsed.error.issues[0]?.message ?? "Check bulk table details.",
    };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("create_tables_bulk", {
    p_floor_id: parsed.data.floorId,
    p_prefix: parsed.data.prefix,
    p_count: parsed.data.count,
    p_start_number: parsed.data.startNumber,
    p_seats: parsed.data.seats,
  });
  if (error) {
    return { count: 0, error: error.message };
  }
  revalidateFloorPaths();
  return {
    count: Array.isArray(data) ? data.length : parsed.data.count,
    error: null,
  };
}

export async function setTableActive(tableId: string, active: boolean) {
  await requireStaff(["owner", "manager"]);
  const parsed = z
    .object({ tableId: idSchema, active: z.boolean() })
    .safeParse({ tableId, active });
  if (!parsed.success) {
    return { table: null, error: "Table was not found." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("set_table_active", {
    p_table_id: parsed.data.tableId,
    p_active: parsed.data.active,
  });
  if (error) {
    return { table: null, error: error.message };
  }
  revalidateFloorPaths();
  return { table: data, error: null };
}
