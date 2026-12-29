import { describe, expect, it, vi } from "vitest";

import {
  addressesFromDohAnswer,
  DOH_ENDPOINTS,
  dohResolve4,
  fileLastGood,
  hostsOf,
  LAST_GOOD_MAX_AGE_MS,
  memoryLastGood,
  parseDnsServers,
  parseLastGoodFile,
  tieredResolve4,
  withDnsFallback,
  type Resolve4,
} from "@/lib/dns-fallback";

function notFound() {
  return Object.assign(new Error("getaddrinfo ENOTFOUND"), {
    code: "ENOTFOUND",
  });
}

describe("DNS fallback", () => {
  it("reads a comma-separated list of resolvers", () => {
    expect(parseDnsServers(" 1.1.1.1, 8.8.8.8 ")).toEqual([
      "1.1.1.1",
      "8.8.8.8",
    ]);
    expect(parseDnsServers(undefined)).toEqual([]);
    expect(parseDnsServers("dns.example; rm")).toEqual([]);
  });

  it("uses the system answer when there is one", () => {
    const resolve4 = vi.fn();
    const lookup = withDnsFallback(
      (_host, _options, callback) => callback(null, "10.0.0.1", 4),
      resolve4,
    );
    const callback = vi.fn();
    lookup("db.example", {}, callback);
    expect(callback).toHaveBeenCalledWith(null, "10.0.0.1", 4);
    expect(resolve4).not.toHaveBeenCalled();
  });

  it("asks the fallback resolvers when the system cannot find the host", () => {
    const lookup = withDnsFallback(
      (_host, _options, callback) => callback(notFound()),
      (_host, callback) => callback(null, ["52.0.0.1", "52.0.0.2"]),
    );
    const one = vi.fn();
    lookup("db.example", {}, one);
    expect(one).toHaveBeenCalledWith(null, "52.0.0.1", 4);
    const all = vi.fn();
    lookup("db.example", { all: true }, all);
    expect(all).toHaveBeenCalledWith(null, [
      { address: "52.0.0.1", family: 4 },
      { address: "52.0.0.2", family: 4 },
    ]);
  });

  it("keeps the original error when the fallback fails too", () => {
    const original = notFound();
    const lookup = withDnsFallback(
      (_host, _options, callback) => callback(original),
      (_host, callback) => callback(new Error("refused"), []),
    );
    const callback = vi.fn();
    lookup("db.example", {}, callback);
    expect(callback).toHaveBeenCalledWith(original);
  });

  it("asks the fallback when the system is slow, then goes straight to it", () => {
    vi.useFakeTimers();
    try {
      const original = vi.fn(); // never answers
      const resolve4 = vi.fn(
        (_host: string, callback: (e: Error | null, a: string[]) => void) =>
          callback(null, ["52.0.0.9"]),
      );
      const lookup = withDnsFallback(original, resolve4, 1500);
      const first = vi.fn();
      lookup("auth.example", {}, first);
      expect(first).not.toHaveBeenCalled();
      vi.advanceTimersByTime(1500);
      expect(first).toHaveBeenCalledWith(null, "52.0.0.9", 4);

      const second = vi.fn();
      lookup("auth.example", {}, second);
      expect(second).toHaveBeenCalledWith(null, "52.0.0.9", 4);
      expect(original).toHaveBeenCalledTimes(1);
    } finally {
      vi.useRealTimers();
    }
  });

  it("uses the last addresses found when every resolver fails", () => {
    let fallbackWorks = true;
    const lookup = withDnsFallback(
      (_host, _options, callback) => callback(notFound()),
      (_host, callback) =>
        fallbackWorks
          ? callback(null, ["52.0.0.7"])
          : callback(new Error("timeout"), []),
    );
    const first = vi.fn();
    lookup("db.example", {}, first);
    expect(first).toHaveBeenCalledWith(null, "52.0.0.7", 4);

    fallbackWorks = false;
    const second = vi.fn();
    lookup("db.example", { all: true }, second);
    expect(second).toHaveBeenCalledWith(null, [
      { address: "52.0.0.7", family: 4 },
    ]);
  });

  it("collects the hosts to look up at start", () => {
    expect(
      hostsOf([
        "postgresql://user:pw@db.example/neondb",
        "https://auth.example/neondb/auth",
        "$NEON_AUTH_BASE_URL",
        undefined,
        "https://db.example/x",
      ]),
    ).toEqual(["db.example", "auth.example"]);
  });
});

describe("DNS fallback settings", () => {
  it("treats off as no resolvers", () => {
    expect(parseDnsServers("off")).toEqual([]);
    expect(parseDnsServers(" OFF ")).toEqual([]);
    expect(parseDnsServers("1.1.1.1,8.8.8.8,9.9.9.9")).toHaveLength(3);
  });
});

describe("DNS-over-HTTPS tier", () => {
  const neon = "ep-x.region.aws.neon.tech";

  it("asks IP-literal endpoints, so it needs no DNS itself", () => {
    for (const endpoint of DOH_ENDPOINTS) {
      const url = new URL(endpoint(neon));
      expect(url.protocol).toBe("https:");
      expect(url.hostname).toMatch(/^\d+\.\d+\.\d+\.\d+$/);
      expect(url.searchParams.get("name")).toBe(neon);
      expect(url.searchParams.get("type")).toBe("A");
    }
    expect(new URL(DOH_ENDPOINTS[0](neon)).origin).toBe("https://1.1.1.1");
  });

  it("keeps only A records from a JSON answer", () => {
    expect(
      addressesFromDohAnswer({
        Status: 0,
        Answer: [
          { type: 5, data: "lb.neon.tech." },
          { type: 1, data: "52.0.0.1" },
          { type: 1, data: "not-an-ip" },
          { type: 1, data: "52.0.0.2" },
        ],
      }),
    ).toEqual(["52.0.0.1", "52.0.0.2"]);
    expect(
      addressesFromDohAnswer({
        Status: 3,
        Answer: [{ type: 1, data: "1.2.3.4" }],
      }),
    ).toEqual([]);
    expect(addressesFromDohAnswer(null)).toEqual([]);
  });

  it("tries the next endpoint when one fails", async () => {
    const fetchFn = vi.fn(
      async (url: string | URL | Request, _init?: RequestInit) => {
        if (String(url).startsWith("https://1.1.1.1/")) {
          throw Object.assign(new TypeError("fetch failed"), {
            cause: { code: "ECONNRESET" },
          });
        }
        return Response.json({
          Status: 0,
          Answer: [{ type: 1, data: "52.0.0.3" }],
        });
      },
    );
    const resolve4 = dohResolve4(fetchFn as unknown as typeof fetch);
    const answer = await new Promise<[Error | null, string[]]>((done) =>
      resolve4(neon, (error, addresses) => done([error, addresses])),
    );
    expect(answer).toEqual([null, ["52.0.0.3"]]);
    expect(fetchFn).toHaveBeenCalledTimes(2);
    const init = fetchFn.mock.calls[0]?.[1] as RequestInit | undefined;
    expect(init?.headers).toEqual({ accept: "application/dns-json" });
  });

  it("reports an error when every endpoint fails", async () => {
    const fetchFn = vi.fn(async () => new Response("", { status: 400 }));
    const resolve4 = dohResolve4(fetchFn as unknown as typeof fetch);
    const [error, addresses] = await new Promise<[Error | null, string[]]>(
      (done) => resolve4(neon, (e, a) => done([e, a])),
    );
    expect(error).toBeInstanceOf(Error);
    expect(addresses).toEqual([]);
  });
});

describe("resolver tiers", () => {
  it("falls through to DoH when UDP fails, then asks DoH first", () => {
    const udp = vi.fn<Resolve4>((_host, done) =>
      done(new Error("ETIMEOUT"), []),
    );
    const doh = vi.fn<Resolve4>((_host, done) => done(null, ["52.0.0.4"]));
    const onSwitch = vi.fn();
    const resolve4 = tieredResolve4(
      [
        { name: "UDP resolvers", resolve4: udp },
        { name: "DNS-over-HTTPS", resolve4: doh },
      ],
      onSwitch,
    );
    const first = vi.fn();
    resolve4("db.example", first);
    expect(first).toHaveBeenCalledWith(null, ["52.0.0.4"]);
    expect(onSwitch).toHaveBeenCalledWith("DNS-over-HTTPS");

    const second = vi.fn();
    resolve4("auth.example", second);
    expect(second).toHaveBeenCalledWith(null, ["52.0.0.4"]);
    expect(udp).toHaveBeenCalledTimes(1);
    expect(onSwitch).toHaveBeenCalledTimes(1);
  });

  it("fails only when every tier fails", () => {
    const resolve4 = tieredResolve4([
      { name: "a", resolve4: (_h, done) => done(new Error("a"), []) },
      { name: "b", resolve4: (_h, done) => done(new Error("b"), []) },
    ]);
    const callback = vi.fn();
    resolve4("db.example", callback);
    expect(callback).toHaveBeenCalledWith(new Error("b"), []);
  });
});

describe("last-known-good addresses", () => {
  const day = 24 * 60 * 60 * 1000;
  const start = Date.parse("2026-12-06T10:00:00Z");

  function memoryIo(initial: string | null = null) {
    const io = {
      text: initial,
      writes: 0,
      read: () => io.text,
      write: (_path: string, text: string) => {
        io.text = text;
        io.writes += 1;
      },
    };
    return io;
  }

  it("are used, and announced, only when every resolver fails", () => {
    let resolverWorks = true;
    const onLastGood = vi.fn();
    const lookup = withDnsFallback(
      (_host, _options, callback) => callback(notFound()),
      (_host, callback) =>
        resolverWorks
          ? callback(null, ["52.0.0.8"])
          : callback(new Error("x"), []),
      1500,
      { lastGood: memoryLastGood(), onLastGood },
    );
    lookup("db.example", {}, vi.fn());
    expect(onLastGood).not.toHaveBeenCalled();

    resolverWorks = false;
    const callback = vi.fn();
    lookup("db.example", {}, callback);
    expect(callback).toHaveBeenCalledWith(null, "52.0.0.8", 4);
    expect(onLastGood).toHaveBeenCalledWith(
      "db.example",
      expect.objectContaining({ addresses: ["52.0.0.8"] }),
    );
  });

  it("asks the system resolver again before using stored addresses", () => {
    let fallbackWorks = true;
    let systemWorks = false;
    const onLastGood = vi.fn();
    const lookup = withDnsFallback(
      (_host, _options, callback) =>
        systemWorks ? callback(null, "10.1.1.1", 4) : callback(notFound()),
      (_host, callback) =>
        fallbackWorks
          ? callback(null, ["52.0.0.5"])
          : callback(new Error("x"), []),
      1500,
      { onLastGood },
    );
    lookup("db.example", {}, vi.fn()); // fallback answers: preferred next time
    fallbackWorks = false;
    systemWorks = true;
    const callback = vi.fn();
    lookup("db.example", {}, callback);
    expect(callback).toHaveBeenCalledWith(null, "10.1.1.1", 4);
    expect(onLastGood).not.toHaveBeenCalled();
  });

  it("send IP literals straight to the system lookup", () => {
    const original = vi.fn(
      (_h: string, _o: object, cb: (e: null, a: string, f: number) => void) =>
        cb(null, "1.1.1.1", 4),
    );
    const resolve4 = vi.fn();
    const lookup = withDnsFallback(original, resolve4);
    lookup("1.1.1.1", {}, vi.fn());
    expect(original).toHaveBeenCalledTimes(1);
    expect(resolve4).not.toHaveBeenCalled();
  });

  it("persist the Neon hosts only, with a timestamp", () => {
    const io = memoryIo();
    let now = start;
    const store = fileLastGood(
      "/data/dns-last-good.json",
      ["db.neon.example"],
      {
        io,
        now: () => now,
      },
    );
    store.set("db.neon.example", ["52.0.0.1"]);
    store.set("api.razorpay.example", ["3.3.3.3"]);
    expect(io.writes).toBe(1);
    expect(JSON.parse(io.text ?? "")).toEqual({
      version: 1,
      hosts: {
        "db.neon.example": {
          addresses: ["52.0.0.1"],
          savedAt: "2026-12-06T10:00:00.000Z",
        },
      },
    });

    // Same answer within the hour: no rewrite. Changed answer: rewrite.
    now += 10 * 60 * 1000;
    store.set("db.neon.example", ["52.0.0.1"]);
    expect(io.writes).toBe(1);
    store.set("db.neon.example", ["52.0.0.9"]);
    expect(io.writes).toBe(2);
    now += 2 * 60 * 60 * 1000;
    store.set("db.neon.example", ["52.0.0.9"]);
    expect(io.writes).toBe(3);
  });

  it("survive a restart and expire after 30 days", () => {
    const io = memoryIo(
      JSON.stringify({
        version: 1,
        hosts: {
          "db.neon.example": {
            addresses: ["52.0.0.1", "bad"],
            savedAt: new Date(start - 29 * day).toISOString(),
          },
          "auth.neon.example": {
            addresses: ["52.0.0.2"],
            savedAt: new Date(start - 31 * day).toISOString(),
          },
        },
      }),
    );
    const store = fileLastGood(
      "/data/dns-last-good.json",
      ["db.neon.example", "auth.neon.example"],
      { io, now: () => start },
    );
    expect(store.get("db.neon.example")?.addresses).toEqual(["52.0.0.1"]);
    expect(store.get("auth.neon.example")).toBeUndefined();
    expect(LAST_GOOD_MAX_AGE_MS).toBe(30 * day);
  });

  it("treat a damaged file as empty, and log a failed save once", () => {
    expect(parseLastGoodFile("{not json").size).toBe(0);
    expect(
      parseLastGoodFile(JSON.stringify({ version: 2, hosts: {} })).size,
    ).toBe(0);
    const log = vi.fn();
    const store = fileLastGood("/ro/dns.json", ["db.neon.example"], {
      io: {
        read: () => null,
        write: () => {
          throw Object.assign(new Error("denied"), { code: "EACCES" });
        },
      },
      log,
    });
    store.set("db.neon.example", ["52.0.0.1"]);
    store.set("db.neon.example", ["52.0.0.2"]);
    expect(log).toHaveBeenCalledTimes(1);
    expect(log.mock.calls[0]?.[0]).toContain("EACCES");
    expect(store.get("db.neon.example")?.addresses).toEqual(["52.0.0.2"]);
  });
});
