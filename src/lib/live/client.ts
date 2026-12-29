"use client";

import type { RealtimeChannel } from "@supabase/supabase-js";

import { createClient } from "@/lib/db/client";
import type { LiveTopic } from "@/lib/live/topics";

/** Closes all active Supabase Realtime channels, for sign-out. */
export function closeLiveClient(): void {
  try {
    void createClient().removeAllChannels();
  } catch {
    // Ignore when env is not configured in tests.
  }
}

/** "live": changes are streaming. "connecting": not yet, or reconnecting. */
export type LiveStatus = "connecting" | "live" | "failed";

export type LiveHandlers = {
  /** A committed change touched the topic. */
  onChange: () => void;
  /** Connection state changes. Optional. */
  onStatus?: (status: LiveStatus) => void;
};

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
 * Subscribes to a topic's change counter through Supabase Realtime (`live_ticks`
 * postgres_changes) and calls `onChange` each time it updates. Falls back to
 * polling `/api/live` while the websocket is connecting or disconnected.
 */
export function subscribeLiveTopic(
  topic: LiveTopic,
  handlers: LiveHandlers,
): () => void {
  let stopped = false;
  let channel: RealtimeChannel | null = null;
  let pollTimer: ReturnType<typeof setInterval> | undefined;
  let lastVersion: string | undefined;

  handlers.onStatus?.("connecting");

  const checkPoll = async () => {
    if (stopped) {
      return;
    }
    const version = await fetchVersion(topic);
    if (stopped || version === null) {
      return;
    }
    if (lastVersion !== undefined && version !== lastVersion) {
      handlers.onChange();
    }
    lastVersion = version;
  };

  void checkPoll();
  pollTimer = setInterval(() => {
    void checkPoll();
  }, LIVE_POLL_MS);

  try {
    const supabase = createClient();
    channel = supabase
      .channel(`live_ticks:${topic}:${Math.random().toString(36).slice(2)}`)
      .on(
        "postgres_changes",
        {
          event: "*",
          schema: "public",
          table: "live_ticks",
          filter: `topic=eq.${topic}`,
        },
        (payload) => {
          if (stopped) {
            return;
          }
          const next = (payload.new as { version?: unknown } | null)?.version;
          if (next !== undefined && next !== null) {
            lastVersion = String(next);
          }
          handlers.onChange();
        },
      )
      .subscribe((status) => {
        if (stopped) {
          return;
        }
        if (status === "SUBSCRIBED") {
          handlers.onStatus?.("live");
        } else if (status === "CHANNEL_ERROR" || status === "TIMED_OUT") {
          handlers.onStatus?.("connecting");
        }
      });
  } catch {
    handlers.onStatus?.("failed");
  }

  return () => {
    stopped = true;
    if (pollTimer) {
      clearInterval(pollTimer);
    }
    if (channel) {
      void createClient().removeChannel(channel);
      channel = null;
    }
  };
}
