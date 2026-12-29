"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useRouter } from "next/navigation";
import { useEffect, useState, useTransition, type ReactNode } from "react";

import { SectionCard } from "@/components/staff/section-card";
import { keepOwnerAreaOpen, unlockOwnerArea } from "@/lib/auth/owner-actions";
import { OWNER_IDLE_MS, OWNER_RENEW_MS } from "@/lib/auth/owner-times";

/** Shown instead of an owner screen that has not been used for a while. */
export function OwnerUnlock() {
  const router = useRouter();
  const [password, setPassword] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [isChecking, start] = useTransition();

  function unlock() {
    start(async () => {
      const result = await unlockOwnerArea({ password }).catch(() => ({
        error: "No internet. Try again.",
      }));
      setPassword("");
      setError(result.error);
      if (result.error === null) {
        router.refresh();
      }
    });
  }

  return (
    <SectionCard title="Enter your password">
      <VStack gap={3}>
        <Text>
          This screen is for the owner and has not been used for a while. Your
          sign-in and the orders on this computer are not affected.
        </Text>
        {error ? (
          <Banner status="error" title={error} collapsible={false} />
        ) : null}
        <TextInput
          label="Owner password"
          type="password"
          autoComplete="current-password"
          value={password}
          onChange={setPassword}
          onKeyDown={(event) => {
            if (event.key === "Enter" && !isChecking) {
              event.preventDefault();
              unlock();
            }
          }}
        />
        <HStack>
          <Button label="Open" isLoading={isChecking} onClick={unlock} />
        </HStack>
      </VStack>
    </SectionCard>
  );
}

/**
 * Keeps an owner screen open while it is used, and closes it after
 * OWNER_IDLE_MS without a key press, click or scroll.
 */
export function OwnerArea({ children }: { children: ReactNode }) {
  const router = useRouter();

  useEffect(() => {
    let usedAt = Date.now();
    let renewedAt = 0;
    const renew = () => {
      renewedAt = Date.now();
      // Offline: the server's own time limit still applies.
      void keepOwnerAreaOpen().catch(() => false);
    };
    const onUse = () => {
      usedAt = Date.now();
      if (usedAt - renewedAt >= OWNER_RENEW_MS) {
        renew();
      }
    };
    const events = ["pointerdown", "keydown", "wheel"] as const;
    for (const name of events) {
      window.addEventListener(name, onUse, { passive: true });
    }
    renew();
    const timer = window.setInterval(() => {
      if (Date.now() - usedAt >= OWNER_IDLE_MS) {
        // The server decides, and then shows the password screen instead of this
        // one. Until it does, ask again at every tick.
        router.refresh();
      }
    }, 15_000);
    return () => {
      window.clearInterval(timer);
      for (const name of events) {
        window.removeEventListener(name, onUse);
      }
    };
  }, [router]);

  return children;
}
