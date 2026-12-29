import { describe, expect, it, vi } from "vitest";

import {
  createHostOverrides,
  fileLastGood,
  isPublicAddress,
  tieredResolve4,
  withDnsFallback,
  type Resolve4,
} from "@/lib/dns-fallback";

type Answer = (
  error: NodeJS.ErrnoException | null,
  address?: string | { address: string; family: number }[],
  family?: number,
) => void;

const NEON = "ep-x.region.aws.neon.tech";
const DAY = 24 * 60 * 60 * 1000;

function failure(code: string) {
  return Object.assign(new Error(code), { code });
}

const good: Resolve4 = (_host, done) => done(null, ["52.0.0.1"]);
const down: Resolve4 = (_host, done) => done(failure("ETIMEOUT"), []);

describe("last-known-good expiry", () => {
  it("does not renew the saved time when a saved address is used", () => {
    let now = Date.parse("2026-12-01T00:00:00Z");
    let text: string | null = null;
    const lastGood = fileLastGood("x.json", [NEON], {
      now: () => now,
      io: {
        read: () => text,
        write: (_path, value) => {
          text = value;
        },
      },
    });
    let resolverUp = true;
    const lookup = withDnsFallback(
      (_host, _options, callback) => callback(failure("ENOTFOUND")),
      (host, done) => (resolverUp ? good : down)(host, done),
      1500,
      { lastGood },
    );
    const ask = () => {
      const callback = vi.fn<Answer>();
      lookup(NEON, {}, callback);
      return callback.mock.calls[0];
    };
    ask();
    resolverUp = false;

    now += 20 * DAY;
    expect(ask()).toEqual([null, "52.0.0.1", 4]);
    now += 11 * DAY;
    expect(ask()?.[0]).toMatchObject({ code: "ENOTFOUND" });
  });
});

describe("which system errors start the fallback", () => {
  it.each([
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
  ])("%s", (code) => {
    const callback = vi.fn<Answer>();
    withDnsFallback((_host, _options, done) => done(failure(code)), good)(
      NEON,
      {},
      callback,
    );
    expect(callback).toHaveBeenCalledWith(null, "52.0.0.1", 4);
  });
});

describe("DNS filters", () => {
  it("tells public addresses from blocked answers", () => {
    for (const bad of [
      "0.0.0.0",
      "127.0.0.1",
      "10.1.2.3",
      "172.16.0.1",
      "172.31.255.1",
      "192.168.1.1",
      "169.254.1.1",
      "::",
      "::1",
      "fe80::1",
      "fd00::1",
      "::ffff:127.0.0.1",
      "not-an-ip",
    ]) {
      expect(isPublicAddress(bad), bad).toBe(false);
    }
    for (const ok of ["52.0.0.1", "172.32.0.1", "2406:da18::1"]) {
      expect(isPublicAddress(ok), ok).toBe(true);
    }
  });

  it("uses the fallback when a Neon host gets a blocked answer", () => {
    const single = vi.fn<Answer>();
    const all = vi.fn<Answer>();
    const options = { publicHosts: [NEON] };
    withDnsFallback(
      (_host, _options, done) => done(null, "0.0.0.0", 4),
      good,
      1500,
      options,
    )(NEON, {}, single);
    expect(single).toHaveBeenCalledWith(null, "52.0.0.1", 4);
    withDnsFallback(
      (_host, _options, done) =>
        done(null, [
          { address: "::", family: 6 },
          { address: "0.0.0.0", family: 4 },
        ]),
      good,
      1500,
      options,
    )(NEON, { all: true }, all);
    expect(all).toHaveBeenCalledWith(null, [
      { address: "52.0.0.1", family: 4 },
    ]);
  });

  it("leaves other hosts alone", () => {
    const callback = vi.fn<Answer>();
    withDnsFallback(
      (_host, _options, done) => done(null, "192.168.1.50", 4),
      good,
      1500,
      { publicHosts: [NEON] },
    )("printer.local", {}, callback);
    expect(callback).toHaveBeenCalledWith(null, "192.168.1.50", 4);
  });

  it("moves to the next tier when a resolver itself is filtered", () => {
    const filtered: Resolve4 = (_host, done) => done(null, ["0.0.0.0"]);
    const callback = vi.fn();
    tieredResolve4(
      [
        { name: "udp", resolve4: filtered },
        { name: "doh", resolve4: good },
      ],
      undefined,
      (_host, address) => isPublicAddress(address),
    )(NEON, callback);
    expect(callback).toHaveBeenCalledWith(null, ["52.0.0.1"]);
  });
});

describe("hosts moved to DNS-over-HTTPS", () => {
  it("are resolved there first, and fall back to the system", () => {
    const overrides = createHostOverrides((_host, done) =>
      done(null, ["52.0.0.9"]),
    );
    const system = vi.fn((_host: string, _options: object, done: Answer) =>
      done(null, "203.0.113.1", 4),
    );
    const lookup = withDnsFallback(system, good, 1500, { overrides });
    const before = vi.fn<Answer>();
    lookup(NEON, {}, before);
    expect(before).toHaveBeenCalledWith(null, "203.0.113.1", 4);

    overrides.add(NEON);
    const after = vi.fn<Answer>();
    lookup(NEON, {}, after);
    expect(after).toHaveBeenCalledWith(null, "52.0.0.9", 4);
    expect(system).toHaveBeenCalledTimes(1);

    const broken = createHostOverrides(down);
    broken.add(NEON);
    const fallback = vi.fn<Answer>();
    withDnsFallback(system, good, 1500, { overrides: broken })(
      NEON,
      {},
      fallback,
    );
    expect(fallback).toHaveBeenCalledWith(null, "203.0.113.1", 4);
  });
});
