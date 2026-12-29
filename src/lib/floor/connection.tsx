"use client";

import {
  createContext,
  useContext,
  useEffect,
  useRef,
  useState,
  useSyncExternalStore,
  type ReactNode,
} from "react";
import { SIGN_OUT_EVENT } from "@/lib/auth/sign-out-client";
import { subscribeLiveTopic, type LiveStatus } from "@/lib/live/client";

/**
 * "connecting" is the first connection after a page load. It shows no
 * banner, so pages do not flash "Reconnecting" while live updates start.
 */
export type LiveState = "connecting" | "live" | "reconnecting" | "offline";

/** How long the first connection may take before the banner shows. */
const FIRST_CONNECT_GRACE_MS = 8000;

/** On the desktop till its server knows better than the browser. */
const ON_TILL = process.env.NEXT_PUBLIC_DATA_API_PROXY === "1";
const TILL_POLL_MS = 10_000;
const TILL_POLL_OFFLINE_MS = 4_000;

/** A failed attempt during the first connection stays "connecting". */
function keepConnecting(current: LiveState): LiveState {
  return current === "connecting" ? "connecting" : "reconnecting";
}

export interface FloorLiveContextValue {
  state: LiveState;
  isOffline: boolean;
  /** On an offline till: when its data was last checked online. */
  lastSynced: string | null;
  justReconnected: boolean;
  tick: number;
  retryTick: number;
  restaurantId: string;
}

const FloorLiveContext = createContext<FloorLiveContextValue>({
  state: "connecting",
  isOffline: false,
  lastSynced: null,
  justReconnected: false,
  tick: 0,
  retryTick: 0,
  restaurantId: "",
});

function subscribeNetwork(callback: () => void) {
  window.addEventListener("online", callback);
  window.addEventListener("offline", callback);
  return () => {
    window.removeEventListener("online", callback);
    window.removeEventListener("offline", callback);
  };
}

function getOnlineSnapshot() {
  return navigator.onLine;
}

function getOnlineServerSnapshot() {
  return true;
}

export function useFloorLive() {
  return useContext(FloorLiveContext);
}

export function FloorLiveProvider({
  restaurantId,
  startsOffline = false,
  children,
}: {
  restaurantId: string;
  /** The page was made from the till's saved data. */
  startsOffline?: boolean;
  children: ReactNode;
}) {
  const [tillOffline, setTillOffline] = useState(startsOffline);
  const [lastSynced, setLastSynced] = useState<string | null>(null);
  const onLine = useSyncExternalStore(
    subscribeNetwork,
    getOnlineSnapshot,
    getOnlineServerSnapshot,
  );
  const [state, setState] = useState<LiveState>("connecting");
  const [tick, setTick] = useState(0);
  const [retryTick, setRetryTick] = useState(0);
  const [justReconnected, setJustReconnected] = useState(false);
  const wasOfflineRef = useRef(startsOffline);

  useEffect(() => {
    let stopped = false;
    let unsubscribe: (() => void) | null = null;
    let status: LiveStatus = "connecting";
    let backOnlineTimer: ReturnType<typeof setTimeout> | undefined;
    const firstConnect = setTimeout(() => {
      setState((current) =>
        current === "connecting" ? "reconnecting" : current,
      );
    }, FIRST_CONNECT_GRACE_MS);

    const bump = () => setTick((value) => value + 1);

    const markBackOnline = () => {
      if (!wasOfflineRef.current) {
        return;
      }
      wasOfflineRef.current = false;
      setJustReconnected(true);
      setRetryTick((value) => value + 1);
      clearTimeout(backOnlineTimer);
      backOnlineTimer = setTimeout(() => {
        if (!stopped) {
          setJustReconnected(false);
        }
      }, 5000);
    };

    const onStatus = (next: LiveStatus) => {
      if (stopped || next === status) {
        return;
      }
      status = next;
      if (!navigator.onLine) {
        wasOfflineRef.current = true;
        setState("offline");
        return;
      }
      if (next === "live") {
        setState("live");
        markBackOnline();
        bump();
        return;
      }
      setState(keepConnecting);
    };

    const closeSubscription = () => {
      unsubscribe?.();
      unsubscribe = null;
      status = "connecting";
    };

    const subscribe = () => {
      if (stopped || !navigator.onLine) {
        return;
      }
      closeSubscription();
      unsubscribe = subscribeLiveTopic("floor", { onChange: bump, onStatus });
    };

    const onOnline = () => {
      setState("reconnecting");
      markBackOnline();
      subscribe();
    };
    const onOffline = () => {
      wasOfflineRef.current = true;
      closeSubscription();
      clearTimeout(backOnlineTimer);
      setJustReconnected(false);
      setState("offline");
    };
    const onVisible = () => {
      if (
        document.visibilityState === "visible" &&
        navigator.onLine &&
        status !== "live"
      ) {
        subscribe();
      }
    };
    const onSignOut = () => {
      closeSubscription();
      stopped = true;
      clearTimeout(backOnlineTimer);
    };

    if (navigator.onLine) {
      subscribe();
    } else {
      wasOfflineRef.current = true;
    }
    window.addEventListener("online", onOnline);
    window.addEventListener("offline", onOffline);
    window.addEventListener(SIGN_OUT_EVENT, onSignOut);
    document.addEventListener("visibilitychange", onVisible);

    return () => {
      closeSubscription();
      stopped = true;
      clearTimeout(backOnlineTimer);
      clearTimeout(firstConnect);
      window.removeEventListener("online", onOnline);
      window.removeEventListener("offline", onOffline);
      window.removeEventListener(SIGN_OUT_EVENT, onSignOut);
      document.removeEventListener("visibilitychange", onVisible);
    };
  }, [restaurantId]);

  // Windows says "online" whenever there is a router. The till's server has
  // tried to reach Neon, so its answer drives the same switches.
  const tillOfflineRef = useRef(startsOffline);
  useEffect(() => {
    if (!ON_TILL) {
      return;
    }
    let stopped = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const ask = async () => {
      try {
        const response = await fetch("/api/till", { cache: "no-store" });
        if (response.ok && !stopped) {
          const next = (await response.json()) as {
            offline: boolean;
            lastSynced: string | null;
          };
          setLastSynced(next.lastSynced);
          if (next.offline !== tillOfflineRef.current) {
            tillOfflineRef.current = next.offline;
            setTillOffline(next.offline);
            window.dispatchEvent(
              new Event(next.offline ? "offline" : "online"),
            );
          }
        }
      } catch {
        // The local server is restarting: ask again.
      }
      if (!stopped) {
        timer = setTimeout(
          () => void ask(),
          tillOfflineRef.current ? TILL_POLL_OFFLINE_MS : TILL_POLL_MS,
        );
      }
    };
    timer = setTimeout(() => void ask(), 0);
    return () => {
      stopped = true;
      clearTimeout(timer);
    };
  }, []);

  const isOffline = !onLine || tillOffline || state === "offline";
  const effectiveState: LiveState = isOffline ? "offline" : state;

  return (
    <FloorLiveContext.Provider
      value={{
        state: effectiveState,
        isOffline,
        lastSynced,
        justReconnected: !isOffline && justReconnected,
        tick,
        retryTick,
        restaurantId,
      }}
    >
      {children}
    </FloorLiveContext.Provider>
  );
}
