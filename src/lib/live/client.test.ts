import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

type Snapshot = { status: string; data?: { version: string }[] };

const socket = vi.hoisted(() => ({
  listeners: [] as ((snapshot: Snapshot) => void)[],
}));

vi.mock("@/lib/env", () => ({
  getPublicEnv: () => ({ NEXT_PUBLIC_NEON_REALTIME_URL: "wss://rt.test" }),
}));
vi.mock("@neon/realtime/client", () => ({
  createRealtimeClient: () => ({
    close: () => {},
    subscribe: () => ({
      onChange: (listener: (snapshot: Snapshot) => void) =>
        socket.listeners.push(listener),
      renew: async () => {},
      unsubscribe: () => {},
    }),
  }),
}));

const { LIVE_POLL_MS, subscribeLiveTopic } = await import("@/lib/live/client");

describe("live updates without a websocket", () => {
  let version = "1";
  let polls = 0;

  beforeEach(() => {
    vi.useFakeTimers();
    socket.listeners = [];
    version = "1";
    polls = 0;
    vi.stubGlobal(
      "fetch",
      vi.fn(async (_url: string, init?: RequestInit) => {
        if (init?.method === "POST") {
          return Response.json({ expiresAt: Date.now() + 3_600_000 });
        }
        polls += 1;
        return Response.json({ version });
      }),
    );
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllGlobals();
  });

  it("polls the change counter until the socket is live", async () => {
    const onChange = vi.fn();
    const stop = subscribeLiveTopic("kitchen", { onChange });
    await vi.advanceTimersByTimeAsync(LIVE_POLL_MS);
    expect(polls).toBe(1);
    expect(onChange).not.toHaveBeenCalled();

    version = "2";
    await vi.advanceTimersByTimeAsync(LIVE_POLL_MS);
    expect(onChange).toHaveBeenCalledTimes(1);

    // The socket comes up with the version already seen: no double refresh,
    // and no more polling.
    socket.listeners[0]?.({ status: "live", data: [{ version: "2" }] });
    const before = polls;
    await vi.advanceTimersByTimeAsync(LIVE_POLL_MS * 3);
    expect(polls).toBe(before);
    expect(onChange).toHaveBeenCalledTimes(1);

    stop();
    await vi.advanceTimersByTimeAsync(LIVE_POLL_MS * 3);
    expect(polls).toBe(before);
  });
});
