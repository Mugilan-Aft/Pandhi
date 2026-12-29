"use server";

import { z } from "zod";

import {
  attendanceDeskSchema,
  attendanceMonthSchema,
  type AttendanceDesk,
  type AttendanceMonth,
} from "@/lib/attendance/schema";
import { requireStaff } from "@/lib/auth/dal";
import type { StaffRole } from "@/lib/auth/nav";
import { clientIp } from "@/lib/shifts/ip";
import { createClient } from "@/lib/db/server";

const clockRoles = [
  "owner",
  "manager",
  "cashier",
  "captain",
  "kitchen",
  "inventory",
] as const satisfies readonly StaffRole[];

/** The functions keep this parameter for older tills and ignore it. */
const NO_PIN = "";

function failure(error: { message: string } | null) {
  return error ? error.message : null;
}

export async function loadAttendance(): Promise<
  { desk: AttendanceDesk; error: null } | { error: string }
> {
  await requireStaff(clockRoles);
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("attendance_desk");
  if (error) {
    return { error: error.message };
  }
  const desk = attendanceDeskSchema.safeParse(data);
  if (!desk.success) {
    return { error: "Attendance could not be read." };
  }
  return { desk: desk.data, error: null };
}

export async function clockIn(input: {
  latitude: number | null;
  longitude: number | null;
  userId?: string | null;
}): Promise<{ error: string | null }> {
  await requireStaff(clockRoles);
  const parsedUser =
    input.userId && input.userId.length > 0
      ? z.uuid().safeParse(input.userId)
      : null;
  if (parsedUser && !parsedUser.success) {
    return { error: "Select a staff member." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("clock_in", {
    p_pin: NO_PIN,
    p_ip: (await clientIp()) as string,
    p_latitude: input.latitude as number,
    p_longitude: input.longitude as number,
    p_user_id: (parsedUser?.data ?? null) as string,
  });
  return { error: failure(error) };
}

export async function clockOut(input: {
  latitude: number | null;
  longitude: number | null;
  userId?: string | null;
}): Promise<{ error: string | null }> {
  await requireStaff(clockRoles);
  const parsedUser =
    input.userId && input.userId.length > 0
      ? z.uuid().safeParse(input.userId)
      : null;
  if (parsedUser && !parsedUser.success) {
    return { error: "Select a staff member." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("clock_out", {
    p_pin: NO_PIN,
    p_ip: (await clientIp()) as string,
    p_latitude: input.latitude as number,
    p_longitude: input.longitude as number,
    p_user_id: (parsedUser?.data ?? null) as string,
  });
  return { error: failure(error) };
}

export async function correctAttendance(input: {
  entryId: string;
  clockIn: string;
  clockOut: string;
  reason: string;
}): Promise<{ error: string | null }> {
  await requireStaff(["owner", "manager"]);
  const entryId = z.uuid().safeParse(input.entryId);
  if (!entryId.success || input.reason.trim() === "" || input.clockIn === "") {
    return { error: "Enter the corrected times and a reason." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("correct_attendance", {
    p_entry_id: entryId.data,
    p_clock_in: new Date(input.clockIn).toISOString(),
    p_clock_out: (input.clockOut === ""
      ? null
      : new Date(input.clockOut).toISOString()) as string,
    p_reason: input.reason,
  });
  return { error: failure(error) };
}

export async function exportAttendanceMonth(input: {
  year: string;
  month: string;
}): Promise<{ summary: AttendanceMonth | null; error: string | null }> {
  await requireStaff(["owner", "manager"]);
  const year = Number(input.year);
  const month = Number(input.month);
  if (!Number.isInteger(year) || !Number.isInteger(month)) {
    return { summary: null, error: "Enter a month." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("attendance_month", {
    p_year: year,
    p_month: month,
    p_recorders: true,
  });
  if (error) {
    return { summary: null, error: failure(error) };
  }
  const summary = attendanceMonthSchema.safeParse(data);
  return {
    summary: summary.success ? summary.data : null,
    error: summary.success ? null : "The monthly summary could not be read.",
  };
}

export async function saveAttendanceSettings(input: {
  networks: string;
  latitude: string;
  longitude: string;
  radiusMetres: string;
}): Promise<{ error: string | null }> {
  await requireStaff(["owner", "manager"]);
  const latitude = input.latitude.trim() === "" ? null : Number(input.latitude);
  const longitude =
    input.longitude.trim() === "" ? null : Number(input.longitude);
  const radius =
    input.radiusMetres.trim() === "" ? null : Number(input.radiusMetres);
  if (
    (latitude !== null && !Number.isFinite(latitude)) ||
    (longitude !== null && !Number.isFinite(longitude)) ||
    (radius !== null && !Number.isInteger(radius))
  ) {
    return { error: "Enter latitude, longitude, and a radius together." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("save_attendance_settings", {
    p_allowed_cidrs: input.networks,
    p_latitude: latitude as number,
    p_longitude: longitude as number,
    p_radius_metres: radius as number,
  });
  return { error: failure(error) };
}
