import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";

import { PrintBill } from "@/app/(staff)/pos/print-bill";
import { PRODUCT_CREDIT } from "@/lib/brand";
import type { Receipt } from "@/lib/pos/schema";

const receipt: Receipt = {
  restaurantName: "Annamithra",
  legalName: null,
  address: "123 Coffee Lane",
  phone: "9876543210",
  gstin: "29AAAAA0000A1Z5",
  fssai: "12345678901234",
  billId: "11111111-1111-4111-8111-1111111111b1",
  billNo: "HC/2026-27/000001",
  note: null,
  tableName: "04",
  orderType: "dine_in",
  serviceArea: "ac",
  subtotalPaise: 23000,
  discountPaise: 0,
  roundOffPaise: 0,
  totalPaise: 23900,
  taxablePaise: 23000,
  cgstPaise: 450,
  sgstPaise: 450,
  igstPaise: 0,
  lines: [],
  payments: [
    {
      id: "11111111-1111-4111-8111-1111111111p1",
      method: "cash",
      amountPaise: 23900,
      providerPaymentId: null,
    },
  ],
  billFooter: "Thank You, Visit Again.",
  timeZone: "Asia/Kolkata",
  settledAt: "2026-12-05T10:00:00Z",
  cashierName: "Owner",
  items: [
    {
      itemName: "Filter Coffee",
      variantName: "Regular",
      addons: [],
      note: null,
      qty: 1,
      taxRateBp: 500,
      ratePaise: 23000,
      amountPaise: 23000,
    },
  ],
};

function render(input: Receipt) {
  return renderToStaticMarkup(
    createElement(PrintBill, { receipt: input, isPrinting: false }),
  );
}

describe("PrintBill logo", () => {
  it("prints no logo unless the setting supplied one", () => {
    expect(render(receipt)).not.toContain("receipt-logo");
    expect(render({ ...receipt, logoUrl: null })).not.toContain("receipt-logo");
  });

  it("prints the logo first, above the restaurant name", () => {
    const html = render({
      ...receipt,
      logoUrl: "https://storage.example.test/menu/r/logo-1796241897699.png",
    });
    expect(html).toContain('class="receipt-logo"');
    expect(html).toContain(
      'src="https://storage.example.test/menu/r/logo-1796241897699.png"',
    );
    expect(html.indexOf("receipt-logo")).toBeLessThan(
      html.indexOf("receipt-name"),
    );
  });
});

describe("PrintBill before payment", () => {
  it("shows the amount due and no payment, cash or points lines", () => {
    const html = renderToStaticMarkup(
      createElement(PrintBill, {
        receipt: {
          ...receipt,
          loyalty: { earnedPoints: 0, balancePoints: 5 },
        },
        isPrinting: false,
        isProvisional: true,
        cashTender: { receivedPaise: 50000, changePaise: 26100 },
      }),
    );
    expect(html).toContain("Amount due");
    expect(html).toContain("Rs. 239.00");
    expect(html).not.toContain("Grand Total");
    expect(html).not.toContain("Payment:");
    expect(html).not.toContain("Received");
    expect(html).not.toContain("Change");
    expect(html).not.toContain("Points");
  });
});

describe("PrintBill Brahmins layout", () => {
  it("matches Item/Qty/Price/Amount with Grand Total and Token", () => {
    const html = render(receipt);
    expect(html).toContain("GST-29AAAAA0000A1Z5");
    expect(html).toContain("Name:");
    expect(html).toContain("Token No.: 1");
    expect(html).toContain("Bill No.: HC/2026-27/000001");
    expect(html).toContain("Item");
    expect(html).toContain("Qty.");
    expect(html).toContain("Price");
    expect(html).toContain("Amount");
    expect(html).toContain("Filter Coffee");
    expect(html).toContain("Grand Total");
    expect(html).toContain("Rs. 239.00");
    expect(html).toContain("Payment: Cash");
    expect(html).toContain("FSSAI Lic No. 12345678901234");
    expect(html).toContain(PRODUCT_CREDIT);
    expect(html).toContain("Powered by The Plot Infotech");
    expect(html).toContain("Annamithra");
    expect(html).toContain("receipt-grand");
    expect(html).not.toContain("The Plot Tech");
    expect(html).not.toContain("·");
    expect(html).not.toMatch(/FreshTrack/);
    expect(html).not.toMatch(/\bKOT\b/);
    expect(html).not.toContain("TAX INVOICE");
  });

  it("hides zero CGST and SGST rows", () => {
    const html = render({
      ...receipt,
      cgstPaise: 0,
      sgstPaise: 0,
    });
    expect(html).not.toContain("CGST");
    expect(html).not.toContain("SGST");
  });
});
