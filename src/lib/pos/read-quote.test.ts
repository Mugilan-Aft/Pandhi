import { describe, expect, it } from "vitest";

import { readQuote } from "@/lib/pos/read-quote";

const base = {
  subtotal_paise: 42000,
  discount_paise: 0,
  round_off_paise: 0,
  total_paise: 44100,
  tax_breakup: {
    taxable_paise: 42000,
    cgst_paise: 1050,
    sgst_paise: 1050,
    igst_paise: 0,
  },
};

describe("readQuote", () => {
  it("keeps the server's pre-tax amount on each item line", () => {
    const quote = readQuote({
      ...base,
      lines: [
        {
          kind: "item",
          item_name: "Masala dosa",
          variant_name: "Regular",
          qty: 2,
          pre_tax_paise: 42000,
          line_total_paise: 44100,
        },
        {
          kind: "round_off",
          item_name: "Round off",
          variant_name: "",
          qty: 1,
          line_total_paise: 0,
        },
      ],
    });
    expect(quote?.lines[0]?.pre_tax_paise).toBe(42000);
  });

  it("rejects a quote whose item lines lack a pre-tax amount", () => {
    expect(
      readQuote({
        ...base,
        lines: [
          {
            kind: "item",
            item_name: "Masala dosa",
            variant_name: "Regular",
            qty: 2,
            line_total_paise: 44100,
          },
        ],
      }),
    ).toBeNull();
  });

  it("rejects anything that is not a quote", () => {
    expect(readQuote(null)).toBeNull();
    expect(readQuote({ total_paise: 1 })).toBeNull();
  });
});
