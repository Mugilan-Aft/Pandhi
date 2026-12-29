import { razorpayDigest, signaturesMatch } from "@/lib/payments/signature";

export type RazorpayCapture = {
  providerPaymentId: string;
  providerOrderId: string;
  amountPaise: number;
};

type Captured = { duplicate: boolean };

export async function handleRazorpayWebhook(
  rawBody: string,
  signature: string | null,
  deps: {
    secret: string;
    capture: (payment: RazorpayCapture) => Promise<Captured>;
  },
): Promise<{
  status: number;
  body: { received?: boolean; duplicate?: boolean; error?: string };
}> {
  if (!deps.secret) {
    return { status: 404, body: { error: "Razorpay is not enabled." } };
  }
  const expected = razorpayDigest(rawBody, deps.secret);
  if (!signaturesMatch(expected, signature)) {
    return { status: 400, body: { error: "Signature was not accepted." } };
  }
  let event: {
    event?: string;
    payload?: {
      payment?: {
        entity?: {
          id?: string;
          order_id?: string;
          amount?: number;
          notes?: { bill_id?: string };
        };
      };
    };
  };
  try {
    event = JSON.parse(rawBody) as typeof event;
  } catch {
    return { status: 400, body: { error: "Body was not JSON." } };
  }
  if (event.event !== "payment.captured") {
    return { status: 200, body: { received: true } };
  }
  const entity = event.payload?.payment?.entity;
  if (
    !entity?.id ||
    !entity.order_id ||
    typeof entity.amount !== "number" ||
    !entity.notes?.bill_id
  ) {
    return { status: 400, body: { error: "Payment details were missing." } };
  }
  const captured = await deps.capture({
    providerPaymentId: entity.id,
    providerOrderId: entity.order_id,
    amountPaise: entity.amount,
  });
  return {
    status: 200,
    body: { received: true, duplicate: captured.duplicate },
  };
}
