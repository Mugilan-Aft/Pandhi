import { describe, expect, it } from "vitest";

import { parseMenuCsv } from "@/lib/menu/csv";

describe("parseMenuCsv", () => {
  it("keeps a missing station as an empty field for the database preview", () => {
    const parsed = parseMenuCsv(
      "item_name,station,variant_name,variant_price_paise\nDosa,,Regular,10000\n",
    );
    expect("rows" in parsed ? parsed.rows[0]?.station : parsed.error).toBe("");
  });

  it("accepts a single price column without variant columns", () => {
    const parsed = parseMenuCsv(
      "item_name,station,price_paise\nDosa,Kitchen,12000\n",
    );
    expect("rows" in parsed ? parsed.rows[0] : parsed.error).toMatchObject({
      item_name: "Dosa",
      variant_name: "Regular",
      variant_price_paise: "12000",
    });
  });

  it("fills an empty variant name with Regular", () => {
    const parsed = parseMenuCsv(
      "item_name,station,variant_name,variant_price_paise\nDosa,Kitchen,,9000\n",
    );
    expect("rows" in parsed ? parsed.rows[0]?.variant_name : parsed.error).toBe(
      "Regular",
    );
  });

  it("still needs a price column", () => {
    expect(parseMenuCsv("item_name,station\nDosa,Kitchen\n")).toEqual({
      error: "Missing columns: price_paise.",
    });
  });
});
