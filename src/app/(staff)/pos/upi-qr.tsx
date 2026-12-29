"use client";

import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";
import { useEffect, useState } from "react";
import QRCode from "qrcode";

import { upiPayLink } from "@/lib/payments/upi-link";

export function UpiQr({
  vpa,
  payeeName,
  amountPaise,
  billNo,
  label,
  size = 240,
}: {
  vpa: string;
  payeeName: string;
  amountPaise: number;
  billNo: string;
  label: string;
  size?: number;
}) {
  const link = upiPayLink({ vpa, payeeName, amountPaise, billNo });
  const [src, setSrc] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    void QRCode.toDataURL(link, { margin: 1, width: size }).then((url) => {
      if (!cancelled) {
        setSrc(url);
      }
    });
    return () => {
      cancelled = true;
    };
  }, [link, size]);

  return (
    <VStack gap={2}>
      <Text>
        {label}. Ask the guest to pay {link}. Check the merchant app or the
        soundbox before you confirm. The printed QR at the counter is the
        fallback.
      </Text>
      {src ? (
        <img
          src={src}
          alt={`${label} for ${billNo}`}
          width={size}
          height={size}
        />
      ) : null}
    </VStack>
  );
}
