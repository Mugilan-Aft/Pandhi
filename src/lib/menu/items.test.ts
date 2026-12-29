import { describe, expect, it } from "vitest";

import {
  changedPrice,
  defaultStationForCategory,
  menuImageUrl,
  readRoomPrices,
  roomPricesToStart,
} from "@/lib/menu/items";

describe("changedPrice", () => {
  it("increases and decreases paise by a percentage", () => {
    expect(changedPrice(10000, "10")).toBe(11000);
    expect(changedPrice(10000, "-10")).toBe(9000);
    expect(changedPrice(12500, "5.5")).toBe(13188);
  });

  it("rejects invalid or negative-resulting percentages", () => {
    expect(changedPrice(10000, "")).toBeNull();
    expect(changedPrice(10000, "abc")).toBeNull();
    expect(changedPrice(10000, "-150")).toBeNull();
  });
});

describe("defaultStationForCategory", () => {
  const stations = [{ id: "st-kitchen" }, { id: "st-bar" }];
  const items = [
    { categoryId: "cat-mains", stationId: "st-kitchen" },
    { categoryId: "cat-drinks", stationId: "st-bar" },
    { categoryId: "cat-drinks", stationId: "st-bar" },
    { categoryId: "cat-drinks", stationId: "st-kitchen" },
  ];

  it("picks the most common station in the chosen category", () => {
    expect(defaultStationForCategory("cat-drinks", items, stations)).toBe(
      "st-bar",
    );
  });

  it("falls back to the first station when no category or match exists", () => {
    expect(defaultStationForCategory(null, items, stations)).toBe("st-kitchen");
    expect(defaultStationForCategory("cat-new", items, stations)).toBe(
      "st-kitchen",
    );
    expect(defaultStationForCategory("cat-new", items, [])).toBeNull();
  });
});

describe("menuImageUrl", () => {
  it("encodes path segments under the menu storage bucket", () => {
    expect(
      menuImageUrl("r1/item 1/photo.png", "https://storage.example.test/"),
    ).toBe("https://storage.example.test/menu/r1/item%201/photo.png");
    expect(menuImageUrl(null, "https://storage.example.test")).toBeUndefined();
  });
});

describe("a dish's price in each room", () => {
  const ac = { id: "ac", name: "Main" };
  const na = { id: "na", name: "Yard" };

  it("reads the typed prices, and an empty one as the dish's own price", () => {
    expect(readRoomPrices([ac, na], { ac: "120", na: " " })).toEqual({
      prices: [
        { floorId: "ac", pricePaise: 12000 },
        { floorId: "na", pricePaise: null },
      ],
      error: null,
    });
  });

  it("names the room whose price cannot be read", () => {
    expect(readRoomPrices([ac, na], { na: "ninety" })).toEqual({
      prices: [],
      error: "Enter a price for Yard, such as 150.00.",
    });
  });

  it("starts with what guests pay now, also from the old dine-in price", () => {
    // The old price has no field of its own, so it is shown in the rooms.
    expect(roomPricesToStart([ac, na], { ac: 13000 }, 12000)).toEqual({
      ac: 13000,
      na: 12000,
    });
    expect(roomPricesToStart([ac, na], { ac: 13000 }, null)).toEqual({
      ac: 13000,
    });
  });
});
