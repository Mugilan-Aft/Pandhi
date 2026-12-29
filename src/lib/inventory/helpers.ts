import type { InventorySnapshot } from "@/lib/inventory/schema";

export type InventoryItemRow = InventorySnapshot["items"][number];
export type WastageReason =
  InventorySnapshot["wastageByReason"][number]["reason"];

export function splitLowStock(items: readonly InventoryItemRow[]) {
  return {
    lowStock: items.filter((item) => item.low),
    allItems: [...items],
  };
}

export function formatHumanStock(
  qtyText: string,
  baseUnit: string,
  purchaseUnit?: string,
  conversionFactor?: string,
): string {
  const qty = Number(qtyText);
  const factor = Number(conversionFactor ?? "1");
  if (
    purchaseUnit &&
    purchaseUnit !== baseUnit &&
    Number.isFinite(qty) &&
    Number.isFinite(factor) &&
    factor > 1 &&
    Math.abs(qty) >= factor
  ) {
    const converted = Number((qty / factor).toFixed(2));
    return `${converted} ${purchaseUnit} (${qtyText} ${baseUnit})`;
  }
  return `${qtyText} ${baseUnit}`;
}

export function computeCountVariance(
  countedText: string,
  expectedText: string,
): { diff: number; label: string } | null {
  const trimmed = countedText.trim();
  if (!/^\d+(\.\d{1,6})?$/.test(trimmed)) {
    return null;
  }
  const counted = Number(trimmed);
  const expected = Number(expectedText);
  if (!Number.isFinite(counted) || !Number.isFinite(expected)) {
    return null;
  }
  const diff = Number((counted - expected).toFixed(4));
  const prefix = diff > 0 ? "+" : "";
  return { diff, label: `${prefix}${diff}` };
}

export function pickDefaultWastageReason(
  snapshot: InventorySnapshot,
): WastageReason {
  if (snapshot.defaultWastageReason) {
    return snapshot.defaultWastageReason;
  }
  if (snapshot.wastageByReason.length === 0) {
    return "spoilage";
  }
  return snapshot.wastageByReason
    .slice()
    .sort((a, b) => Number(b.qty) - Number(a.qty))[0]!.reason;
}
