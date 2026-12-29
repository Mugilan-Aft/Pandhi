/**
 * Whether the till can reach Neon, tested by connecting to it. Windows says
 * "online" as long as there is a router, so that is not enough.
 */

export type Reachability = {
  /** The current answer. Waits only when a fresh "yes" is needed. */
  isOffline(): Promise<boolean>;
  /** A request has just failed to connect: check again now. */
  recheck(): Promise<boolean>;
};

const ONLINE_FOR_MS = 10_000;
const OFFLINE_RETRY_MS = 4_000;

export function createReachability(
  /** True when a connection to Neon could be opened. */
  probe: () => Promise<boolean>,
  now: () => number = Date.now,
): Reachability {
  let offline = false;
  let checkedAt = Number.NEGATIVE_INFINITY;
  let running: Promise<boolean> | null = null;

  const check = (): Promise<boolean> => {
    running ??= probe()
      .catch(() => false)
      // One dropped packet is not an outage: ask twice before saying so.
      .then((ok) => ok || (offline ? false : probe().catch(() => false)))
      .then((ok) => {
        offline = !ok;
        checkedAt = now();
        return offline;
      })
      .finally(() => {
        running = null;
      });
    return running;
  };

  return {
    isOffline() {
      const age = now() - checkedAt;
      if (!offline) {
        return age < ONLINE_FOR_MS ? Promise.resolve(false) : check();
      }
      // Offline pages must open at once; look again in the background.
      if (age >= OFFLINE_RETRY_MS) {
        void check();
      }
      return Promise.resolve(true);
    },
    recheck: check,
  };
}
