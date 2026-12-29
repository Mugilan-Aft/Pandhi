"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { Center } from "@astryxdesign/core/Center";
import { Link } from "@astryxdesign/core/Link";
import { VStack } from "@astryxdesign/core/Stack";
import { useEffect, useState } from "react";

/** Retries a few times on its own before leaving it to the cashier. */
const AUTO_RETRIES = 6;
const RETRY_MS = 5000;

/**
 * Shown when a page could not load, most often because Neon Auth or the
 * database could not be reached for a moment. The cashier stays signed in.
 * `retry` fetches the page from the server again (a plain reset would only
 * re-render what already failed).
 */
export function Reconnecting({ retry }: { retry: () => void }) {
  const [tries, setTries] = useState(0);

  useEffect(() => {
    if (tries >= AUTO_RETRIES) {
      return;
    }
    const timer = window.setTimeout(() => {
      setTries((count) => count + 1);
      retry();
    }, RETRY_MS);
    return () => window.clearTimeout(timer);
  }, [tries, retry]);

  const isRetrying = tries < AUTO_RETRIES;
  return (
    <Center axis="both" padding={6}>
      <VStack gap={3}>
        <Banner
          status="warning"
          title={
            isRetrying
              ? "Reconnecting... You are still signed in."
              : "The page could not be loaded."
          }
          description={
            isRetrying
              ? "The server could not be reached for a moment. Trying again."
              : "Check the internet connection, then try again."
          }
          collapsible={false}
        />
        <Button
          label="Try again"
          variant="primary"
          onClick={() => {
            setTries(0);
            retry();
          }}
        />
        {process.env.NEXT_PUBLIC_DATA_API_PROXY === "1" ? (
          <Link href="/connection">Check this PC&apos;s connection</Link>
        ) : null}
      </VStack>
    </Center>
  );
}
