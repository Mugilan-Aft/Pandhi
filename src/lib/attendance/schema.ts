import { z } from "zod";

export const attendanceEntrySchema = z
  .object({
    id: z.uuid(),
    userId: z.uuid(),
    displayName: z.string().default(""),
    role: z.string(),
    method: z.enum(["pin", "tap"]),
    clockInAt: z.string(),
    clockOutAt: z.string().nullable(),
    businessDate: z.string(),
  })
  .strict();

export const attendanceStaffCardSchema = z
  .object({
    userId: z.uuid(),
    displayName: z.string(),
    role: z.string(),
    status: z.enum(["clocked_in", "clocked_out", "not_in"]),
    todayInAt: z.string().nullable(),
    todayOutAt: z.string().nullable(),
    // Null before the first clock-in of the day: not late.
    isLate: z
      .boolean()
      .nullable()
      .transform((value) => value === true),
  })
  .strict();

export type AttendanceStaffCard = z.infer<typeof attendanceStaffCardSchema>;

export const attendanceSettingsSchema = z
  .object({
    networks: z.string(),
    latitude: z.number().nullable(),
    longitude: z.number().nullable(),
    radiusMetres: z.number().int().nullable(),
    shiftStartMinute: z.number().int().default(570),
  })
  .strict();

export const attendanceDeskSchema = z
  .object({
    today: z.string().default(""),
    ipRequired: z.boolean(),
    locationRequired: z.boolean(),
    canCorrect: z.boolean(),
    settings: attendanceSettingsSchema.optional(),
    staff: z.array(attendanceStaffCardSchema).default([]),
    entries: z.array(attendanceEntrySchema),
  })
  .strict();

export type AttendanceDesk = z.infer<typeof attendanceDeskSchema>;

export const attendanceMonthSchema = z
  .object({
    year: z.number().int(),
    month: z.number().int(),
    people: z.array(
      z
        .object({
          userId: z.uuid(),
          displayName: z.string().default(""),
          role: z.string(),
          punches: z.number().int(),
          minutes: z.number().int(),
          /** Other people on whose sign-in this person was clocked in or out. */
          recordedBy: z.array(
            z.object({ name: z.string(), count: z.number().int() }).strict(),
          ),
        })
        .strict(),
    ),
  })
  .strict();

export type AttendanceMonth = z.infer<typeof attendanceMonthSchema>;

export function summarizeAttendanceToday(
  staff: readonly AttendanceStaffCard[],
) {
  return {
    present: staff.filter((person) => person.status !== "not_in"),
    notIn: staff.filter((person) => person.status === "not_in"),
    late: staff.filter((person) => person.isLate),
    clockedIn: staff.filter((person) => person.status === "clocked_in"),
  };
}
