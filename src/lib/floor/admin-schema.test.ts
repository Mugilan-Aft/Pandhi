import { describe, expect, it } from "vitest";

import {
  buildGroupedTableOptions,
  bulkTableNamesPreview,
  bulkTablesSchema,
  floorSaveSchema,
  groupTablesByFloor,
  roomTitle,
  suggestedPrefix,
  tableSaveSchema,
} from "@/lib/floor/admin-schema";

describe("floor admin schema", () => {
  it("validates floor names and table seats bounds", () => {
    expect(floorSaveSchema.safeParse({ name: "AC Hall" }).success).toBe(true);
    expect(floorSaveSchema.safeParse({ name: "   " }).success).toBe(false);
    expect(
      floorSaveSchema.parse({ name: "Non-AC Hall", serviceMode: "counter" })
        .serviceMode,
    ).toBe("counter");
    expect(
      floorSaveSchema.parse({ name: "AC Hall" }).serviceMode,
    ).toBeUndefined();
    expect(
      floorSaveSchema.safeParse({ name: "Patio", serviceMode: "garden" })
        .success,
    ).toBe(false);

    expect(
      tableSaveSchema.safeParse({
        floorId: "11111111-1111-4111-8111-11111111f001",
        name: "AC-1",
        seats: "4",
      }).success,
    ).toBe(true);
    expect(
      tableSaveSchema.safeParse({
        floorId: "11111111-1111-4111-8111-11111111f001",
        name: "AC-1",
        seats: 0,
      }).success,
    ).toBe(false);
  });

  it("validates bulk creation and formats name preview", () => {
    expect(bulkTableNamesPreview("AC-", 10, 1)).toBe(
      "AC-1 to AC-10 (10 tables)",
    );
    expect(bulkTableNamesPreview("T", 1, 5)).toBe("T5");

    expect(
      bulkTablesSchema.safeParse({
        floorId: "11111111-1111-4111-8111-11111111f001",
        prefix: "AC-",
        count: 10,
        startNumber: 1,
        seats: 4,
      }).success,
    ).toBe(true);
  });

  it("names a room with its type, without saying it twice", () => {
    expect(roomTitle({ name: "Main", serviceMode: "table" })).toBe("Main (AC)");
    expect(roomTitle({ name: "Main", serviceMode: "counter" })).toBe(
      "Main (Non-AC)",
    );
    expect(roomTitle({ name: "AC Hall", serviceMode: "table" })).toBe(
      "AC Hall",
    );
    expect(roomTitle({ name: "Non-AC Hall", serviceMode: "counter" })).toBe(
      "Non-AC Hall",
    );
    expect(roomTitle({ name: "non ac", serviceMode: "counter" })).toBe(
      "non ac",
    );
    // A name that says the opposite needs the type most of all.
    expect(roomTitle({ name: "Non-AC Hall", serviceMode: "table" })).toBe(
      "Non-AC Hall (AC)",
    );
    expect(roomTitle({ name: "Vacation room", serviceMode: "table" })).toBe(
      "Vacation room (AC)",
    );
  });

  it("suggests a table prefix for each type", () => {
    expect(suggestedPrefix("table")).toBe("AC-");
    expect(suggestedPrefix("counter")).toBe("NA-");
  });

  it("lists AC rooms first, then Non-AC, each in the owner's order", () => {
    const rooms = [
      { id: "n", name: "Yard", sortOrder: 1, serviceMode: "counter" as const },
      { id: "b", name: "Second", sortOrder: 3, serviceMode: "table" as const },
      { id: "a", name: "First", sortOrder: 2, serviceMode: "table" as const },
    ];
    const tables = rooms.map((room) => ({
      id: `t-${room.id}`,
      floorId: room.id,
      name: room.id,
      sortOrder: 1,
    }));
    expect(groupTablesByFloor(rooms, tables).map((g) => g.room.id)).toEqual([
      "a",
      "b",
      "n",
    ]);
  });

  it("groups active tables by floor order and filters out inactive tables", () => {
    const rooms = [
      { id: "f-2", name: "Non-AC Hall", sortOrder: 2 },
      { id: "f-1", name: "AC Hall", sortOrder: 1 },
    ];
    const tables = [
      { id: "t-2", floorId: "f-2", name: "N1", sortOrder: 1, active: true },
      { id: "t-1", floorId: "f-1", name: "AC-1", sortOrder: 1, active: true },
      {
        id: "t-off",
        floorId: "f-1",
        name: "AC-OLD",
        sortOrder: 2,
        active: false,
      },
    ];
    const grouped = groupTablesByFloor(rooms, tables);
    expect(grouped.map((g) => g.room.name)).toEqual(["AC Hall", "Non-AC Hall"]);
    expect(grouped[0]?.tables.map((t) => t.name)).toEqual(["AC-1"]);

    const options = buildGroupedTableOptions(
      rooms,
      tables,
      (table, room) => `${table.name} (${room.name})`,
    );
    expect(options).toEqual([
      {
        type: "section",
        title: "AC Hall",
        options: [{ value: "t-1", label: "AC-1 (AC Hall)" }],
      },
      {
        type: "section",
        title: "Non-AC Hall",
        options: [{ value: "t-2", label: "N1 (Non-AC Hall)" }],
      },
    ]);

    const selectable = buildGroupedTableOptions(rooms, tables, (table) => ({
      label: table.name,
      disabled: table.id === "t-1",
    }));
    expect(selectable[0]?.options[0]).toEqual({
      value: "t-1",
      label: "AC-1",
      disabled: true,
    });
  });
});
