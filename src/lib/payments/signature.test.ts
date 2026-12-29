import { expect, it } from "vitest";

import {
  checkoutPayload,
  razorpayDigest,
  signaturesMatch,
} from "@/lib/payments/signature";

it("accepts a webhook signature over the raw body", () => {
  const body = '{"event":"payment.captured"}';
  const digest = razorpayDigest(body, "whsec_test");
  expect(signaturesMatch(digest, digest)).toBe(true);
  expect(
    signaturesMatch(digest, razorpayDigest(body + " ", "whsec_test")),
  ).toBe(false);
  expect(signaturesMatch(digest, null)).toBe(false);
});

it("signs the checkout callback as order id and payment id", () => {
  const body = checkoutPayload("order_1", "pay_1");
  expect(body).toBe("order_1|pay_1");
  const digest = razorpayDigest(body, "key_secret");
  expect(signaturesMatch(razorpayDigest(body, "key_secret"), digest)).toBe(
    true,
  );
});
