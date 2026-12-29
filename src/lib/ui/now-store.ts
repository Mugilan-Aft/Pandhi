/**
 * One shared one-second clock for useSyncExternalStore.
 *
 * The server snapshot is null, so a component renders the same thing on the
 * server and in the first client render (no hydration mismatch), then
 * shows the live time. The interval runs only while something listens.
 */
let current = 0;
let timer: ReturnType<typeof setInterval> | undefined;
const listeners = new Set<() => void>();

function subscribe(listener: () => void): () => void {
  listeners.add(listener);
  if (timer === undefined) {
    current = Date.now();
    timer = setInterval(() => {
      current = Date.now();
      for (const notify of listeners) {
        notify();
      }
    }, 1000);
  }
  return () => {
    listeners.delete(listener);
    if (listeners.size === 0 && timer !== undefined) {
      clearInterval(timer);
      timer = undefined;
    }
  };
}

function getSnapshot(): number {
  if (current === 0) {
    current = Date.now();
  }
  return current;
}

function getServerSnapshot(): number | null {
  return null;
}

export const nowStore = { subscribe, getSnapshot, getServerSnapshot };
