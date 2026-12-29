import { SignJWT } from "jose";
import { afterEach, describe, expect, it, vi } from "vitest";

import {
  DEGRADED_DESCRIPTION,
  degradedDescription,
  failureCause,
  isTransientError,
  isTransientStatus,
  probeSession,
  readCachedSession,
  SESSION_DATA_COOKIE,
} from "@/lib/auth/resilience";

const SECRET = "test-cookie-secret-that-is-long-enough-123";

async function sessionCookie(options: {
  exp: Date;
  sessionExpiresAt: Date;
  secret?: string;
}) {
  const token = await new SignJWT({
    session: { expiresAt: options.sessionExpiresAt.toISOString() },
    user: { id: "user-1", email: "owner@example.test" },
  })
    .setProtectedHeader({ alg: "HS256" })
    .setExpirationTime(Math.floor(options.exp.getTime() / 1000))
    .sign(new TextEncoder().encode(options.secret ?? SECRET));
  return `${SESSION_DATA_COOKIE}=${token}; other=1`;
}

describe("transient or definitive", () => {
  it("treats server errors, timeouts and rate limits as transient", () => {
    expect(isTransientStatus(500)).toBe(true);
    expect(isTransientStatus(503)).toBe(true);
    expect(isTransientStatus(408)).toBe(true);
    expect(isTransientStatus(429)).toBe(true);
    expect(isTransientStatus(0)).toBe(true);
    expect(isTransientStatus(401)).toBe(false);
    expect(isTransientStatus(200)).toBe(false);
  });

  it("finds network codes anywhere in the cause chain", () => {
    const error = new TypeError("fetch failed", {
      cause: Object.assign(new Error("connect"), {
        code: "UND_ERR_CONNECT_TIMEOUT",
      }),
    });
    expect(isTransientError(error)).toBe(true);
    expect(failureCause(error)).toContain("UND_ERR_CONNECT_TIMEOUT");
    expect(isTransientError({ code: "NETWORK_TIMEOUT" })).toBe(true);
    expect(isTransientError({ status: 502 })).toBe(true);
  });

  it("does not treat a rejected session as transient", () => {
    expect(isTransientError({ status: 401 })).toBe(false);
    expect(isTransientError(new Error("Invalid session"))).toBe(false);
  });
});

describe("probeSession", () => {
  afterEach(() => vi.unstubAllGlobals());

  it("reports a live session as valid", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async () =>
        Response.json({ session: { id: "s" }, user: { id: "u" } }),
      ),
    );
    expect((await probeSession("https://auth", "c", "o")).kind).toBe("valid");
  });

  it("reports no session or 401 as invalid", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => Response.json(null)),
    );
    expect((await probeSession("https://auth", "c", "o")).kind).toBe("invalid");
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => new Response("", { status: 401 })),
    );
    expect((await probeSession("https://auth", "c", "o")).kind).toBe("invalid");
  });

  it("reports a 5xx or a network failure as transient", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => new Response("", { status: 503 })),
    );
    expect((await probeSession("https://auth", "c", "o")).kind).toBe(
      "transient",
    );
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => {
        throw Object.assign(new TypeError("fetch failed"), {
          cause: { code: "ENOTFOUND" },
        });
      }),
    );
    const probe = await probeSession("https://auth", "c", "o");
    expect(probe).toEqual({
      kind: "transient",
      cause: expect.stringContaining("ENOTFOUND"),
    });
  });
});

describe("readCachedSession", () => {
  const now = new Date("2026-12-04T10:00:00Z");

  it("accepts a stale cache within the outage grace", async () => {
    const cookie = await sessionCookie({
      exp: new Date("2026-12-04T09:00:00Z"),
      sessionExpiresAt: new Date("2026-12-10T00:00:00Z"),
    });
    expect(await readCachedSession(cookie, SECRET, now)).toEqual({
      id: "user-1",
      email: "owner@example.test",
    });
  });

  it("keeps a till signed in for as long as the session lasts", async () => {
    const cookie = await sessionCookie({
      exp: new Date("2026-11-28T09:00:00Z"),
      sessionExpiresAt: new Date("2026-12-04T10:00:01Z"),
    });
    expect(await readCachedSession(cookie, SECRET, now)).not.toBeNull();
  });

  it("refuses a cache past the grace window", async () => {
    const cookie = await sessionCookie({
      exp: new Date("2026-12-03T09:00:00Z"),
      sessionExpiresAt: new Date("2026-12-10T00:00:00Z"),
    });
    expect(await readCachedSession(cookie, SECRET, now, 3600)).toBeNull();
  });

  it("refuses a session that has itself expired", async () => {
    const cookie = await sessionCookie({
      exp: new Date("2026-12-04T09:59:00Z"),
      sessionExpiresAt: new Date("2026-12-04T09:30:00Z"),
    });
    expect(await readCachedSession(cookie, SECRET, now)).toBeNull();
  });

  it("refuses a cookie signed with another secret, or none", async () => {
    const cookie = await sessionCookie({
      exp: new Date("2026-12-04T11:00:00Z"),
      sessionExpiresAt: new Date("2026-12-10T00:00:00Z"),
      secret: "someone-else-secret-that-is-long-enough-1",
    });
    expect(await readCachedSession(cookie, SECRET, now)).toBeNull();
    expect(await readCachedSession("other=1", SECRET, now)).toBeNull();
  });
});

describe("degradedDescription", () => {
  it("names the cause the network self-test found", () => {
    expect(degradedDescription("dns")).toContain("(DNS)");
    expect(degradedDescription("tcp_443")).toContain("port 443");
    expect(degradedDescription("tcp_5432")).toContain("5432");
    expect(degradedDescription("tls")).toContain("(TLS)");
    for (const cause of ["dns", "tcp_443", "tcp_5432", "tls"] as const) {
      expect(degradedDescription(cause)).toMatch(/Your work is kept\.$/);
    }
  });

  it("keeps the general text when nothing is known or all is well", () => {
    expect(degradedDescription(null)).toBe(DEGRADED_DESCRIPTION);
    expect(degradedDescription(undefined)).toBe(DEGRADED_DESCRIPTION);
    expect(degradedDescription("ok")).toBe(DEGRADED_DESCRIPTION);
  });
});
