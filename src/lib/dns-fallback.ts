import dns from "node:dns";
import fs from "node:fs";
import net from "node:net";

/**
 * For a machine whose DNS cannot resolve the Neon hosts (it times out on
 * *.neon.tech while public resolvers answer, or UDP port 53 is blocked).
 * With DNS_FALLBACK_SERVERS set, a failed or slow lookup is retried in
 * tiers:
 *
 *  1. the listed resolvers over UDP 53;
 *  2. DNS-over-HTTPS on port 443 at IP-literal URLs, so it needs no DNS of
 *     its own and cannot recurse into this lookup;
 *  3. the last addresses that worked for the host, kept in memory and, for
 *     the Neon hosts, in a file (DNS_LAST_GOOD_FILE) for up to 30 days.
 *
 * The desktop shell sets DNS_FALLBACK_SERVERS by default ("off" disables
 * it). Unset, as on Vercel, nothing changes.
 */

type LookupAddress = { address: string; family: number };
type LookupCallback = (
  error: NodeJS.ErrnoException | null,
  address?: string | LookupAddress[],
  family?: number,
) => void;
type LookupOptions = { family?: number | string; all?: boolean };
type LookupFn = (
  hostname: string,
  options: LookupOptions,
  callback: LookupCallback,
) => void;
export type Resolve4 = (
  hostname: string,
  callback: (error: Error | null, addresses: string[]) => void,
) => void;
type Log = (message: string) => void;

/**
 * Lookup failures worth asking another resolver about. Windows and filtering
 * routers report a broken resolver in many ways, not only ENOTFOUND.
 * EBLOCKED is ours: a Neon host answered with a non-public address.
 */
const RETRYABLE = new Set([
  "ENOTFOUND",
  "EAI_AGAIN",
  "EAI_FAIL",
  "EAI_NODATA",
  "ENODATA",
  "ESERVFAIL",
  "EREFUSED",
  "ECONNREFUSED",
  "ETIMEOUT",
  "ETIMEDOUT",
  "EBLOCKED",
]);

const NON_PUBLIC = new net.BlockList();
NON_PUBLIC.addSubnet("0.0.0.0", 8);
NON_PUBLIC.addSubnet("10.0.0.0", 8);
NON_PUBLIC.addSubnet("127.0.0.0", 8);
NON_PUBLIC.addSubnet("169.254.0.0", 16);
NON_PUBLIC.addSubnet("172.16.0.0", 12);
NON_PUBLIC.addSubnet("192.168.0.0", 16);
NON_PUBLIC.addAddress("::", "ipv6");
NON_PUBLIC.addAddress("::1", "ipv6");
NON_PUBLIC.addSubnet("fc00::", 7, "ipv6");
NON_PUBLIC.addSubnet("fe80::", 10, "ipv6");

/**
 * False for the addresses DNS filters answer with (0.0.0.0, loopback,
 * private, link-local). Neon's hosts never resolve to one of these.
 */
export function isPublicAddress(address: string): boolean {
  const mapped = /^::ffff:(\d+\.\d+\.\d+\.\d+)$/i.exec(address)?.[1];
  const plain = mapped ?? address;
  const family = net.isIP(plain);
  return (
    family !== 0 && !NON_PUBLIC.check(plain, family === 6 ? "ipv6" : "ipv4")
  );
}

/** "1.1.1.1, 8.8.8.8" -> ["1.1.1.1", "8.8.8.8"]; blank or "off" -> []. */
export function parseDnsServers(value: string | undefined): string[] {
  if ((value ?? "").trim().toLowerCase() === "off") {
    return [];
  }
  return (value ?? "")
    .split(",")
    .map((server) => server.trim())
    .filter((server) => /^[0-9a-f.:[\]]+$/i.test(server));
}

// ---------------------------------------------------------------------------
// Tier 2: DNS-over-HTTPS (JSON API) at IP-literal URLs. Both endpoints were
// checked to answer `application/dns-json` on port 443 with a certificate
// valid for the IP itself. Quad9 serves JSON only on port 5053, so it is not
// used.

export const DOH_ENDPOINTS: readonly ((host: string) => string)[] = [
  (host) => `https://1.1.1.1/dns-query?name=${encodeURIComponent(host)}&type=A`,
  (host) => `https://8.8.8.8/resolve?name=${encodeURIComponent(host)}&type=A`,
];

type DohAnswer = { Status?: unknown; Answer?: unknown };

/** IPv4 addresses from a DNS JSON answer (CNAME records skipped). */
export function addressesFromDohAnswer(body: unknown): string[] {
  const answer = (body ?? {}) as DohAnswer;
  if (answer.Status !== 0 || !Array.isArray(answer.Answer)) {
    return [];
  }
  return answer.Answer.flatMap((record: unknown) => {
    const { type, data } = (record ?? {}) as { type?: unknown; data?: unknown };
    return type === 1 && typeof data === "string" && net.isIPv4(data)
      ? [data]
      : [];
  });
}

export function dohResolve4(
  fetchFn: typeof fetch = fetch,
  endpoints: readonly ((host: string) => string)[] = DOH_ENDPOINTS,
  timeoutMs = 4000,
): Resolve4 {
  return (hostname, callback) => {
    void (async () => {
      let lastError: Error = new Error("DoH: no endpoint answered");
      for (const endpoint of endpoints) {
        try {
          const response = await fetchFn(endpoint(hostname), {
            headers: { accept: "application/dns-json" },
            cache: "no-store",
            signal: AbortSignal.timeout(timeoutMs),
          });
          if (!response.ok) {
            lastError = new Error(`DoH: HTTP ${response.status}`);
            continue;
          }
          const addresses = addressesFromDohAnswer(await response.json());
          if (addresses.length > 0) {
            callback(null, addresses);
            return;
          }
          lastError = Object.assign(new Error("DoH: no A record"), {
            code: "ENOTFOUND",
          });
        } catch (error) {
          lastError = error instanceof Error ? error : new Error(String(error));
        }
      }
      callback(lastError, []);
    })();
  };
}

/**
 * Asks each tier in turn until one answers. A network that blocks one tier
 * (UDP 53, typically) blocks it for every host, so the tier that last
 * answered is asked first next time; the others stay behind it.
 */
export function tieredResolve4(
  tiers: readonly { name: string; resolve4: Resolve4 }[],
  onSwitch?: (name: string) => void,
  accept: (hostname: string, address: string) => boolean = () => true,
): Resolve4 {
  let preferred = 0;
  return (hostname, callback) => {
    const order = tiers.map((_, index) => (preferred + index) % tiers.length);
    let lastError: Error | null = null;
    const attempt = (step: number) => {
      const index = order[step];
      if (index === undefined) {
        callback(lastError ?? new Error("no resolver answered"), []);
        return;
      }
      tiers[index].resolve4(hostname, (error, answered) => {
        // A filtered resolver answers, but with an address that is no use.
        const addresses = (answered ?? []).filter((address) =>
          accept(hostname, address),
        );
        if (!error && addresses.length > 0) {
          if (index !== preferred) {
            preferred = index;
            onSwitch?.(tiers[index].name);
          }
          callback(null, addresses);
          return;
        }
        lastError = error ?? new Error("empty answer");
        attempt(step + 1);
      });
    };
    attempt(0);
  };
}

/**
 * Hosts whose system answer resolved but did not work (a blocking page, a
 * stale record). The self-test moves them to DNS-over-HTTPS once that
 * answer has been proven to connect.
 */
export type HostOverrides = {
  has(hostname: string): boolean;
  add(hostname: string): void;
  resolve4: Resolve4;
};

export function createHostOverrides(resolve4: Resolve4): HostOverrides {
  const hosts = new Set<string>();
  return {
    has: (hostname) => hosts.has(hostname),
    add: (hostname) => void hosts.add(hostname),
    resolve4,
  };
}

// ---------------------------------------------------------------------------
// Tier 3: last-known-good addresses.

export type KnownAddresses = { addresses: string[]; savedAt: number };

export interface LastGoodStore {
  get(hostname: string): KnownAddresses | undefined;
  set(hostname: string, addresses: string[]): void;
}

export const LAST_GOOD_MAX_AGE_MS = 30 * 24 * 60 * 60 * 1000;

/** Rewrite the file at most this often when the addresses are unchanged. */
const REFRESH_SAVED_AT_MS = 60 * 60 * 1000;

export function memoryLastGood(now: () => number = Date.now): LastGoodStore {
  const known = new Map<string, KnownAddresses>();
  return {
    get: (hostname) => known.get(hostname),
    set: (hostname, addresses) =>
      known.set(hostname, { addresses, savedAt: now() }),
  };
}

type FileIo = {
  read(path: string): string | null;
  write(path: string, text: string): void;
};

const nodeFileIo: FileIo = {
  read(path) {
    try {
      return fs.readFileSync(path, "utf8");
    } catch {
      return null;
    }
  },
  write(path, text) {
    const temp = `${path}.tmp`;
    fs.writeFileSync(temp, text);
    fs.renameSync(temp, path);
  },
};

/** The JSON file: `{ version: 1, hosts: { [host]: { addresses, savedAt } } }`. */
export function parseLastGoodFile(
  text: string | null,
): Map<string, KnownAddresses> {
  const hosts = new Map<string, KnownAddresses>();
  if (!text) {
    return hosts;
  }
  try {
    const data = JSON.parse(text) as { version?: unknown; hosts?: unknown };
    if (data.version !== 1 || !data.hosts || typeof data.hosts !== "object") {
      return hosts;
    }
    for (const [host, entry] of Object.entries(data.hosts)) {
      const { addresses, savedAt } = (entry ?? {}) as {
        addresses?: unknown;
        savedAt?: unknown;
      };
      const time = typeof savedAt === "string" ? Date.parse(savedAt) : NaN;
      const v4 = Array.isArray(addresses)
        ? addresses.filter(
            (item): item is string =>
              typeof item === "string" && net.isIPv4(item),
          )
        : [];
      if (v4.length > 0 && Number.isFinite(time)) {
        hosts.set(host, { addresses: v4, savedAt: time });
      }
    }
  } catch {
    // A damaged file is treated as empty and rewritten on the next answer.
  }
  return hosts;
}

/**
 * Last-known-good addresses for every host in memory, and for
 * `persistHosts` (the Neon hosts) in a JSON file too, so a restart during
 * an outage still has them. Entries older than `maxAgeMs` are not used.
 */
export function fileLastGood(
  filePath: string,
  persistHosts: readonly string[],
  options: {
    now?: () => number;
    maxAgeMs?: number;
    io?: FileIo;
    log?: Log;
  } = {},
): LastGoodStore {
  const now = options.now ?? Date.now;
  const maxAgeMs = options.maxAgeMs ?? LAST_GOOD_MAX_AGE_MS;
  const io = options.io ?? nodeFileIo;
  const persist = new Set(persistHosts);
  const known = parseLastGoodFile(io.read(filePath));
  let writeFailed = false;

  const save = () => {
    const hosts: Record<string, { addresses: string[]; savedAt: string }> = {};
    for (const [host, entry] of known) {
      if (persist.has(host)) {
        hosts[host] = {
          addresses: entry.addresses,
          savedAt: new Date(entry.savedAt).toISOString(),
        };
      }
    }
    try {
      io.write(filePath, `${JSON.stringify({ version: 1, hosts }, null, 2)}\n`);
      writeFailed = false;
    } catch (error) {
      if (!writeFailed) {
        writeFailed = true;
        options.log?.(
          `[dns] could not save last-known-good addresses: ${
            (error as NodeJS.ErrnoException).code ?? "error"
          }`,
        );
      }
    }
  };

  return {
    get(hostname) {
      const entry = known.get(hostname);
      return entry && now() - entry.savedAt <= maxAgeMs ? entry : undefined;
    },
    set(hostname, addresses) {
      const previous = known.get(hostname);
      const time = now();
      known.set(hostname, { addresses, savedAt: time });
      const changed =
        !previous || previous.addresses.join(",") !== addresses.join(",");
      if (
        persist.has(hostname) &&
        (changed || time - previous.savedAt > REFRESH_SAVED_AT_MS)
      ) {
        save();
      }
    },
  };
}

// ---------------------------------------------------------------------------

/**
 * A lookup that asks `original` first. When it cannot find the host, or has
 * not answered after `raceAfterMs`, it also asks `resolve4`, and the first
 * answer wins. A host the fallback had to answer goes straight to the
 * fallback next time. When every resolver fails, the last addresses found
 * for the host are used (Neon's addresses rarely change), so a dropped
 * lookup does not fail a request; `onLastGood` hears of each such use.
 * Using them does not renew their saved time, so they do expire.
 * For `publicHosts` an answer that is not a public address counts as a
 * failed lookup. IPv6-only requests and IP literals go to `original`.
 */
export function withDnsFallback(
  original: LookupFn,
  resolve4: Resolve4,
  raceAfterMs = 1500,
  options: {
    lastGood?: LastGoodStore;
    onLastGood?: (hostname: string, known: KnownAddresses) => void;
    publicHosts?: readonly string[];
    overrides?: HostOverrides;
  } = {},
): LookupFn {
  const publicHosts = new Set(options.publicHosts ?? []);
  const { overrides } = options;
  const usable = (hostname: string, address: string) =>
    !publicHosts.has(hostname) || isPublicAddress(address);

  /** The system lookup, with blocked answers for Neon hosts made errors. */
  const system: LookupFn = (hostname, lookupOptions, callback) =>
    original(hostname, lookupOptions, (error, address, family) => {
      if (error || !publicHosts.has(hostname)) {
        callback(error, address, family);
        return;
      }
      const blocked = () =>
        callback(
          Object.assign(new Error("DNS answered a non-public address"), {
            code: "EBLOCKED",
          }),
        );
      if (typeof address === "string") {
        if (isPublicAddress(address)) {
          callback(null, address, family);
        } else {
          blocked();
        }
        return;
      }
      const kept = (address ?? []).filter((item) =>
        isPublicAddress(item.address),
      );
      if (kept.length > 0) {
        callback(null, kept);
      } else {
        blocked();
      }
    });

  const preferFallback = new Set<string>();
  const lastGood = options.lastGood ?? memoryLastGood();

  const remember = (hostname: string, address?: string | LookupAddress[]) => {
    const v4 = (
      typeof address === "string" ? [{ address, family: 4 }] : (address ?? [])
    )
      .filter((item) => item.family === 4)
      .map((item) => item.address);
    if (v4.length > 0) {
      lastGood.set(hostname, v4);
    }
  };

  /** The stored addresses, announced, or undefined. */
  const recall = (hostname: string): string[] | undefined => {
    const known = lastGood.get(hostname);
    const addresses = known?.addresses.filter((item) => usable(hostname, item));
    if (!known || !addresses || addresses.length === 0) {
      return undefined;
    }
    options.onLastGood?.(hostname, known);
    return addresses;
  };

  return (hostname, options, callback) => {
    const wantsV6Only = options.family === 6 || options.family === "IPv6";
    if (wantsV6Only || net.isIP(hostname) !== 0) {
      original(hostname, options, callback);
      return;
    }

    let settled = false;
    let fallbackStarted = false;
    let originalError: NodeJS.ErrnoException | null = null;
    let fallbackFailed = false;
    const race: { timer?: ReturnType<typeof setTimeout> } = {};

    const settle = (answer: Parameters<LookupCallback>, fresh: boolean) => {
      if (settled) {
        return;
      }
      settled = true;
      if (race.timer) {
        clearTimeout(race.timer);
      }
      // Only a resolver's own answer is remembered. Remembering a saved
      // address again would renew it for ever.
      if (fresh && !answer[0]) {
        remember(hostname, answer[1]);
      }
      callback(...answer);
    };

    const finish: LookupCallback = (...answer) => settle(answer, true);

    const answerWith = (addresses: string[], fresh = true) =>
      settle(
        options.all
          ? [null, addresses.map((item) => ({ address: item, family: 4 }))]
          : [null, addresses[0], 4],
        fresh,
      );

    /** Every resolver failed: the last known addresses, else the error. */
    const giveUp = (error: NodeJS.ErrnoException) => {
      const known = recall(hostname);
      if (known) {
        answerWith(known, false);
      } else {
        finish(error);
      }
    };

    const startFallback = () => {
      if (fallbackStarted || settled) {
        return;
      }
      fallbackStarted = true;
      resolve4(hostname, (fallbackError, addresses) => {
        const first = addresses?.[0];
        if (fallbackError || !first) {
          fallbackFailed = true;
          if (originalError) {
            giveUp(originalError);
          }
          return;
        }
        preferFallback.add(hostname);
        answerWith(addresses);
      });
    };

    const startOriginal = () => {
      system(hostname, options, (error, address, family) => {
        if (!error) {
          finish(error, address, family);
          return;
        }
        if (!RETRYABLE.has(error.code ?? "")) {
          finish(error);
          return;
        }
        originalError = error;
        if (fallbackFailed) {
          giveUp(error);
        } else {
          startFallback();
        }
      });
    };

    const startNormally = () => {
      if (preferFallback.has(hostname)) {
        fallbackStarted = true;
        resolve4(hostname, (fallbackError, addresses) => {
          const first = addresses?.[0];
          if (fallbackError || !first) {
            preferFallback.delete(hostname);
            // The system resolver gets another chance before stored answers.
            system(hostname, options, (error, address, family) => {
              if (error && RETRYABLE.has(error.code ?? "")) {
                giveUp(error);
                return;
              }
              finish(error, address, family);
            });
            return;
          }
          answerWith(addresses);
        });
        return;
      }

      startOriginal();
      if (!settled) {
        race.timer = setTimeout(startFallback, raceAfterMs);
      }
    };

    if (overrides?.has(hostname)) {
      overrides.resolve4(hostname, (error, addresses) => {
        const kept = (addresses ?? []).filter((item) => usable(hostname, item));
        if (!error && kept.length > 0) {
          answerWith(kept);
        } else {
          startNormally();
        }
      });
      return;
    }
    startNormally();
  };
}

let installed = false;

// The server start-up code and the pages are bundled separately, so the
// overrides the self-test changes live on globalThis.
const OVERRIDES_KEY = Symbol.for("annamithra.dnsOverrides");

/** The installed fallback's per-host overrides, or null when it is off. */
export function dnsOverrides(): HostOverrides | null {
  const holder = globalThis as unknown as Record<
    symbol,
    HostOverrides | undefined
  >;
  return holder[OVERRIDES_KEY] ?? null;
}

/** Host names of the given URLs, skipping blanks and unparseable values. */
export function hostsOf(urls: readonly (string | undefined)[]): string[] {
  const hosts = new Set<string>();
  for (const url of urls) {
    try {
      if (url) {
        hosts.add(new URL(url).hostname);
      }
    } catch {
      // Not a URL (an unexpanded reference, say): nothing to warm.
    }
  }
  return [...hosts];
}

/** "3 h", "2 d": how old a stored answer is, for the log. */
function ageLabel(ms: number): string {
  const hours = ms / 3_600_000;
  return hours < 48
    ? `${Math.max(0, Math.round(hours))} h`
    : `${Math.round(hours / 24)} d`;
}

/**
 * Routes every server-side lookup (fetch, pg) through the fallback, and
 * looks up `warmHosts` straight away so the first request does not wait.
 * Returns whether it is active.
 */
export function installDnsFallback(
  servers: string[],
  warmHosts: readonly string[] = [],
  options: { lastGoodFile?: string; log?: Log } = {},
): boolean {
  if (installed) {
    return true;
  }
  if (servers.length === 0) {
    return false;
  }
  installed = true;
  const log = options.log ?? ((message: string) => console.warn(message));
  // Short and single-try: when UDP 53 is blocked, DoH should not wait long.
  const udp = new dns.Resolver({ timeout: 1500, tries: 1 });
  udp.setServers(servers);
  const neonHosts = new Set(warmHosts);
  const doh = dohResolve4();
  const overrides = createHostOverrides(doh);
  (globalThis as unknown as Record<symbol, HostOverrides>)[OVERRIDES_KEY] =
    overrides;
  const resolve4 = tieredResolve4(
    [
      {
        name: "UDP resolvers",
        resolve4: (host, done) => udp.resolve4(host, done),
      },
      { name: "DNS-over-HTTPS", resolve4: doh },
    ],
    (name) => log(`[dns] fallback lookups now go to ${name} first`),
    (host, address) => !neonHosts.has(host) || isPublicAddress(address),
  );
  const lastGood = options.lastGoodFile
    ? fileLastGood(options.lastGoodFile, warmHosts, { log })
    : memoryLastGood();
  const announced = new Map<string, number>();
  const original = dns.lookup.bind(dns) as unknown as LookupFn;
  const fallback = withDnsFallback(original, resolve4, 1500, {
    lastGood,
    publicHosts: warmHosts,
    overrides,
    onLastGood: (hostname, known) => {
      const last = announced.get(hostname) ?? 0;
      if (Date.now() - last < 60_000) {
        return;
      }
      announced.set(hostname, Date.now());
      log(
        `[dns] every resolver failed for ${hostname}; using last-known-good ${known.addresses.join(
          ",",
        )} saved ${ageLabel(Date.now() - known.savedAt)} ago (${new Date(
          known.savedAt,
        ).toISOString()})`,
      );
    },
  });
  const lookup = (
    hostname: string,
    options: LookupOptions | number | LookupCallback,
    callback?: LookupCallback,
  ) => {
    if (typeof options === "function") {
      fallback(hostname, {}, options);
      return;
    }
    const normalised =
      typeof options === "number" ? { family: options } : (options ?? {});
    if (callback) {
      fallback(hostname, normalised, callback);
    }
  };
  (dns as unknown as { lookup: typeof lookup }).lookup = lookup;
  for (const host of warmHosts) {
    lookup(host, { all: true }, () => {});
  }
  return true;
}
