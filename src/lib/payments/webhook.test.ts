import { expect, it } from "vitest";

import { razorpayDigest } from "@/lib/payments/signature";
import { handleRazorpayWebhook } from "@/lib/payments/webhook";

const secret = "whsec_test";

function body(paymentId: string) {
  return JSON.stringify({
    event: "payment.captured",
    payload: {
      payment: {
        entity: {
          id: paymentId,
          order_id: "order_1",
          amount: 12000,
          notes: { bill_id: "11111111-1111-4111-8111-11111111d001" },
        },
      },
    },
  });
}

it("records one payment when the same webhook is replayed", async () => {
  const seen = new Map<string, number>();
  const capture = async (payment: { providerPaymentId: string }) => {
    const count = seen.get(payment.providerPaymentId) ?? 0;
    seen.set(payment.providerPaymentId, count + 1);
    return { duplicate: count > 0 };
  };
  const raw = body("pay_1");
  const signature = razorpayDigest(raw, secret);
  const first = await handleRazorpayWebhook(raw, signature, {
    secret,
    capture,
  });
  const second = await handleRazorpayWebhook(raw, signature, {
    secret,
    capture,
  });
  expect(first.status).toBe(200);
  expect(first.body.duplicate).toBe(false);
  expect(second.status).toBe(200);
  expect(second.body.duplicate).toBe(true);
  expect(seen.size).toBe(1);
});

it("rejects a body whose signature does not match", async () => {
  const result = await handleRazorpayWebhook(body("pay_2"), "nope", {
    secret,
    capture: async () => ({ duplicate: false }),
  });
  expect(result.status).toBe(400);
});
