/**
 * Catalog behaviour for the POS, kept pure so it is tested without a
 * browser: filtering, moving through the card grid with the arrow keys,
 * adding a card to the order, and the per-item quantity badges.
 * No money is handled here.
 */

/** Cards to show: the category, or every category while searching. */
export function filterCatalog<
  T extends { name: string; categoryId: string | null },
>(items: readonly T[], search: string, categoryId: string): T[] {
  const query = search.trim().toLowerCase();
  return items.filter((item) => {
    const inCategory =
      query.length > 0 || categoryId === "" || item.categoryId === categoryId;
    const matches =
      query.length === 0 || item.name.toLowerCase().includes(query);
    return inCategory && matches;
  });
}

/**
 * The card an arrow key moves to in a grid of `count` cards laid out in
 * `columns`. Left/Right move one card, Up/Down one row (landing on the last
 * card of a shorter last row), Home/End go to the first and last card.
 * Movement stops at the edges. Null for other keys or an empty grid.
 */
export function moveInGrid(
  count: number,
  columns: number,
  current: number,
  key: string,
): number | null {
  if (count <= 0) {
    return null;
  }
  const last = count - 1;
  const cols = Math.max(1, columns);
  if (current < 0 || current > last) {
    return [
      "ArrowRight",
      "ArrowLeft",
      "ArrowDown",
      "ArrowUp",
      "Home",
      "End",
    ].includes(key)
      ? key === "End"
        ? last
        : 0
      : null;
  }
  switch (key) {
    case "ArrowRight":
      return Math.min(last, current + 1);
    case "ArrowLeft":
      return Math.max(0, current - 1);
    case "ArrowDown":
      return current + cols > last
        ? Math.floor(current / cols) === Math.floor(last / cols)
          ? current
          : last
        : current + cols;
    case "ArrowUp":
      return current - cols < 0 ? current : current - cols;
    case "Home":
      return 0;
    case "End":
      return last;
    default:
      return null;
  }
}

type LineKey = {
  variantId: string;
  addonIds: readonly string[];
  note: string;
  qty: number;
};

/**
 * Adds a line to the order. The same plain item (no add-ons, no note)
 * adds one to its existing line instead of starting a second line.
 */
export function addOrIncrement<T extends LineKey>(
  lines: readonly T[],
  line: T,
): T[] {
  const plain = line.addonIds.length === 0 && line.note.trim() === "";
  const index = plain
    ? lines.findIndex(
        (current) =>
          current.variantId === line.variantId &&
          current.addonIds.length === 0 &&
          current.note.trim() === "",
      )
    : -1;
  if (index < 0) {
    return [...lines, line];
  }
  return lines.map((current, position) =>
    position === index ? { ...current, qty: current.qty + line.qty } : current,
  );
}

/** Quantity of each menu item in the order, for the card badges. */
export function quantitiesByItem(
  lines: readonly { variantId: string; qty: number }[],
  itemByVariant: ReadonlyMap<string, string>,
): Map<string, number> {
  const totals = new Map<string, number>();
  for (const line of lines) {
    const itemId = itemByVariant.get(line.variantId);
    if (itemId) {
      totals.set(itemId, (totals.get(itemId) ?? 0) + line.qty);
    }
  }
  return totals;
}
