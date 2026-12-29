import { z } from "zod";

export const serviceModes = ["table", "counter"] as const;
export type ServiceMode = (typeof serviceModes)[number];

export const serviceModeLabel: Record<ServiceMode, string> = {
  table: "AC",
  counter: "Non-AC",
};

/** The type a room has in the database; anything unknown is an AC room. */
export function readServiceMode(value: unknown): ServiceMode {
  return value === "counter" ? "counter" : "table";
}

/** A floors row as the staff screens use it. */
export function toFloorRoom(floor: {
  id: string;
  name: string;
  sort_order: number;
  service_mode: string;
}) {
  return {
    id: floor.id,
    name: floor.name,
    sortOrder: floor.sort_order,
    serviceMode: readServiceMode(floor.service_mode),
  };
}

/** The room's name with its type, unless the name already says it. */
export function roomTitle(room: {
  name: string;
  serviceMode: ServiceMode;
}): string {
  const said = /\bnon[\s-]?ac\b/i.test(room.name)
    ? "counter"
    : /\bac\b/i.test(room.name)
      ? "table"
      : null;
  return said === room.serviceMode
    ? room.name
    : `${room.name} (${serviceModeLabel[room.serviceMode]})`;
}

/** How tables of this type are usually named: AC-1, NA-1. */
export function suggestedPrefix(mode: ServiceMode): string {
  return mode === "counter" ? "NA-" : "AC-";
}

export const floorSaveSchema = z.object({
  id: z.uuid().nullable().optional(),
  name: z
    .string()
    .trim()
    .min(1, "Enter a floor name.")
    .max(60, "Floor name is too long."),
  /** "table" = AC room; "counter" = Non-AC room. Both can have tables. */
  /** Omitted on rename: the server keeps the room's current type. */
  serviceMode: z.enum(serviceModes).optional(),
});

export const floorReorderSchema = z.object({
  floorIds: z.array(z.uuid()).min(1, "Choose floors to reorder."),
});

export const tableSaveSchema = z.object({
  id: z.uuid().nullable().optional(),
  floorId: z.uuid("Choose a floor."),
  name: z
    .string()
    .trim()
    .min(1, "Enter a table name.")
    .max(60, "Table name is too long."),
  seats: z.coerce
    .number()
    .int("Seats must be a whole number.")
    .min(1, "At least 1 seat.")
    .max(99, "At most 99 seats."),
});

export const bulkTablesSchema = z.object({
  floorId: z.uuid("Choose a floor."),
  prefix: z
    .string()
    .trim()
    .min(1, "Enter a table prefix.")
    .max(20, "Prefix is too long."),
  count: z.coerce
    .number()
    .int("Count must be a whole number.")
    .min(1, "Add at least 1 table.")
    .max(100, "Create at most 100 tables at a time."),
  startNumber: z.coerce
    .number()
    .int("Starting number must be a whole number.")
    .min(0, "Starting number must be 0 or more.")
    .max(9999, "Starting number is too large."),
  seats: z.coerce
    .number()
    .int("Seats must be a whole number.")
    .min(1, "At least 1 seat.")
    .max(99, "At most 99 seats."),
});

export function bulkTableNamesPreview(
  prefix: string,
  count: number,
  startNumber: number,
): string {
  const cleaned = prefix.trim();
  if (!cleaned || !Number.isInteger(count) || count < 1) {
    return "";
  }
  const safeStart =
    Number.isInteger(startNumber) && startNumber >= 0 ? startNumber : 1;
  const first = `${cleaned}${safeStart}`;
  if (count === 1) {
    return first;
  }
  const last = `${cleaned}${safeStart + count - 1}`;
  return `${first} to ${last} (${count} tables)`;
}

export type FloorGroupableRoom = {
  id: string;
  name: string;
  sortOrder?: number;
  serviceMode?: ServiceMode;
};

/** AC rooms first, then Non-AC, each in the owner's order. */
export function compareRooms(
  a: FloorGroupableRoom,
  b: FloorGroupableRoom,
): number {
  const rank = (room: FloorGroupableRoom) =>
    room.serviceMode === "counter" ? 1 : 0;
  return (
    rank(a) - rank(b) ||
    (a.sortOrder ?? 0) - (b.sortOrder ?? 0) ||
    a.name.localeCompare(b.name)
  );
}

export type FloorGroupableTable = {
  id: string;
  floorId: string;
  name: string;
  sortOrder: number;
  active?: boolean;
};

export function groupTablesByFloor<
  R extends FloorGroupableRoom,
  T extends FloorGroupableTable,
>(rooms: readonly R[], tables: readonly T[]): { room: R; tables: T[] }[] {
  const sortedRooms = rooms.slice().sort(compareRooms);
  const byFloor = new Map<string, T[]>();
  for (const table of tables) {
    if (table.active === false) {
      continue;
    }
    const list = byFloor.get(table.floorId) ?? [];
    list.push(table);
    byFloor.set(table.floorId, list);
  }
  return sortedRooms
    .map((room) => ({
      room,
      tables: (byFloor.get(room.id) ?? [])
        .slice()
        .sort(
          (a, b) => a.sortOrder - b.sortOrder || a.name.localeCompare(b.name),
        ),
    }))
    .filter((entry) => entry.tables.length > 0);
}

export type SelectorSection<T extends FloorGroupableTable> = {
  type: "section";
  title: string;
  options: { value: string; label: string }[];
  tables?: T[];
};

export function buildGroupedTableOptions<
  R extends FloorGroupableRoom,
  T extends FloorGroupableTable,
>(
  rooms: readonly R[],
  tables: readonly T[],
  formatLabel: (
    table: T,
    room: R,
  ) => string | { label: string; disabled?: boolean; description?: string },
): {
  type: "section";
  title: string;
  options: {
    value: string;
    label: string;
    disabled?: boolean;
    description?: string;
  }[];
}[] {
  return groupTablesByFloor(rooms, tables).map(
    ({ room, tables: roomTables }) => ({
      type: "section" as const,
      title: room.name,
      options: roomTables.map((table) => {
        const formatted = formatLabel(table, room);
        if (typeof formatted === "string") {
          return {
            value: table.id,
            label: formatted,
          };
        }
        return {
          value: table.id,
          label: formatted.label,
          ...(formatted.disabled !== undefined
            ? { disabled: formatted.disabled }
            : {}),
          ...(formatted.description !== undefined
            ? { description: formatted.description }
            : {}),
        };
      }),
    }),
  );
}
