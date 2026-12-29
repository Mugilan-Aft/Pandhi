import { describe, expect, it } from "vitest";

import {
  addOrIncrement,
  filterCatalog,
  moveInGrid,
  quantitiesByItem,
} from "@/lib/pos/catalog-nav";

describe("moveInGrid", () => {
  // 10 cards in 4 columns:
  //  0 1 2 3
  //  4 5 6 7
  //  8 9
  it("moves one card left and right, stopping at the ends", () => {
    expect(moveInGrid(10, 4, 1, "ArrowRight")).toBe(2);
    expect(moveInGrid(10, 4, 1, "ArrowLeft")).toBe(0);
    expect(moveInGrid(10, 4, 0, "ArrowLeft")).toBe(0);
    expect(moveInGrid(10, 4, 9, "ArrowRight")).toBe(9);
  });

  it("moves a row up and down, landing on the last card of a short row", () => {
    expect(moveInGrid(10, 4, 1, "ArrowDown")).toBe(5);
    expect(moveInGrid(10, 4, 6, "ArrowDown")).toBe(9);
    expect(moveInGrid(10, 4, 5, "ArrowUp")).toBe(1);
    expect(moveInGrid(10, 4, 2, "ArrowUp")).toBe(2);
  });

  it("jumps to the first and last card", () => {
    expect(moveInGrid(10, 4, 5, "Home")).toBe(0);
    expect(moveInGrid(10, 4, 5, "End")).toBe(9);
  });

  it("starts on the first card and ignores other keys", () => {
    expect(moveInGrid(10, 4, -1, "ArrowDown")).toBe(0);
    expect(moveInGrid(10, 4, 3, "Enter")).toBeNull();
    expect(moveInGrid(0, 4, 0, "ArrowRight")).toBeNull();
  });
});

describe("filterCatalog", () => {
  const items = [
    { name: "Masala dosa", categoryId: "mains" },
    { name: "Lime soda", categoryId: "drinks" },
    { name: "Chicken Biryani", categoryId: "mains" },
  ];

  it("shows the chosen category when nothing is typed", () => {
    expect(filterCatalog(items, "", "mains").map((item) => item.name)).toEqual([
      "Masala dosa",
      "Chicken Biryani",
    ]);
    expect(filterCatalog(items, "  ", "")).toHaveLength(3);
  });

  it("searches every category, ignoring case and spaces", () => {
    expect(
      filterCatalog(items, " SODA ", "mains").map((item) => item.name),
    ).toEqual(["Lime soda"]);
    expect(filterCatalog(items, "a", "drinks")).toHaveLength(3);
  });
});

describe("addOrIncrement", () => {
  const dosa = {
    key: "a",
    variantId: "v-dosa",
    addonIds: [],
    note: "",
    qty: 1,
  };

  it("adds one to the same plain item instead of a second line", () => {
    const next = addOrIncrement([dosa], { ...dosa, key: "b" });
    expect(next).toEqual([{ ...dosa, qty: 2 }]);
  });

  it("keeps a separate line when add-ons or a note differ", () => {
    expect(
      addOrIncrement([dosa], { ...dosa, key: "b", addonIds: ["chutney"] }),
    ).toHaveLength(2);
    expect(
      addOrIncrement([dosa], { ...dosa, key: "c", note: "less oil" }),
    ).toHaveLength(2);
    expect(
      addOrIncrement([{ ...dosa, note: "less oil" }], { ...dosa, key: "d" }),
    ).toHaveLength(2);
  });

  it("appends a new item", () => {
    const soda = { ...dosa, key: "s", variantId: "v-soda" };
    expect(addOrIncrement([dosa], soda)).toEqual([dosa, soda]);
  });
});

describe("quantitiesByItem", () => {
  it("adds up the quantity of every line of an item", () => {
    const itemByVariant = new Map([
      ["v-dosa", "dosa"],
      ["v-soda", "soda"],
    ]);
    expect(
      quantitiesByItem(
        [
          { variantId: "v-dosa", qty: 2 },
          { variantId: "v-dosa", qty: 1 },
          { variantId: "v-soda", qty: 1 },
          { variantId: "v-unknown", qty: 4 },
        ],
        itemByVariant,
      ),
    ).toEqual(
      new Map([
        ["dosa", 3],
        ["soda", 1],
      ]),
    );
  });
});
