import { describe, expect, it } from "vitest";

import { printerWarnings } from "@/lib/pos/printer-warnings";

const installed = ["POS80", "POS80 (copy 1)", "Microsoft Print to PDF"];

describe("printerWarnings", () => {
  it("warns when no kitchen printer is chosen", () => {
    expect(
      printerWarnings({ bill: "POS80", kitchen: null, installed }),
    ).toContain(
      "No kitchen printer is chosen. KOTs wait, and the till asks before it prints one at the counter.",
    );
  });

  it("warns when both are the same printer", () => {
    expect(
      printerWarnings({ bill: "POS80", kitchen: "POS80", installed }),
    ).toContain(
      'Bills and KOTs both print on "POS80". Choose a different kitchen printer.',
    );
  });

  it("treats the Windows default as the bill printer", () => {
    expect(
      printerWarnings({
        bill: null,
        defaultName: "POS80",
        kitchen: "POS80",
        installed,
      }),
    ).toContain(
      'Bills and KOTs both print on "POS80". Choose a different kitchen printer.',
    );
  });

  it("explains copies of the same model", () => {
    const hint = printerWarnings({
      bill: "POS80",
      kitchen: "POS80 (copy 1)",
      installed,
    });
    expect(hint).toContain(
      'Two printers of the same model show as "POS80" and "POS80 (copy 1)". Rename them in Windows to "Bill printer" and "Kitchen printer", then choose again.',
    );
  });

  it("says nothing when two different printers are chosen", () => {
    expect(
      printerWarnings({
        bill: "Bill printer",
        kitchen: "Kitchen printer",
        installed: ["Bill printer", "Kitchen printer"],
      }),
    ).toEqual([]);
  });
});
