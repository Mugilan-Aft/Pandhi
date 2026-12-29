import { parseRupees } from "@/lib/forms/units";
import { browserStorageBase } from "@/lib/storage/public-proxy";
import { parsePercent } from "@/lib/forms/units";

/** Adjust an integer paise price by a signed percentage string such as "10" or "-10". */
export function changedPrice(paise: number, percent: string): number | null {
  const trimmed = percent.trim();
  const negative = trimmed.startsWith("-");
  const parsed = parsePercent(negative ? trimmed.slice(1) : trimmed);
  if (parsed === null) {
    return null;
  }
  const factor = negative ? 10000 - parsed : 10000 + parsed;
  if (factor < 0) {
    return null;
  }
  return Math.round((paise * factor) / 10000);
}

/** Pick the most frequent station used in a category, falling back to the first station. */
export function defaultStationForCategory(
  categoryId: string | null,
  items: { categoryId: string | null; stationId: string }[],
  stations: { id: string }[],
): string | null {
  if (!categoryId) {
    return stations[0]?.id ?? null;
  }
  const counts = new Map<string, number>();
  for (const item of items) {
    if (item.categoryId === categoryId && item.stationId) {
      counts.set(item.stationId, (counts.get(item.stationId) ?? 0) + 1);
    }
  }
  const ranked = [...counts.entries()].sort(
    (left, right) => right[1] - left[1],
  );
  return ranked[0]?.[0] ?? stations[0]?.id ?? null;
}

/** Build the public URL of a menu photo in the public_read `menu` bucket. */
export function menuImageUrl(
  path: string | null,
  storageUrl = browserStorageBase(
    process.env.NEXT_PUBLIC_SUPABASE_URL
      ? `${process.env.NEXT_PUBLIC_SUPABASE_URL.replace(/\/$/, "")}/storage/v1/object/public`
      : undefined,
  ),
): string | undefined {
  if (!path) {
    return undefined;
  }
  const base = storageUrl?.replace(/\/$/, "");
  if (!base) {
    return undefined;
  }
  const encoded = path
    .split("/")
    .map((part) => encodeURIComponent(part))
    .join("/");
  return `${base}/menu/${encoded}`;
}

/**
 * The room prices typed in the dish form. Empty means the room has no price
 * of its own. Only parsed here; Postgres applies them.
 */
export function readRoomPrices(
  rooms: readonly { id: string; name: string }[],
  typed: Record<string, string>,
): {
  prices: { floorId: string; pricePaise: number | null }[];
  error: string | null;
} {
  const prices: { floorId: string; pricePaise: number | null }[] = [];
  for (const room of rooms) {
    const text = (typed[room.id] ?? "").trim();
    const pricePaise = text ? parseRupees(text) : null;
    if (text && pricePaise === null) {
      return {
        prices: [],
        error: `Enter a price for ${room.name}, such as 150.00.`,
      };
    }
    prices.push({ floorId: room.id, pricePaise });
  }
  return { prices, error: null };
}

/**
 * What guests pay in each room now, for the dish form. A general dine-in
 * price from an older version has no field of its own: it is the price of
 * every room without one, so it starts there. Saving keeps what guests pay.
 */
export function roomPricesToStart(
  rooms: readonly { id: string }[],
  own: Record<string, number>,
  generalDineInPaise: number | null,
): Record<string, number> {
  return Object.fromEntries(
    rooms.flatMap((room) => {
      const paise = own[room.id] ?? generalDineInPaise;
      return paise === null || paise === undefined ? [] : [[room.id, paise]];
    }),
  );
}
