import { describe, expect, it } from "vitest";

import type { FloorRoom, FloorTable } from "@/app/(staff)/floor-map";
import {
  combineDateAndTimeInZone,
  formatWaitDuration,
  groupRequestsByTable,
  groupReservationsByTime,
  splitIsoDateTimeInZone,
  suggestTablesForParty,
} from "@/lib/floor/reservations";

const rooms: FloorRoom[] = [
  {
    id: "floor-ac",
    name: "AC Hall",
    sortOrder: 1,
    serviceMode: "table" as const,
  },
  {
    id: "floor-patio",
    name: "Patio",
    sortOrder: 2,
    serviceMode: "table" as const,
  },
];

const tables: FloorTable[] = [
  {
    id: "t-2-ac",
    floorId: "floor-ac",
    name: "A1",
    seats: 2,
    active: true,
    status: "free",
    qrToken: "qr-a1",
    sortOrder: 1,
  },
  {
    id: "t-4-ac",
    floorId: "floor-ac",
    name: "A2",
    seats: 4,
    active: true,
    status: "free",
    qrToken: "qr-a2",
    sortOrder: 2,
  },
  {
    id: "t-6-ac",
    floorId: "floor-ac",
    name: "A3",
    seats: 6,
    active: true,
    status: "occupied",
    qrToken: "qr-a3",
    sortOrder: 3,
  },
  {
    id: "t-4-patio",
    floorId: "floor-patio",
    name: "P1",
    seats: 4,
    active: true,
    status: "free",
    qrToken: "qr-p1",
    sortOrder: 1,
  },
];

describe("tables hub reservation and request helpers", () => {
  it("suggests free tables prioritizing floor preference and tightest seat fit", () => {
    const picked = suggestTablesForParty(rooms, tables, {
      partySize: 4,
      floorId: "floor-ac",
    });
    expect(picked.map((item) => item.table.name)).toEqual(["A2", "A1", "P1"]);
    expect(picked[0]?.fitsParty).toBe(true);
    expect(picked[0]?.matchesFloor).toBe(true);
    expect(picked[1]?.fitsParty).toBe(false);
  });

  it("converts local restaurant date and time round-trip in Asia/Kolkata", () => {
    const iso = combineDateAndTimeInZone("2026-12-01", "19:30", "Asia/Kolkata");
    expect(iso).toBe("2026-12-01T14:00:00.000Z");
    expect(splitIsoDateTimeInZone(iso!, "Asia/Kolkata")).toEqual({
      date: "2026-12-01",
      time: "19:30",
    });
  });

  it("formats wait durations and groups requests oldest first by table", () => {
    const base = Date.UTC(2026, 11, 1, 12, 0, 0);
    expect(formatWaitDuration("2026-12-01T11:59:20.000Z", base)).toBe("40s");
    expect(formatWaitDuration("2026-12-01T11:55:00.000Z", base)).toBe("5m");
    expect(formatWaitDuration("2026-12-01T10:45:00.000Z", base)).toBe("1h 15m");

    const grouped = groupRequestsByTable([
      {
        id: "r2",
        entryType: "service_request",
        tableId: "t2",
        tableName: "H2",
        floorName: "Ground",
        kindLabel: "Bill requested",
        createdAt: "2026-12-01T11:58:00.000Z",
        acknowledgedAt: null,
      },
      {
        id: "r1",
        entryType: "service_request",
        tableId: "t1",
        tableName: "H1",
        floorName: "Ground",
        kindLabel: "Call staff",
        createdAt: "2026-12-01T11:54:00.000Z",
        acknowledgedAt: null,
      },
    ]);
    expect(grouped.map((g) => g.tableName)).toEqual(["H1", "H2"]);
  });

  it("groups today and upcoming reservations chronologically by time slot", () => {
    const nowMs = new Date("2026-12-01T10:00:00.000Z").getTime();
    const grouped = groupReservationsByTime(
      [
        {
          id: "2",
          tableId: "t-4-patio",
          tableName: "P1",
          floorId: "floor-patio",
          floorName: "Patio",
          guestName: "Later",
          phone: "9876543211",
          partySize: 4,
          reservedFor: "2026-12-02T14:30:00.000Z",
          graceMinutes: 15,
          status: "active",
        },
        {
          id: "1",
          tableId: "t-2-ac",
          tableName: "A1",
          floorId: "floor-ac",
          floorName: "AC Hall",
          guestName: "Soon",
          phone: "9876543210",
          partySize: 2,
          reservedFor: "2026-12-01T14:00:00.000Z",
          graceMinutes: 15,
          status: "active",
        },
      ],
      "Asia/Kolkata",
      nowMs,
    );
    expect(grouped).toHaveLength(2);
    expect(grouped[0]?.label).toContain("Today");
    expect(grouped[1]?.label).toContain("Tomorrow");
  });
});
