"use client";

import { Button } from "@astryxdesign/core/Button";
import { Banner } from "@astryxdesign/core/Banner";
import { VStack } from "@astryxdesign/core/Stack";
import { useState, useTransition } from "react";

import { customerServiceRequest } from "@/lib/customer/actions";

export function RequestBill({ token }: { token: string }) {
  const [message, setMessage] = useState<string | null>(null);
  const [isPending, startTransition] = useTransition();

  return (
    <VStack gap={3}>
      {message ? (
        <Banner
          status={message === "Bill requested." ? "success" : "error"}
          title={message}
          collapsible={false}
        />
      ) : null}
      <Button
        label="Request bill"
        isDisabled={isPending}
        onClick={() => {
          setMessage(null);
          startTransition(async () => {
            const result = await customerServiceRequest(token, "request_bill");
            setMessage(result.error ?? "Bill requested.");
          });
        }}
      />
    </VStack>
  );
}
