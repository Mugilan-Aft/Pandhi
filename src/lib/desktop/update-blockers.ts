import { useEffect, useState, useSyncExternalStore } from "react";

import type { UpdateBlocker } from "@/lib/desktop/update-policy";

/**
 * Work in progress that an update would cut off (docs/desktop-updates.md).
 * Screens mark it while it lasts; the update dialog reads it. Counts, so two
 * prints at once both have to finish.
 */
const counts = new Map<Exclude<UpdateBlocker, "cart">, number>();
const listeners = new Set<() => void>();
let snapshot: readonly UpdateBlocker[] = [];

function publish() {
  snapshot = [...counts.entries()]
    .filter(([, count]) => count > 0)
    .map(([blocker]) => blocker);
  for (const listener of listeners) {
    listener();
  }
}

/** Marks work as started; call the returned function when it ends. */
export function beginBlocking(
  blocker: Exclude<UpdateBlocker, "cart">,
): () => void {
  counts.set(blocker, (counts.get(blocker) ?? 0) + 1);
  publish();
  let ended = false;
  return () => {
    if (ended) {
      return;
    }
    ended = true;
    counts.set(blocker, Math.max(0, (counts.get(blocker) ?? 1) - 1));
    publish();
  };
}

/** Runs `work` while marked as `blocker`. */
export async function whileBlocking<T>(
  blocker: Exclude<UpdateBlocker, "cart">,
  work: () => Promise<T>,
): Promise<T> {
  const end = beginBlocking(blocker);
  try {
    return await work();
  } finally {
    end();
  }
}

/** Marks `blocker` while `active` is true, for as long as the caller is mounted. */
export function useBlockingWhile(
  blocker: Exclude<UpdateBlocker, "cart">,
  active: boolean,
) {
  useEffect(
    () => (active ? beginBlocking(blocker) : undefined),
    [blocker, active],
  );
}

/** The blockers active right now, for a last check before installing. */
export function currentBlockers(): readonly UpdateBlocker[] {
  return snapshot;
}

function subscribe(listener: () => void) {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

const emptyBlockers: readonly UpdateBlocker[] = [];

export function useActiveBlockers(): readonly UpdateBlocker[] {
  return useSyncExternalStore(
    subscribe,
    () => snapshot,
    () => emptyBlockers,
  );
}

/**
 * Blockers that have lasted `holdMs`, for display: the KOT queue runs every
 * few seconds and usually ends at once, which must not flicker the dialog.
 * Check `currentBlockers()` again before acting.
 */
export function useSettledBlockers(holdMs = 400): readonly UpdateBlocker[] {
  const active = useActiveBlockers();
  const [settled, setSettled] =
    useState<readonly UpdateBlocker[]>(emptyBlockers);
  useEffect(() => {
    const timer = setTimeout(
      () => setSettled(active),
      active.length >= settled.length ? holdMs : 0,
    );
    return () => clearTimeout(timer);
  }, [active, settled.length, holdMs]);
  return active.length === 0
    ? emptyBlockers
    : settled.filter((b) => active.includes(b));
}
