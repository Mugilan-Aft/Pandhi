"use server";

import { z } from "zod";

import type { StaffRole } from "@/lib/auth/nav";
import { requireStaff } from "@/lib/auth/dal";
import { rupeesToPaise } from "@/lib/money/rupees";
import {
  createRazorpayOrder,
  refundRazorpayPayment,
  verifyRazorpayCheckout,
} from "@/lib/payments/razorpay";
import { createClient } from "@/lib/db/server";

const settleRoles = [
  "owner",
  "manager",
  "cashier",
] as const satisfies readonly StaffRole[];
const managerRoles = [
  "owner",
  "manager",
] as const satisfies readonly StaffRole[];

/** The functions keep this parameter for older tills and ignore it. */
const NO_PIN = "";

const confirmSchema = z
  .object({
    paymentId: z.uuid(),
    amount: z.string(),
    utrLast4: z.string().trim().max(4),
    /** Why there is no UTR; required by the server when the UTR is empty. */
    reason: z.string().trim().max(200).optional(),
  })
  .strict();

const refundSchema = z
  .object({
    paymentId: z.uuid(),
    amount: z.string(),
    reason: z.string().trim().min(1).max(200),
    reference: z.string().trim().max(80),
  })
  .strict();

function failure(error: { message: string } | null): string | null {
  return error ? error.message : null;
}

export async function confirmUpiPayment(input: unknown) {
  await requireStaff(settleRoles);
  const parsed = confirmSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Check the UTR and the amount." };
  }
  const amountPaise = rupeesToPaise(parsed.data.amount);
  if (amountPaise === null || amountPaise <= 0) {
    return { error: "Enter the amount you saw in the merchant app." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("confirm_upi_payment", {
    p_payment_id: parsed.data.paymentId,
    p_amount_paise: amountPaise,
    p_utr_last4: parsed.data.utrLast4,
    p_manager_pin: NO_PIN,
    p_reason: parsed.data.reason ?? "",
  });
  return { result: data, error: failure(error) };
}

export async function quoteLoyaltyRedemption(
  customerId: string,
  billTotalPaise: number,
) {
  await requireStaff(settleRoles);
  const parsed = z
    .object({
      customerId: z.uuid(),
      billTotalPaise: z.number().int().nonnegative(),
    })
    .strict()
    .safeParse({ customerId, billTotalPaise });
  if (!parsed.success) {
    return {
      quote: null,
      error: "Loyalty redemption could not be calculated.",
    };
  }
  const db = await createClient();
  const { data, error } = await db
    .schema("app")
    .rpc("loyalty_redemption_quote", {
      p_customer_id: parsed.data.customerId,
      p_bill_total_paise: parsed.data.billTotalPaise,
    });
  const quote = z
    .object({
      points: z.number().int().nonnegative(),
      amountPaise: z.number().int().nonnegative(),
      duePaise: z.number().int().nonnegative(),
    })
    .strict()
    .safeParse(data);
  if (error || !quote.success) {
    return {
      quote: null,
      error: error?.message ?? "Loyalty redemption could not be calculated.",
    };
  }
  return { quote: quote.data, error: null };
}

export async function dailyUpiConfirmationSummary(input: unknown) {
  await requireStaff(managerRoles);
  const parsed = z
    .object({
      from: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
      to: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
    })
    .strict()
    .safeParse(input);
  if (!parsed.success) {
    return { summary: null, error: "Choose a valid business date range." };
  }
  const db = await createClient();
  const { data, error } = await db
    .schema("app")
    .rpc("daily_upi_confirmation_summary", {
      p_from: parsed.data.from,
      p_to: parsed.data.to,
    });
  const summary = z
    .object({
      count: z.number().int().nonnegative(),
      amountPaise: z.number().int().nonnegative(),
    })
    .strict()
    .safeParse(data);
  if (error || !summary.success) {
    return {
      summary: null,
      error: error?.message ?? "UPI confirmation report could not be read.",
    };
  }
  return { summary: summary.data, error: null };
}

export async function refundPayment(input: unknown) {
  await requireStaff(managerRoles);
  const parsed = refundSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "A reason is required." };
  }
  const amountPaise = rupeesToPaise(parsed.data.amount);
  if (amountPaise === null || amountPaise <= 0) {
    return { error: "Enter the refund amount." };
  }
  const db = await createClient();
  const payment = await db
    .from("payments")
    .select("provider_payment_id, channel_id")
    .eq("id", parsed.data.paymentId)
    .maybeSingle();
  if (payment.error || !payment.data) {
    return { error: payment.error?.message ?? "Payment was not found." };
  }
  let channelType: string | null = null;
  if (payment.data.channel_id) {
    const channel = await db
      .from("payment_channels")
      .select("type")
      .eq("id", payment.data.channel_id)
      .maybeSingle();
    channelType = channel.data?.type ?? null;
  }
  if (channelType === "razorpay" && payment.data.provider_payment_id) {
    return refundRazorpayPayment({
      providerPaymentId: payment.data.provider_payment_id,
      amountPaise,
      reason: parsed.data.reason,
    });
  }
  const { error } = await db.schema("app").rpc("record_refund", {
    p_payment_id: parsed.data.paymentId,
    p_amount_paise: amountPaise,
    p_reason: parsed.data.reason,
    p_reference: parsed.data.reference,
    p_manager_pin: NO_PIN,
  });
  return { error: failure(error) };
}

export async function startCustomerPayment(token: string) {
  return createRazorpayOrder(token);
}

export async function finishCustomerPayment(input: {
  orderId: string;
  paymentId: string;
  signature: string;
}) {
  return verifyRazorpayCheckout(input);
}
