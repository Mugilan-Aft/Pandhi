import { NextResponse } from "next/server";

import { handleRazorpayWebhook } from "@/lib/payments/webhook";
import { captureVerifiedRazorpayPayment } from "@/lib/payments/razorpay";

export async function POST(request: Request) {
  const raw = await request.text();
  const result = await handleRazorpayWebhook(
    raw,
    request.headers.get("x-razorpay-signature"),
    {
      secret: process.env.RAZORPAY_WEBHOOK_SECRET ?? "",
      capture: captureVerifiedRazorpayPayment,
    },
  );
  return NextResponse.json(result.body, { status: result.status });
}
