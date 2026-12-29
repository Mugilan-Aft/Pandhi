"use client";

import { Button } from "@astryxdesign/core/Button";
import { Selector } from "@astryxdesign/core/Selector";
import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useState } from "react";

import { SectionCard } from "@/components/staff/section-card";
import { formatPaise } from "@/lib/money/format";
import { refundPayment } from "@/lib/payments/actions";
import type { Receipt } from "@/lib/pos/actions";

const refundReasons = [
  { value: "Overcharged", label: "Overcharged" },
  { value: "Wrong item served", label: "Wrong item served" },
  { value: "Quality complaint", label: "Quality complaint" },
  { value: "Item not served", label: "Item not served" },
  { value: "Paid twice", label: "Paid twice" },
  { value: "other", label: "Other" },
];

export function RefundForm({ receipt }: { receipt: Receipt }) {
  const [paymentId, setPaymentId] = useState(receipt.payments[0]?.id ?? "");
  const [amount, setAmount] = useState("");
  const [reasonChoice, setReasonChoice] = useState<string>(
    refundReasons[0]?.value ?? "other",
  );
  const [otherReason, setOtherReason] = useState("");
  const [reference, setReference] = useState("");
  const [message, setMessage] = useState<string | null>(null);
  const isOther = reasonChoice === "other";
  const reason = isOther ? otherReason.trim() : reasonChoice;

  return (
    <SectionCard title="Refund">
      <Text>
        Cash and UPI refunds are recorded with the reason, your name and the
        time. Refund a UPI payment in the merchant app, then record its
        reference here. Razorpay refunds go through Razorpay.
      </Text>
      {receipt.payments.map((payment) => (
        <Button
          key={payment.id}
          label={`${payment.method} ${formatPaise(payment.amountPaise)}${paymentId === payment.id ? ", selected" : ""}`}
          variant={paymentId === payment.id ? "primary" : "secondary"}
          onClick={() => setPaymentId(payment.id)}
        />
      ))}
      <TextInput
        autoComplete="off"
        label="Refund amount"
        value={amount}
        onChange={setAmount}
      />
      <Selector
        label="Refund reason"
        options={refundReasons}
        value={reasonChoice}
        onChange={setReasonChoice}
      />
      {isOther ? (
        <TextInput
          autoComplete="off"
          label="What happened"
          value={otherReason}
          onChange={setOtherReason}
          description="Required for Other."
        />
      ) : null}
      <TextInput
        autoComplete="off"
        label="Refund reference"
        value={reference}
        onChange={setReference}
        isOptional
      />
      <Button
        label="Record refund"
        variant="secondary"
        isDisabled={reason.length === 0}
        onClick={() => {
          void refundPayment({
            paymentId,
            amount,
            reason,
            reference,
          }).then((result) => {
            setMessage(result.error ?? "Refund recorded.");
          });
        }}
      />
      {message ? <Text>{message}</Text> : null}
    </SectionCard>
  );
}
