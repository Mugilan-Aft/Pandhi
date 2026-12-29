import type { FloorRoom, FloorTable } from "@/app/(staff)/floor-map";

export type ReservationListItem = {
  id: string;
  tableId: string;
  tableName: string;
  floorId: string | null;
  floorName: string | null;
  guestName: string;
  phone: string;
  partySize: number;
  reservedFor: string;
  graceMinutes: number;
  status: string;
};

export type TableRequestEntry = {
  id: string;
  entryType: "service_request" | "customer_order" | "unprinted_kot";
  tableId: string;
  tableName: string;
  floorName: string | null;
  kindLabel: string;
  createdAt: string;
  acknowledgedAt: string | null;
  /** Open bill for bill requests / KOT reprint. */
  billId?: string | null;
  billNo?: string | null;
  totalPaise?: number | null;
};

export type TableRequestGroup = {
  tableId: string;
  tableName: string;
  floorName: string | null;
  oldestCreatedAt: string;
  items: TableRequestEntry[];
};

export type TableSuggestion = {
  table: FloorTable;
  floorName: string;
  seats: number;
  matchesFloor: boolean;
  fitsParty: boolean;
};

/**
 * Returns free tables prioritized by preferred floor and tightest seat fit for
 * the party size, so hosts see the best matching tables first.
 */
export function suggestTablesForParty(
  rooms: readonly FloorRoom[],
  tables: readonly FloorTable[],
  {
    partySize,
    floorId,
    includeTableId,
  }: {
    partySize: number;
    floorId?: string | null;
    includeTableId?: string | null;
  },
): TableSuggestion[] {
  const floorMap = new Map(rooms.map((room) => [room.id, room.name]));
  const normalizedParty =
    Number.isFinite(partySize) && partySize > 0 ? Math.floor(partySize) : 1;
  const preferredFloor = floorId && floorId !== "any" ? floorId : null;

  const candidates = tables.filter(
    (table) =>
      table.active !== false &&
      (table.status === "free" || table.id === includeTableId),
  );

  return candidates
    .map((table) => {
      const seats = table.seats ?? 4;
      return {
        table,
        floorName: floorMap.get(table.floorId) ?? "Floor",
        seats,
        matchesFloor: !preferredFloor || table.floorId === preferredFloor,
        fitsParty: seats >= normalizedParty,
      };
    })
    .sort((left, right) => {
      if (left.matchesFloor !== right.matchesFloor) {
        return left.matchesFloor ? -1 : 1;
      }
      if (left.fitsParty !== right.fitsParty) {
        return left.fitsParty ? -1 : 1;
      }
      if (left.fitsParty && right.fitsParty && left.seats !== right.seats) {
        return left.seats - right.seats;
      }
      if (!left.fitsParty && !right.fitsParty && left.seats !== right.seats) {
        return right.seats - left.seats;
      }
      return (
        left.table.sortOrder - right.table.sortOrder ||
        left.table.name.localeCompare(right.table.name)
      );
    });
}

function partsInZone(date: Date, timeZone: string) {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
    hour12: false,
  }).formatToParts(date);

  const read = (type: Intl.DateTimeFormatPartTypes) =>
    parts.find((part) => part.type === type)?.value ?? "00";
  const hour = read("hour") === "24" ? "00" : read("hour");
  return {
    year: Number(read("year")),
    month: Number(read("month")),
    day: Number(read("day")),
    hour: Number(hour),
    minute: Number(read("minute")),
    dateKey: `${read("year")}-${read("month")}-${read("day")}`,
    timeKey: `${hour}:${read("minute")}`,
  };
}

export function defaultDateAndTime(timeZone: string, nowMs = Date.now()) {
  const target = new Date(nowMs + 30 * 60_000);
  const roundedMinutes = Math.ceil(target.getMinutes() / 15) * 15;
  target.setMinutes(roundedMinutes, 0, 0);
  const parts = partsInZone(target, timeZone);
  return { date: parts.dateKey, time: parts.timeKey };
}

export function splitIsoDateTimeInZone(isoString: string, timeZone: string) {
  const parsed = new Date(isoString);
  if (Number.isNaN(parsed.getTime())) {
    return defaultDateAndTime(timeZone);
  }
  const parts = partsInZone(parsed, timeZone);
  return { date: parts.dateKey, time: parts.timeKey };
}

/**
 * Converts a YYYY-MM-DD date and HH:MM 24-hour time interpreted in the
 * restaurant's timezone into an ISO UTC timestamp.
 */
export function combineDateAndTimeInZone(
  dateStr: string,
  timeStr: string,
  timeZone: string,
): string | null {
  const dateMatch = /^(\d{4})-(\d{2})-(\d{2})$/.exec(dateStr.trim());
  const timeMatch = /^([01]?\d|2[0-3]):([0-5]\d)$/.exec(timeStr.trim());
  if (!dateMatch || !timeMatch) {
    return null;
  }

  const year = Number(dateMatch[1]);
  const month = Number(dateMatch[2]);
  const day = Number(dateMatch[3]);
  const hour = Number(timeMatch[1]);
  const minute = Number(timeMatch[2]);

  // Verify calendar validity (reject Feb 30, etc.).
  const utcProbe = new Date(Date.UTC(year, month - 1, day, hour, minute, 0));
  if (
    utcProbe.getUTCFullYear() !== year ||
    utcProbe.getUTCMonth() + 1 !== month ||
    utcProbe.getUTCDate() !== day
  ) {
    return null;
  }

  // Resolve the target zone offset iteratively for the chosen wall-clock date/time.
  let guessMs = utcProbe.getTime();
  for (let i = 0; i < 2; i += 1) {
    const seen = partsInZone(new Date(guessMs), timeZone);
    const seenUtcMs = Date.UTC(
      seen.year,
      seen.month - 1,
      seen.day,
      seen.hour,
      seen.minute,
      0,
    );
    const diff = utcProbe.getTime() - seenUtcMs;
    if (diff === 0) {
      break;
    }
    guessMs += diff;
  }
  return new Date(guessMs).toISOString();
}

export function formatWaitDuration(
  createdAtIso: string,
  nowMs = Date.now(),
): string {
  const createdMs = new Date(createdAtIso).getTime();
  if (Number.isNaN(createdMs)) {
    return "Just now";
  }
  const elapsedSec = Math.max(0, Math.floor((nowMs - createdMs) / 1000));
  if (elapsedSec < 60) {
    return `${elapsedSec}s`;
  }
  const totalMin = Math.floor(elapsedSec / 60);
  if (totalMin < 60) {
    return `${totalMin}m`;
  }
  const hours = Math.floor(totalMin / 60);
  const mins = totalMin % 60;
  return mins > 0 ? `${hours}h ${mins}m` : `${hours}h`;
}

export function isTodayOrUpcomingInZone(
  isoString: string,
  timeZone: string,
  nowMs = Date.now(),
): boolean {
  const parsed = new Date(isoString);
  if (Number.isNaN(parsed.getTime())) {
    return false;
  }
  const todayKey = partsInZone(new Date(nowMs), timeZone).dateKey;
  const itemKey = partsInZone(parsed, timeZone).dateKey;
  return itemKey >= todayKey;
}

export type ReservationTimeGroup = {
  key: string;
  label: string;
  items: ReservationListItem[];
};

export function groupReservationsByTime(
  reservations: readonly ReservationListItem[],
  timeZone: string,
  nowMs = Date.now(),
): ReservationTimeGroup[] {
  const todayKey = partsInZone(new Date(nowMs), timeZone).dateKey;
  const tomorrowKey = partsInZone(
    new Date(nowMs + 24 * 60 * 60_000),
    timeZone,
  ).dateKey;

  const dayFormatter = new Intl.DateTimeFormat("en-IN", {
    timeZone,
    weekday: "short",
    month: "short",
    day: "numeric",
  });
  const timeFormatter = new Intl.DateTimeFormat("en-IN", {
    timeZone,
    hour: "numeric",
    minute: "2-digit",
    hour12: true,
  });

  const sorted = reservations
    .slice()
    .sort(
      (left, right) =>
        new Date(left.reservedFor).getTime() -
        new Date(right.reservedFor).getTime(),
    );

  const groups: ReservationTimeGroup[] = [];
  const byKey = new Map<string, ReservationTimeGroup>();

  for (const item of sorted) {
    const dt = new Date(item.reservedFor);
    if (Number.isNaN(dt.getTime())) {
      continue;
    }
    const parts = partsInZone(dt, timeZone);
    const key = `${parts.dateKey}T${parts.timeKey}`;
    let group = byKey.get(key);
    if (!group) {
      const dayLabel =
        parts.dateKey === todayKey
          ? "Today"
          : parts.dateKey === tomorrowKey
            ? "Tomorrow"
            : dayFormatter.format(dt);
      group = {
        key,
        label: `${dayLabel} · ${timeFormatter.format(dt)}`,
        items: [],
      };
      byKey.set(key, group);
      groups.push(group);
    }
    group.items.push(item);
  }
  return groups;
}

export function groupRequestsByTable(
  entries: readonly TableRequestEntry[],
): TableRequestGroup[] {
  const sorted = entries
    .slice()
    .sort(
      (left, right) =>
        new Date(left.createdAt).getTime() -
        new Date(right.createdAt).getTime(),
    );

  const byTable = new Map<string, TableRequestGroup>();
  const groups: TableRequestGroup[] = [];

  for (const entry of sorted) {
    let group = byTable.get(entry.tableId);
    if (!group) {
      group = {
        tableId: entry.tableId,
        tableName: entry.tableName,
        floorName: entry.floorName,
        oldestCreatedAt: entry.createdAt,
        items: [],
      };
      byTable.set(entry.tableId, group);
      groups.push(group);
    }
    group.items.push(entry);
  }
  return groups;
}
