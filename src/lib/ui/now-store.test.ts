import { afterEach, describe, expect, it, vi } from "vitest";

import { nowStore } from "@/lib/ui/now-store";

afterEach(() => {
  vi.useRealTimers();
});

describe("nowStore", () => {
  it("has no time on the server, so server and first client render match", () => {
    expect(nowStore.getServerSnapshot()).toBeNull();
  });

  it("ticks every second while someone is listening, then stops", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-12-02T10:00:00Z"));
    const seen: number[] = [];
    const stop = nowStore.subscribe(() => seen.push(nowStore.getSnapshot()));
    const first = nowStore.getSnapshot();
    expect(first).toBe(Date.parse("2026-12-02T10:00:00Z"));
    // The same value until the next tick (React requires a stable snapshot).
    expect(nowStore.getSnapshot()).toBe(first);
    vi.advanceTimersByTime(2000);
    expect(seen).toEqual([first + 1000, first + 2000]);
    stop();
    vi.advanceTimersByTime(5000);
    expect(seen).toHaveLength(2);
  });
});
