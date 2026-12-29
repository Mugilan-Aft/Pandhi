import { describe, expect, it } from "vitest";

import {
  attendanceDeskSchema,
  attendanceMonthSchema,
  summarizeAttendanceToday,
} from "@/lib/attendance/schema";

const userId = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3";
const entryId = "11111111-1111-4111-8111-11111111e701";

describe("attendance validation schemas", () => {
  it("validates attendance desk entries and monthly summaries", () => {
    expect(
      attendanceDeskSchema.safeParse({
        ipRequired: true,
        locationRequired: false,
        canCorrect: true,
        entries: [
          {
            id: entryId,
            userId,
            role: "cashier",
            method: "pin",
            clockInAt: "2026-11-25T04:00:00Z",
            clockOutAt: null,
            businessDate: "2026-11-25",
          },
        ],
      }).success,
    ).toBe(true);

    expect(
      attendanceMonthSchema.safeParse({
        year: 2026,
        month: 11,
        people: [
          {
            userId,
            role: "cashier",
            punches: 22,
            minutes: 10560,
            recordedBy: [{ name: "Manager", count: 2 }],
          },
        ],
      }).success,
    ).toBe(true);
  });

  it("rejects unknown punch methods and unexpected fields", () => {
    expect(
      attendanceDeskSchema.safeParse({
        ipRequired: false,
        locationRequired: false,
        canCorrect: false,
        entries: [
          {
            id: entryId,
            userId,
            role: "cashier",
            method: "biometric",
            clockInAt: "2026-11-25T04:00:00Z",
            clockOutAt: null,
            businessDate: "2026-11-25",
          },
        ],
      }).success,
    ).toBe(false);
  });

  it("summarizes present, not in, late, and still clocked in staff for today", () => {
    const desk = attendanceDeskSchema.parse({
      today: "2026-11-28",
      ipRequired: false,
      locationRequired: true,
      canCorrect: true,
      settings: {
        networks: "",
        latitude: 12.9716,
        longitude: 77.5946,
        radiusMetres: 150,
        shiftStartMinute: 570,
      },
      staff: [
        {
          userId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1",
          displayName: "Priya",
          role: "cashier",
          status: "clocked_in",
          todayInAt: "2026-11-28T04:15:00Z",
          todayOutAt: null,
          isLate: true,
        },
        {
          userId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2",
          displayName: "Arjun",
          role: "captain",
          status: "clocked_out",
          todayInAt: "2026-11-28T03:30:00Z",
          todayOutAt: "2026-11-28T11:30:00Z",
          isLate: false,
        },
        {
          userId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3",
          displayName: "Meera",
          role: "kitchen",
          status: "not_in",
          todayInAt: null,
          todayOutAt: null,
          isLate: false,
        },
      ],
      entries: [],
    });

    const summary = summarizeAttendanceToday(desk.staff);
    expect(summary.present.map((p) => p.displayName)).toEqual([
      "Priya",
      "Arjun",
    ]);
    expect(summary.notIn.map((p) => p.displayName)).toEqual(["Meera"]);
    expect(summary.late.map((p) => p.displayName)).toEqual(["Priya"]);
    expect(summary.clockedIn.map((p) => p.displayName)).toEqual(["Priya"]);
  });
});

it("reads a null late flag (nobody clocked in yet) as not late", () => {
  const desk = attendanceDeskSchema.parse({
    ipRequired: false,
    locationRequired: false,
    canCorrect: true,
    staff: [
      {
        userId,
        displayName: "Meera",
        role: "kitchen",
        status: "not_in",
        todayInAt: null,
        todayOutAt: null,
        isLate: null,
      },
    ],
    entries: [],
  });
  expect(desk.staff[0]?.isLate).toBe(false);
  expect(summarizeAttendanceToday(desk.staff).late).toEqual([]);
});
