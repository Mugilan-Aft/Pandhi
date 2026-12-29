import { describe, expect, it } from "vitest";

import {
  computeCountVariance,
  formatHumanStock,
  pickDefaultWastageReason,
  splitLowStock,
} from "@/lib/inventory/helpers";
import {
  readCatalogMargins,
  readInventorySnapshot,
} from "@/lib/inventory/schema";

const snapshot = {
  items: [
    {
      id: "11111111-1111-4111-8111-11111111f301",
      name: "House milk",
      itemType: "raw",
      baseUnit: "ml",
      purchaseUnit: "litre",
      conversionFactor: "1000",
      onHand: "999",
      minLevel: "0",
      avgCostPaise: 8000,
      low: false,
    },
  ],
  counts: [
    {
      id: "11111111-1111-4111-8111-11111111f351",
      itemName: "House milk",
      baseUnit: "ml",
      systemQty: "999",
      countedQty: "999",
      varianceQty: "0",
      note: "Opening count",
    },
  ],
  wastageByReason: [{ reason: "spoilage", qty: "1", costPaise: 8 }],
  pending: [
    {
      id: "11111111-1111-4111-8111-11111111f371",
      itemName: "House milk",
      baseUnit: "ml",
      qty: "2",
      reason: "expired",
      costPaise: 16,
      note: "Opening request",
      hasPhoto: false,
    },
  ],
};

describe("inventory snapshot", () => {
  it("keeps server quantities and paise as they arrived", () => {
    const read = readInventorySnapshot(snapshot);
    expect(read?.items[0]?.onHand).toBe("999");
    expect(read?.items[0]?.avgCostPaise).toBe(8000);
    expect(read?.wastageByReason[0]?.costPaise).toBe(8);
  });

  it("rejects a client-supplied price on a stock row", () => {
    expect(
      readInventorySnapshot({
        ...snapshot,
        items: [{ ...snapshot.items[0], pricePaise: 100 }],
      }),
    ).toBeNull();
  });
});

describe("catalog margins", () => {
  it("passes through a null recipe cost", () => {
    const read = readCatalogMargins([
      {
        variant_id: "11111111-1111-4111-8111-11111111aa13",
        item_id: "11111111-1111-4111-8111-11111111aa12",
        price_paise: 5000,
        cost_paise: null,
        margin_paise: null,
      },
    ]);
    expect(read?.[0]?.cost_paise).toBeNull();
    expect(read?.[0]?.margin_paise).toBeNull();
  });
});

describe("inventory helpers", () => {
  it("separates low-stock items for landing first and formats human units", () => {
    const parsed = readInventorySnapshot({
      ...snapshot,
      defaultWastageReason: "expired",
      items: [
        snapshot.items[0]!,
        {
          ...snapshot.items[0]!,
          id: "11111111-1111-4111-8111-11111111f302",
          name: "Coffee beans",
          baseUnit: "g",
          purchaseUnit: "kg",
          conversionFactor: "1000",
          onHand: "2500",
          minLevel: "3000",
          low: true,
        },
      ],
    });
    expect(parsed).not.toBeNull();
    const { lowStock, allItems } = splitLowStock(parsed!.items);
    expect(lowStock.map((i) => i.name)).toEqual(["Coffee beans"]);
    expect(allItems).toHaveLength(2);
    expect(formatHumanStock("2500", "g", "kg", "1000")).toBe("2.5 kg (2500 g)");
    expect(formatHumanStock("500", "ml", "litre", "1000")).toBe("500 ml");
    expect(pickDefaultWastageReason(parsed!)).toBe("expired");
  });

  it("computes sheet variance accurately across valid and invalid inputs", () => {
    expect(computeCountVariance("1050", "1000")).toEqual({
      diff: 50,
      label: "+50",
    });
    expect(computeCountVariance("900", "1000")).toEqual({
      diff: -100,
      label: "-100",
    });
    expect(computeCountVariance("abc", "1000")).toBeNull();
  });
});
