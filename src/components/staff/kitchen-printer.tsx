"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { HStack } from "@astryxdesign/core/Stack";
import Link from "next/link";
import { useCallback, useEffect, useRef, useState } from "react";

import { subscribeLiveTopic } from "@/lib/live/client";
import { runKotQueue } from "@/lib/pos/kitchen-printer-client";
import type { KotQueueStatus, KotRequest } from "@/lib/pos/kot-queue";

const POLL_MS = 10_000;
const LATE_SECONDS = 60;

/**
 * Keeps the till's KOT queue moving from every staff page, and says when a
 * KOT is not getting through. It never blocks an order or a payment.
 */
export function KitchenPrinter({
  canChoose,
}: {
  /** The owner chooses the printer in Settings; others are told to ask. */
  canChoose: boolean;
}) {
  const [status, setStatus] = useState<KotQueueStatus | null>(null);
  const [isRetrying, setIsRetrying] = useState(false);
  const running = useRef(false);

  const run = useCallback(async (request: KotRequest = {}) => {
    const isPlain = !request.onBillPrinter && !request.reprint;
    if (running.current && isPlain) {
      return;
    }
    running.current = true;
    try {
      const next = await runKotQueue(request);
      if (next) {
        setStatus(next);
      }
    } finally {
      running.current = false;
    }
  }, []);

  useEffect(() => {
    const first = window.setTimeout(() => void run(), 0);
    const timer = window.setInterval(() => void run(), POLL_MS);
    const unsubscribe = subscribeLiveTopic("kitchen", {
      onChange: () => void run(),
    });
    return () => {
      window.clearTimeout(first);
      window.clearInterval(timer);
      unsubscribe();
    };
  }, [run]);

  // With no kitchen printer there is nothing to wait for: ask at once.
  const isUnset = status?.state === "unset";
  const late = (status?.waiting ?? []).filter(
    (kot) => isUnset || kot.ageSeconds >= LATE_SECONDS,
  );
  if (!status || (late.length === 0 && !isUnset)) {
    return null;
  }

  const retry = (request: KotRequest) => {
    setIsRetrying(true);
    void run(request).finally(() => setIsRetrying(false));
  };

  return (
    <Banner
      status="error"
      container="section"
      collapsible={false}
      title={
        isUnset && late.length === 0
          ? "A cancelled KOT is waiting: no kitchen printer is chosen"
          : late.length === 1
            ? `KOT ${late[0]?.kotNo} has not printed in the kitchen`
            : `${late.length} KOTs have not printed in the kitchen: ${late
                .map((kot) => kot.kotNo)
                .join(", ")}`
      }
      description={status.message ?? "Trying again."}
      endContent={
        <HStack gap={2} wrap="wrap">
          {isUnset ? (
            canChoose ? (
              <Button
                label="Choose kitchen printer"
                size="sm"
                as={Link}
                href="/admin/restaurant"
              />
            ) : null
          ) : (
            <Button
              label="Try again"
              size="sm"
              isLoading={isRetrying}
              onClick={() => retry({})}
            />
          )}
          <Button
            label="Print on bill printer"
            size="sm"
            isDisabled={isRetrying}
            onClick={() => retry({ onBillPrinter: true })}
          />
        </HStack>
      }
    />
  );
}
