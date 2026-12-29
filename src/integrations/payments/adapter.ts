export type ProviderOrderInput = {
  amountPaise: number;
  receipt: string;
  billId: string;
};

export type ProviderRefundInput = {
  providerPaymentId: string;
  amountPaise: number;
  reason: string;
};

export interface PaymentProviderAdapter {
  readonly code: "razorpay" | "phonepe" | "paytm";
  createOrder(input: ProviderOrderInput): Promise<{ orderId: string }>;
  refund(input: ProviderRefundInput): Promise<{ refundId: string }>;
}
