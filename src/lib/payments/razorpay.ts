import "server-only";

import {
  checkoutPayload,
  razorpayDigest,
  signaturesMatch,
} from "@/lib/payments/signature";
import type { RazorpayCapture } from "@/lib/payments/webhook";
import { adminRpc } from "@/lib/db/admin";
import { getPool } from "@/lib/db/pool";

type ProviderResult = {
  duplicate?: boolean;
  status?: string;
  payment_id?: string;
};

function razorpayKeys(): { keyId: string; keySecret: string } | null {
  const keyId = process.env.RAZORPAY_KEY_ID;
  const keySecret = process.env.RAZORPAY_KEY_SECRET;
  if (!keyId || !keySecret) {
    return null;
  }
  return { keyId, keySecret };
}

export async function captureVerifiedRazorpayPayment(
  payment: RazorpayCapture,
): Promise<{ duplicate: boolean }> {
  const { data, error } = await adminRpc("capture_provider_payment", {
    p_provider_payment_id: payment.providerPaymentId,
    p_provider_order_id: payment.providerOrderId,
    p_amount_paise: payment.amountPaise,
  });
  if (error) {
    throw new Error(error.message);
  }
  const result = data as ProviderResult | null;
  return { duplicate: result?.duplicate === true };
}

export async function openRazorpayOrder(input: {
  amountPaise: number;
  receipt: string;
  billId: string;
}): Promise<{ orderId: string; keyId: string } | { error: string }> {
  const keys = razorpayKeys();
  if (!keys) {
    return { error: "Razorpay is not enabled." };
  }
  const order = await fetch("https://api.razorpay.com/v1/orders", {
    method: "POST",
    headers: {
      authorization: `Basic ${Buffer.from(`${keys.keyId}:${keys.keySecret}`).toString("base64")}`,
      "content-type": "application/json",
    },
    body: JSON.stringify({
      amount: input.amountPaise,
      currency: "INR",
      receipt: input.receipt,
      notes: { bill_id: input.billId },
    }),
  });
  if (!order.ok) {
    return { error: "Razorpay did not open an order." };
  }
  const created = (await order.json()) as { id?: string; amount?: number };
  if (!created.id || created.amount !== input.amountPaise) {
    return { error: "Razorpay did not open an order for this bill." };
  }
  return { orderId: created.id, keyId: keys.keyId };
}

export async function createRazorpayOrder(token: string) {
  const opened = await adminRpc("open_bill_for_token", {
    p_qr_token: token,
  });
  if (opened.error || !opened.data || typeof opened.data !== "object") {
    return { error: opened.error?.message ?? "This table has no open bill." };
  }
  const bill = opened.data as {
    bill_id: string;
    bill_no: string;
    total_paise: number;
  };
  const created = await openRazorpayOrder({
    amountPaise: bill.total_paise,
    receipt: bill.bill_no,
    billId: bill.bill_id,
  });
  if ("error" in created) {
    return created;
  }
  const held = await adminRpc("hold_provider_order", {
    p_bill_id: bill.bill_id,
    p_provider_order_id: created.orderId,
    p_amount_paise: bill.total_paise,
  });
  if (held.error) {
    return { error: held.error.message };
  }
  return {
    keyId: created.keyId,
    orderId: created.orderId,
    amountPaise: bill.total_paise,
    billNo: bill.bill_no,
  };
}

export async function verifyRazorpayCheckout(input: {
  orderId: string;
  paymentId: string;
  signature: string;
}) {
  const keys = razorpayKeys();
  if (!keys) {
    return { error: "Razorpay is not enabled." };
  }
  const digest = razorpayDigest(
    checkoutPayload(input.orderId, input.paymentId),
    keys.keySecret,
  );
  if (!signaturesMatch(digest, input.signature)) {
    return { error: "The payment signature was not accepted." };
  }
  const pending = await getPool()
    .query<{ amount_paise: string | null }>(
      "select amount_paise from public.payments where provider_order_id = $1",
      [input.orderId],
    )
    .then((result) => ({ data: result.rows[0] ?? null, error: null }))
    .catch((error: unknown) => ({ data: null, error }));
  if (pending.error || pending.data?.amount_paise == null) {
    return { error: "This payment does not match an open bill." };
  }
  try {
    const captured = await captureVerifiedRazorpayPayment({
      providerPaymentId: input.paymentId,
      providerOrderId: input.orderId,
      amountPaise: Number(pending.data.amount_paise),
    });
    return { duplicate: captured.duplicate, error: null };
  } catch (error) {
    return {
      error:
        error instanceof Error
          ? error.message
          : "The payment was not recorded.",
    };
  }
}

export async function refundRazorpayPayment(input: {
  providerPaymentId: string;
  amountPaise: number;
  reason: string;
}) {
  const keys = razorpayKeys();
  if (!keys) {
    return { error: "Razorpay is not enabled." };
  }
  const refund = await fetch(
    `https://api.razorpay.com/v1/payments/${input.providerPaymentId}/refund`,
    {
      method: "POST",
      headers: {
        authorization: `Basic ${Buffer.from(`${keys.keyId}:${keys.keySecret}`).toString("base64")}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({
        amount: input.amountPaise,
        notes: { reason: input.reason },
      }),
    },
  );
  if (!refund.ok) {
    return { error: "Razorpay did not refund this payment." };
  }
  const created = (await refund.json()) as { id?: string };
  if (!created.id) {
    return { error: "Razorpay did not refund this payment.", refundId: null };
  }
  const recorded = await adminRpc("record_provider_refund", {
    p_provider_payment_id: input.providerPaymentId,
    p_provider_refund_id: created.id,
    p_amount_paise: input.amountPaise,
    p_reason: input.reason,
  });
  return {
    error: recorded.error?.message ?? null,
    refundId: recorded.error ? null : created.id,
  };
}
