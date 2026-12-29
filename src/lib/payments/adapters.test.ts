import { expect, it } from "vitest";

import {
  PaymentChannelError,
  phonepeStaticAdapter,
  upiManualAdapter,
} from "@/lib/payments/adapters";

it("treats a cashier UTR as verification for a manual UPI channel", async () => {
  const created = await upiManualAdapter.create({
    billNo: "HC/2026-27/000003",
    amountPaise: 4000,
    vpa: "harbour@ybl",
    payeeName: "Annamithra",
  });
  expect(created.upiLink).toContain("pa=harbour%40ybl");
  await expect(
    upiManualAdapter.verify({ amountPaise: 4000, utrLast4: "1234" }),
  ).resolves.toEqual({ confirmed: true });
  await expect(upiManualAdapter.verify({ amountPaise: 4000 })).resolves.toEqual(
    { confirmed: false },
  );
});

it("refuses PhonePe static QR until the shop is onboarded", async () => {
  await expect(
    phonepeStaticAdapter.verify({ amountPaise: 4000 }),
  ).rejects.toMatchObject({
    code: "NOT_CONFIGURED",
  } satisfies Partial<PaymentChannelError>);
});
