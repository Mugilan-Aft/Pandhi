"use client";

import { Button } from "@astryxdesign/core/Button";
import { VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import { useState } from "react";

import { sendBillOnWhatsApp } from "@/integrations/messaging/actions";

export function SendBillLink({ billId }: { billId: string }) {
  const [message, setMessage] = useState<string | null>(null);
  return (
    <VStack gap={2}>
      <Button
        label="Send WhatsApp bill"
        variant="secondary"
        onClick={() => {
          void sendBillOnWhatsApp(billId).then((result) => {
            setMessage(result.error ?? "Queued the bill template.");
          });
        }}
      />
      {message ? <Text>{message}</Text> : null}
    </VStack>
  );
}
