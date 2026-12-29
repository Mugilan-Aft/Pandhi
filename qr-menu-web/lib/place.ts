export type Area = "AC" | "Non-AC";

/** floors.service_mode: 'table' is an AC room, 'counter' a Non-AC room. */
export function areaOf(serviceMode: string | null): Area {
  return serviceMode === "counter" ? "Non-AC" : "AC";
}

/** "Table NA-4 · Non-AC Hall", so the guest sees whose prices these are. */
export function tablePlace(menu: {
  tableName: string;
  floorName: string | null;
  area: Area;
}): string {
  const room = menu.floorName?.trim() ?? "";
  const said = /\bnon[\s-]?ac\b/i.test(room)
    ? "Non-AC"
    : /\bac\b/i.test(room)
      ? "AC"
      : null;
  const place = !room
    ? menu.area
    : said === menu.area
      ? room
      : `${room} (${menu.area})`;
  return `Table ${menu.tableName} · ${place}`;
}

/** The table in /menu/<name>: Next.js hands it over as "NON%20AC1". */
export function tableNameFromPath(segment: string): string {
  try {
    return decodeURIComponent(segment);
  } catch {
    return segment;
  }
}
