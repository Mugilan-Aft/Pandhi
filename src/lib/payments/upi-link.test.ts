import { expect, it } from "vitest";

import { upiPayLink } from "@/lib/payments/upi-link";

it("builds a UPI link from the channel VPA, the exact amount, and the bill number", () => {
  const link = upiPayLink({
    vpa: "harbour@ybl",
    payeeName: "Annamithra",
    amountPaise: 4000,
    billNo: "HC/2026-27/000003",
  });
  const url = new URL(link);
  expect(url.protocol).toBe("upi:");
  expect(url.searchParams.get("pa")).toBe("harbour@ybl");
  expect(url.searchParams.get("pn")).toBe("Annamithra");
  expect(url.searchParams.get("am")).toBe("40.00");
  expect(url.searchParams.get("cu")).toBe("INR");
  expect(url.searchParams.get("tn")).toBe("HC/2026-27/000003");
});
