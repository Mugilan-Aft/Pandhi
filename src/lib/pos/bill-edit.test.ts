import { describe, expect, it } from "vitest";

import {
  cartFromBillLines,
  editBlockReason,
  editProposal,
  editReasonText,
} from "@/lib/pos/bill-edit";

describe("editBlockReason", () => {
  it("allows an open bill with no payment", () => {
    expect(editBlockReason({ status: "open", paymentCount: 0 })).toBeNull();
  });

  it("blocks a bill with any payment, also a pending UPI", () => {
    expect(editBlockReason({ status: "open", paymentCount: 1 })).toBe(
      "This bill already has a payment, so it cannot be edited.",
    );
  });

  it("blocks a bill that is no longer open", () => {
    expect(editBlockReason({ status: "settled", paymentCount: 0 })).toBe(
      "Only an open bill can be edited before payment.",
    );
  });
});

describe("cartFromBillLines", () => {
  it("loads items with their add-ons, notes and quantities", () => {
    const cart = cartFromBillLines([
      {
        id: "line-1",
        kind: "item",
        variant_id: "variant-1",
        addon_snapshot: [{ addon_id: "addon-1", name: "Chutney" }],
        qty: 2,
        note: "Less spicy",
        item_name: "Masala dosa",
        variant_name: "Regular",
      },
      {
        id: "line-2",
        kind: "item",
        variant_id: "variant-2",
        addon_snapshot: null,
        qty: 1,
        note: null,
        item_name: "Coffee",
        variant_name: "Large",
      },
    ]);
    expect(cart).toEqual([
      {
        key: "line-1",
        variantId: "variant-1",
        addonIds: ["addon-1"],
        qty: 2,
        note: "Less spicy",
        label: "Masala dosa",
        itemName: "Masala dosa",
        variantName: "Regular",
        imageUrl: null,
      },
      {
        key: "line-2",
        variantId: "variant-2",
        addonIds: [],
        qty: 1,
        note: "",
        label: "Coffee, Large",
        itemName: "Coffee",
        variantName: "Large",
        imageUrl: null,
      },
    ]);
  });

  it("leaves out discount and charge lines, and lines without an item", () => {
    expect(
      cartFromBillLines([
        {
          id: "d",
          kind: "discount",
          variant_id: null,
          addon_snapshot: null,
          qty: 1,
          note: null,
          item_name: "Staff meal",
          variant_name: "",
        },
        {
          id: "x",
          kind: "item",
          variant_id: null,
          addon_snapshot: null,
          qty: 1,
          note: null,
          item_name: "Open item",
          variant_name: "",
        },
      ]),
    ).toEqual([]);
  });
});

describe("editProposal", () => {
  it("is what the database prices: lines, discounts and notes", () => {
    expect(
      editProposal(
        [
          { variantId: "v1", addonIds: ["a1"], qty: 3, note: "No onion" },
          { variantId: "v2", addonIds: [], qty: 1, note: "" },
        ],
        ["rule-1"],
        "Quick",
      ),
    ).toEqual({
      lines: [
        { variant_id: "v1", addon_ids: ["a1"], qty: 3 },
        { variant_id: "v2", addon_ids: [], qty: 1 },
      ],
      discount_ids: ["rule-1"],
      notes: ["No onion", ""],
      order_note: "Quick",
    });
  });
});

describe("editReasonText", () => {
  it("uses the label of a listed reason", () => {
    expect(editReasonText("wrong_item", "")).toBe("Wrong item");
  });

  it("needs words for Other", () => {
    expect(editReasonText("other", " no ")).toBeNull();
    expect(editReasonText("other", "  Guest left early ")).toBe(
      "Guest left early",
    );
  });

  it("needs a choice", () => {
    expect(editReasonText(null, "anything")).toBeNull();
  });
});
