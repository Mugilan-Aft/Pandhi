"use client";

import {
  createRealtimeClient,
  type MaterializedLiveQuerySubscription,
  type RealtimeClient,
  type SealedLiveQuery,
} from "@neon/realtime/client";

import { getPublicEnv } from "@/lib/env";
import type { LiveTickRow, LiveTopic } from "@/lib/live/topics";

let client: RealtimeClient | null = null;

function realtimeClient(): RealtimeClient {
  client ??= createRealtimeClient({
    url: getPublicEnv().NEXT_PUBLIC_NEON_REALTIME_URL,
  });
  return client;
}

/** Closes the shared Realtime connection, for sign-out. */
export function closeLiveClient(): void {
  client?.close();
  client = null;
}

class SignedOutError extends Error {}

async function fetchSealed(
  topic: LiveTopic,
): Promise<SealedLiveQuery<LiveTickRow>> {
  const response = await fetch("/api/live", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ topic }),
    credentials: "same-origin",
    cache: "no-store",
  });
  if (response.status === 401) {
    throw new SignedOutError("Signed out");
  }
  if (!response.ok) {
    throw new Error(`Live updates unavailable (${response.status})`);
  }
  return (await response.json()) as SealedLiveQuery<LiveTickRow>;
}

/** "live": changes are streaming. "connecting": not yet, or reconnecting. */
export type LiveStatus = "connecting" | "live" | "failed";

export type LiveHandlers = {
  /** A committed change touched the topic. */
  onChange: () => void;
  /** Connection state changes. Optional. */
  onStatus?: (status: LiveStatus) => void;
};

const RENEW_BEFORE_MS = 30_000;
const RETRY_MS = 1_500;

/** How often the change counter is read while the websocket is down. */
export const LIVE_POLL_MS = 15_000;

async function fetchVersion(topic: LiveTopic): Promise<string | null> {
  try {
    const response = await fetch(`/api/live?topic=${topic}`, {
      credentials: "same-origin",
      cache: "no-store",
    });
    if (!response.ok) {
      return null;
    }
    const body = (await response.json()) as { version?: unknown };
    return typeof body.version === "string" ? body.version : null;
  } catch {
    return null;
  }
}

/**
 * Subscribes to a topic's change counter through Neon Realtime and calls
 * `onChange` each time it moves. Renews the sealed query before it expires
 * and starts again after an error. While the websocket is down it reads the
 * counter every LIVE_POLL_MS instead, so other devices' changes still
 * arrive, only later. Returns the unsubscribe function.
 */
export function subscribeLiveTopic(
  topic: LiveTopic,
  handlers: LiveHandlers,
): () => void {
  let stopped = false;
  let subscription: MaterializedLiveQuerySubscription<LiveTickRow> | null =
    null;
  let renewTimer: ReturnType<typeof setTimeout> | undefined;
  let retryTimer: ReturnType<typeof setTimeout> | undefined;
  let lastVersion: string | undefined;
  let failures = 0;
  let isLive = false;

  const report = (status: LiveStatus) => {
    isLive = status === "live";
    if (!stopped) {
      handlers.onStatus?.(status);
    }
  };

  const seen = (version: string) => {
    if (lastVersion !== undefined && version !== lastVersion) {
      handlers.onChange();
    }
    lastVersion = version;
  };

  const pollTimer = setInterval(() => {
    if (stopped || isLive) {
      return;
    }
    void fetchVersion(topic).then((version) => {
      if (version !== null && !stopped && !isLive) {
        seen(version);
      }
    });
  }, LIVE_POLL_MS);

  const scheduleRenew = (sealed: SealedLiveQuery<LiveTickRow>) => {
    clearTimeout(renewTimer);
    const wait = Math.max(
      5_000,
      sealed.expiresAt - Date.now() - RENEW_BEFORE_MS,
    );
    renewTimer = setTimeout(() => {
      void fetchSealed(topic)
        .then(async (next) => {
          if (stopped || !subscription) {
            return;
          }
          await subscription.renew(next);
          scheduleRenew(next);
        })
        .catch((error: unknown) => {
          if (error instanceof SignedOutError) {
            stop();
            report("failed");
            return;
          }
          restart();
        });
    }, wait);
  };

  const restart = () => {
    if (stopped) {
      return;
    }
    subscription?.unsubscribe();
    subscription = null;
    clearTimeout(renewTimer);
    clearTimeout(retryTimer);
    failures += 1;
    // After repeated failures the shared socket itself may be broken.
    if (failures % 3 === 0) {
      closeLiveClient();
    }
    report("connecting");
    retryTimer = setTimeout(start, RETRY_MS);
  };

  const start = () => {
    if (stopped) {
      return;
    }
    void fetchSealed(topic)
      .then((sealed) => {
        if (stopped) {
          return;
        }
        const current = realtimeClient().subscribe(sealed);
        subscription = current;
        current.onChange((snapshot) => {
          if (stopped || subscription !== current) {
            return;
          }
          if (snapshot.status === "error") {
            restart();
            return;
          }
          if (snapshot.status === "live") {
            failures = 0;
            report("live");
          } else if (snapshot.status === "connecting") {
            report("connecting");
          }
          if (snapshot.data === undefined) {
            return;
          }
          seen(snapshot.data[0]?.version ?? "0");
        });
        scheduleRenew(sealed);
      })
      .catch((error: unknown) => {
        if (error instanceof SignedOutError) {
          report("failed");
          return;
        }
        restart();
      });
  };

  function stop() {
    stopped = true;
    clearInterval(pollTimer);
    clearTimeout(renewTimer);
    clearTimeout(retryTimer);
    subscription?.unsubscribe();
    subscription = null;
  }

  report("connecting");
  start();
  return stop;
}
