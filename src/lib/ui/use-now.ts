"use client";

import { useSyncExternalStore } from "react";

import { nowStore } from "@/lib/ui/now-store";

/** The current time in ms, ticking each second; null until hydrated. */
export function useNow(): number | null {
  return useSyncExternalStore<number | null>(
    nowStore.subscribe,
    nowStore.getSnapshot,
    nowStore.getServerSnapshot,
  );
}
