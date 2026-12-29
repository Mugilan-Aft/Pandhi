import dns from "node:dns";
import net from "node:net";
import tls from "node:tls";

import type { NetworkCause } from "@/lib/auth/resilience";
import { dnsOverrides } from "@/lib/dns-fallback";

/**
 * Start-up check of the path to each Neon service, so a till that cannot
 * reach Neon says why (DNS, a blocked port, TLS interception) instead of
 * only "Reconnecting". It writes host names, ports and error codes to the
 * server log: never a URL's user, password, path or query.
 */

export type HostRole =
  "database" | "auth" | "data_api" | "realtime" | "storage";

export type SelfTestTarget = {
  role: HostRole;
  host: string;
  port: number;
  /** Postgres asks for TLS with an SSLRequest first; the rest are HTTPS. */
  protocol: "postgres" | "https";
};

export type HostResult = {
  role: HostRole;
  host: string;
  port: number;
  result: NetworkCause;
  /** An error code only, e.g. ENOTFOUND or SELF_SIGNED_CERT_IN_CHAIN. */
  code?: string;
  /**
   * The system's address failed and the DNS-over-HTTPS one works, so this
   * host now resolves there.
   */
  viaDoh?: boolean;
  ms: number;
};

export type NetworkDiagnosis = {
  checkedAt: string;
  cause: NetworkCause;
  results: HostResult[];
};

export type Probe = {
  lookup(host: string): Promise<string>;
  connect(address: string, port: number): Promise<net.Socket>;
  secure(socket: net.Socket, target: SelfTestTarget): Promise<void>;
  /** The host's addresses from DNS-over-HTTPS, to compare. */
  alternates?(host: string): Promise<string[]>;
  /** Resolve this host over DNS-over-HTTPS from now on. */
  adopt?(host: string): void;
};

const ROLES: readonly [HostRole, string][] = [
  ["database", "DATABASE_URL"],
  ["auth", "NEXT_PUBLIC_SUPABASE_URL"],
  ["data_api", "NEXT_PUBLIC_SUPABASE_URL"],
  ["realtime", "NEXT_PUBLIC_SUPABASE_URL"],
  ["storage", "NEXT_PUBLIC_SUPABASE_URL"],
];

/** What to check, from the server env. Unset or unparseable URLs are skipped. */
export function selfTestTargets(
  env: Record<string, string | undefined>,
): SelfTestTarget[] {
  const targets: SelfTestTarget[] = [];
  for (const [role, key] of ROLES) {
    try {
      const value = env[key];
      if (!value) {
        continue;
      }
      const url = new URL(value);
      const postgres = /^postgres(ql)?:$/.test(url.protocol);
      targets.push({
        role,
        host: url.hostname,
        port: Number(url.port) || (postgres ? 5432 : 443),
        protocol: postgres ? "postgres" : "https",
      });
    } catch {
      // Not a URL: the env check reports it, not this one.
    }
  }
  return targets;
}

function codeOf(error: unknown): string {
  const record = (error ?? {}) as { code?: unknown; name?: unknown };
  if (typeof record.code === "string") {
    return record.code;
  }
  return typeof record.name === "string" ? record.name : "error";
}

/** dns, then TCP to the port, then the TLS handshake; the first failure names the cause. */
export async function classifyTarget(
  target: SelfTestTarget,
  probe: Probe,
  now: () => number = Date.now,
): Promise<HostResult> {
  const started = now();
  const done = (
    result: NetworkCause,
    code?: string,
    viaDoh = false,
  ): HostResult => ({
    role: target.role,
    host: target.host,
    port: target.port,
    result,
    ...(code ? { code } : {}),
    ...(viaDoh ? { viaDoh } : {}),
    ms: now() - started,
  });

  /** Connect and handshake, certificate and host name checked as always. */
  const reach = async (address: string): Promise<HostResult> => {
    let socket: net.Socket;
    try {
      socket = await probe.connect(address, target.port);
    } catch (error) {
      return done(
        target.protocol === "postgres" ? "tcp_5432" : "tcp_443",
        codeOf(error),
      );
    }
    try {
      await probe.secure(socket, target);
      return done("ok");
    } catch (error) {
      return done("tls", codeOf(error));
    } finally {
      socket.destroy();
    }
  };

  let address: string;
  try {
    address = await probe.lookup(target.host);
  } catch (error) {
    return done("dns", codeOf(error));
  }
  const first = await reach(address);
  if (first.result === "ok" || !probe.alternates) {
    return first;
  }
  // The name resolved but the address does not work: DNS may be pointing
  // somewhere else. Use the DNS-over-HTTPS answer only if it is proven.
  const others = await probe.alternates(target.host).catch(() => []);
  for (const other of others.filter((item) => item !== address).slice(0, 2)) {
    if ((await reach(other)).result === "ok") {
      probe.adopt?.(target.host);
      return done("ok", undefined, true);
    }
  }
  return first;
}

/**
 * The one cause to show: the most basic failure across all hosts. Photo
 * storage is left out, because losing it does not stop sign-in or billing.
 */
export function overallCause(results: readonly HostResult[]): NetworkCause {
  const order: NetworkCause[] = ["dns", "tcp_443", "tcp_5432", "tls"];
  const needed = results.filter((r) => r.role !== "storage");
  return order.find((cause) => needed.some((r) => r.result === cause)) ?? "ok";
}

export function formatDiagnosis(diagnosis: NetworkDiagnosis): string[] {
  return [
    ...diagnosis.results.map(
      (r) =>
        `[network-self-test] ${r.role} ${r.host}:${r.port} ${r.result}${
          r.code ? ` (${r.code})` : ""
        }${r.viaDoh ? " (via DNS-over-HTTPS)" : ""} ${r.ms}ms`,
    ),
    `[network-self-test] result=${diagnosis.cause} at ${diagnosis.checkedAt}`,
  ];
}

// --- Real network probe ----------------------------------------------------

const STEP_TIMEOUT_MS = 5000;

function timeoutError(step: string): NodeJS.ErrnoException {
  return Object.assign(new Error(`${step} timed out`), { code: "ETIMEDOUT" });
}

/** Postgres SSLRequest: length 8, code 80877103. The server answers "S" or "N". */
const SSL_REQUEST = Buffer.from([0, 0, 0, 8, 0x04, 0xd2, 0x16, 0x2f]);

export const nodeProbe: Probe = {
  alternates(host) {
    const overrides = dnsOverrides();
    return new Promise((resolve) => {
      if (!overrides) {
        resolve([]);
        return;
      }
      overrides.resolve4(host, (error, addresses) =>
        resolve(error ? [] : addresses),
      );
    });
  },
  adopt(host) {
    dnsOverrides()?.add(host);
  },
  lookup(host) {
    // dns.lookup, not dns.promises: this goes through the fallback, as the
    // app's own requests do.
    return new Promise((resolve, reject) => {
      const timer = setTimeout(
        () => reject(timeoutError("lookup")),
        STEP_TIMEOUT_MS * 3,
      );
      dns.lookup(host, { all: true }, (error, addresses) => {
        clearTimeout(timer);
        const list = Array.isArray(addresses) ? addresses : [];
        const pick = list.find((a) => a.family === 4) ?? list[0];
        if (error || !pick) {
          reject(
            error ??
              Object.assign(new Error("no address"), { code: "ENOTFOUND" }),
          );
          return;
        }
        resolve(pick.address);
      });
    });
  },
  connect(address, port) {
    return new Promise((resolve, reject) => {
      const socket = net.connect({ host: address, port });
      socket.setTimeout(STEP_TIMEOUT_MS, () => {
        socket.destroy();
        reject(timeoutError("connect"));
      });
      socket.once("connect", () => {
        socket.setTimeout(0);
        resolve(socket);
      });
      socket.once("error", (error) => {
        socket.destroy();
        reject(error);
      });
    });
  },
  secure(socket, target) {
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        socket.destroy();
        reject(timeoutError("TLS"));
      }, STEP_TIMEOUT_MS);
      const handshake = () => {
        const secured = tls.connect({ socket, servername: target.host });
        secured.once("secureConnect", () => {
          clearTimeout(timer);
          secured.destroy();
          resolve();
        });
        secured.once("error", (error) => {
          clearTimeout(timer);
          secured.destroy();
          reject(error);
        });
      };
      if (target.protocol === "https") {
        handshake();
        return;
      }
      socket.once("error", (error) => {
        clearTimeout(timer);
        reject(error);
      });
      socket.once("data", (reply) => {
        if (reply[0] === 0x53) {
          handshake();
        } else {
          clearTimeout(timer);
          reject(
            Object.assign(new Error("server refused TLS"), {
              code: "SSL_REFUSED",
            }),
          );
        }
      });
      socket.write(SSL_REQUEST);
    });
  },
};

// --- Shared state ----------------------------------------------------------
// Instrumentation and the pages are bundled separately, so the latest result
// lives on globalThis rather than in a module variable.

type State = {
  enabled: boolean;
  latest: NetworkDiagnosis | null;
  running: Promise<NetworkDiagnosis> | null;
};

const KEY = Symbol.for("annamithra.networkSelfTest");

function state(): State {
  const holder = globalThis as unknown as Record<symbol, State | undefined>;
  holder[KEY] ??= { enabled: false, latest: null, running: null };
  return holder[KEY];
}

export async function runNetworkSelfTest(
  env: Record<string, string | undefined>,
  options: { probe?: Probe; log?: (line: string) => void } = {},
): Promise<NetworkDiagnosis> {
  const current = state();
  if (current.running) {
    return current.running;
  }
  const probe = options.probe ?? nodeProbe;
  const log = options.log ?? ((line: string) => console.log(line));
  current.running = (async () => {
    const results = await Promise.all(
      selfTestTargets(env).map((target) => classifyTarget(target, probe)),
    );
    const diagnosis: NetworkDiagnosis = {
      checkedAt: new Date().toISOString(),
      cause: overallCause(results),
      results,
    };
    current.latest = diagnosis;
    for (const line of formatDiagnosis(diagnosis)) {
      log(line);
    }
    return diagnosis;
  })().finally(() => {
    current.running = null;
  });
  return current.running;
}

/** Turns the check on for this server (the desktop till) and runs it once. */
export function startNetworkSelfTest(
  env: Record<string, string | undefined>,
): void {
  state().enabled = true;
  void runNetworkSelfTest(env).catch(() => {});
}

const RECHECK_AFTER_MS = 60_000;

/**
 * The latest cause for the "Reconnecting" banner, or null when the check is
 * off. A result older than a minute is re-checked in the background, so the
 * next page shows the current cause; this call never waits on the network.
 */
export function networkCauseForBanner(
  env: Record<string, string | undefined>,
  now: () => number = Date.now,
): NetworkCause | null {
  const current = state();
  if (!current.enabled) {
    return null;
  }
  const checkedAt = current.latest ? Date.parse(current.latest.checkedAt) : 0;
  if (!current.running && now() - checkedAt > RECHECK_AFTER_MS) {
    void runNetworkSelfTest(env).catch(() => {});
  }
  return current.latest?.cause ?? null;
}

/** The latest result, for the connection screen. Null when the check is off. */
export function latestNetworkDiagnosis(): NetworkDiagnosis | null {
  return state().enabled ? state().latest : null;
}

/** For tests: forget the shared state. */
export function resetNetworkSelfTest(): void {
  const holder = globalThis as unknown as Record<symbol, State | undefined>;
  holder[KEY] = undefined;
}
