import { upiPayLink } from "@/lib/payments/upi-link";

export type ChannelType = "upi_manual" | "phonepe_static" | "razorpay";

export class PaymentChannelError extends Error {
  readonly code: "NOT_CONFIGURED";

  constructor(message: string) {
    super(message);
    this.name = "PaymentChannelError";
    this.code = "NOT_CONFIGURED";
  }
}

export type CreatePaymentInput = {
  billNo: string;
  amountPaise: number;
  vpa: string | null;
  payeeName: string;
};

export type VerifyPaymentInput = {
  amountPaise: number;
  utrLast4?: string;
};

export type RefundPaymentInput = {
  amountPaise: number;
  reason: string;
  reference?: string;
  providerPaymentId?: string | null;
};

/**
 * One adapter per channel. verify() for upi_manual is the cashier's confirmation.
 * phonepe_static stays closed until the shop is onboarded. Its later verify()
 * can call PhonePe Transaction List filtered by amount and the last 4 digits,
 * then push the bill number through the Metadata API.
 */
export interface PaymentChannelAdapter {
  create(input: CreatePaymentInput): Promise<{ upiLink?: string }>;
  verify(input: VerifyPaymentInput): Promise<{ confirmed: boolean }>;
  refund(input: RefundPaymentInput): Promise<{ reference?: string }>;
}

export const upiManualAdapter: PaymentChannelAdapter = {
  async create(input) {
    if (!input.vpa) {
      throw new PaymentChannelError("This UPI channel has no VPA.");
    }
    return {
      upiLink: upiPayLink({
        vpa: input.vpa,
        payeeName: input.payeeName,
        amountPaise: input.amountPaise,
        billNo: input.billNo,
      }),
    };
  },
  async verify(input) {
    return { confirmed: /^[0-9]{4}$/.test(input.utrLast4?.trim() ?? "") };
  },
  async refund(input) {
    return { reference: input.reference };
  },
};

export const phonepeStaticAdapter: PaymentChannelAdapter = {
  async create() {
    throw new PaymentChannelError(
      "NOT_CONFIGURED. PhonePe Integrated Static QR is not onboarded.",
    );
  },
  async verify() {
    throw new PaymentChannelError(
      "NOT_CONFIGURED. PhonePe Integrated Static QR is not onboarded.",
    );
  },
  async refund() {
    throw new PaymentChannelError(
      "NOT_CONFIGURED. PhonePe Integrated Static QR is not onboarded.",
    );
  },
};

export function adapterFor(type: ChannelType): PaymentChannelAdapter {
  if (type === "upi_manual") {
    return upiManualAdapter;
  }
  if (type === "phonepe_static") {
    return phonepeStaticAdapter;
  }
  throw new PaymentChannelError("Razorpay uses the provider adapter.");
}
