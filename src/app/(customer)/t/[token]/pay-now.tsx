"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { VStack } from "@astryxdesign/core/Stack";
import { useState } from "react";

import {
  finishCustomerPayment,
  startCustomerPayment,
} from "@/lib/payments/actions";

type CheckoutResponse = {
  razorpay_order_id: string;
  razorpay_payment_id: string;
  razorpay_signature: string;
};

type RazorpayCheckout = {
  open: () => void;
};

export function PayNow({
  token,
  restaurantName,
}: {
  token: string;
  restaurantName: string;
}) {
  const [message, setMessage] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  return (
    <VStack gap={2}>
      {message ? (
        <Banner status="info" title={message} collapsible={false} />
      ) : null}
      <Button
        label="Pay now"
        isDisabled={busy}
        onClick={() => {
          setBusy(true);
          setMessage(null);
          void startCustomerPayment(token).then(async (started) => {
            if (
              !("orderId" in started) ||
              !started.orderId ||
              !started.keyId ||
              started.amountPaise == null
            ) {
              setBusy(false);
              setMessage(
                "error" in started && started.error
                  ? started.error
                  : "Razorpay is not enabled.",
              );
              return;
            }
            await new Promise<void>((resolve, reject) => {
              const script = document.createElement("script");
              script.src = "https://checkout.razorpay.com/v1/checkout.js";
              script.onload = () => resolve();
              script.onerror = () =>
                reject(new Error("Razorpay checkout did not load."));
              document.body.appendChild(script);
            }).catch((error: unknown) => {
              setBusy(false);
              setMessage(
                error instanceof Error
                  ? error.message
                  : "Razorpay checkout did not load.",
              );
            });
            const Razorpay = (
              window as Window & {
                Razorpay?: new (options: unknown) => RazorpayCheckout;
              }
            ).Razorpay;
            if (!Razorpay) {
              setBusy(false);
              setMessage("Razorpay checkout did not load.");
              return;
            }
            const checkout = new Razorpay({
              key: started.keyId,
              amount: started.amountPaise,
              currency: "INR",
              order_id: started.orderId,
              name: restaurantName,
              description: started.billNo,
              handler: (response: CheckoutResponse) => {
                void finishCustomerPayment({
                  orderId: response.razorpay_order_id,
                  paymentId: response.razorpay_payment_id,
                  signature: response.razorpay_signature,
                }).then((finished) => {
                  setBusy(false);
                  setMessage(
                    finished.error ??
                      (finished.duplicate
                        ? "This payment was already recorded."
                        : "Payment recorded."),
                  );
                });
              },
            });
            checkout.open();
            setBusy(false);
          });
        }}
      />
    </VStack>
  );
}
