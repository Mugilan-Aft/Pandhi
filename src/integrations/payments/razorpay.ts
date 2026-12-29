import "server-only";

import { IntegrationError } from "@/integrations/errors";
import {
  openRazorpayOrder,
  refundRazorpayPayment,
} from "@/lib/payments/razorpay";

import type {
  PaymentProviderAdapter,
  ProviderOrderInput,
  ProviderRefundInput,
} from "./adapter";

function notConfigured(error: string | null): boolean {
  return error === "Razorpay is not enabled.";
}

export const razorpayAdapter: PaymentProviderAdapter = {
  code: "razorpay",
  async createOrder(input: ProviderOrderInput) {
    const opened = await openRazorpayOrder(input);
    if ("error" in opened) {
      if (notConfigured(opened.error)) {
        throw new IntegrationError();
      }
      throw new Error(opened.error);
    }
    return { orderId: opened.orderId };
  },
  async refund(input: ProviderRefundInput) {
    const recorded = await refundRazorpayPayment(input);
    if (recorded.error) {
      if (notConfigured(recorded.error)) {
        throw new IntegrationError();
      }
      throw new Error(recorded.error);
    }
    if (!recorded.refundId) {
      throw new Error("Razorpay did not refund this payment.");
    }
    return { refundId: recorded.refundId };
  },
};
