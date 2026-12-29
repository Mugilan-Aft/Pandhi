import type net from "node:net";

import { afterEach, describe, expect, it, vi } from "vitest";

import {
  classifyTarget,
  formatDiagnosis,
  networkCauseForBanner,
  overallCause,
  resetNetworkSelfTest,
  runNetworkSelfTest,
  selfTestTargets,
  startNetworkSelfTest,
  type HostResult,
  type Probe,
} from "@/lib/network-self-test";

const env = {
  DATABASE_URL:
    "postgresql://app:sup3rsecret@ep-x-pooler.region.aws.neon.tech/neondb?sslmode=require",
  NEON_AUTH_BASE_URL: "https://ep-x.neonauth.region.aws.neon.tech/neondb/auth",
  NEON_DATA_API_URL: "https://ep-x.apirest.region.aws.neon.tech/neondb/rest/v1",
  NEON_REALTIME_URL: "wss://ep-x.realtime.region.aws.neon.tech",
};

function socket(): net.Socket {
  return { destroy: vi.fn() } as unknown as net.Socket;
}

function fail(code: string) {
  return Promise.reject(Object.assign(new Error(code), { code }));
}

function probe(overrides: Partial<Probe> = {}): Probe {
  return {
    lookup: async () => "52.0.0.1",
    connect: async () => socket(),
    secure: async () => {},
    ...overrides,
  };
}

afterEach(() => resetNetworkSelfTest());

describe("self-test targets", () => {
  it("checks the four Neon hosts, by host and port only", () => {
    expect(selfTestTargets(env)).toEqual([
      {
        role: "database",
        host: "ep-x-pooler.region.aws.neon.tech",
        port: 5432,
        protocol: "postgres",
      },
      {
        role: "auth",
        host: "ep-x.neonauth.region.aws.neon.tech",
        port: 443,
        protocol: "https",
      },
      {
        role: "data_api",
        host: "ep-x.apirest.region.aws.neon.tech",
        port: 443,
        protocol: "https",
      },
      {
        role: "realtime",
        host: "ep-x.realtime.region.aws.neon.tech",
        port: 443,
        protocol: "https",
      },
    ]);
  });

  it("skips unset and unexpanded values", () => {
    expect(
      selfTestTargets({ DATABASE_URL: "$OTHER", NEON_AUTH_BASE_URL: "" }),
    ).toEqual([]);
  });
});

describe("classifyTarget", () => {
  const [database, auth] = selfTestTargets(env);

  it("names the first step that fails", async () => {
    expect(
      (await classifyTarget(auth, probe({ lookup: () => fail("ENOTFOUND") })))
        .result,
    ).toBe("dns");
    expect(
      (await classifyTarget(auth, probe({ connect: () => fail("ETIMEDOUT") })))
        .result,
    ).toBe("tcp_443");
    expect(
      (
        await classifyTarget(
          database,
          probe({ connect: () => fail("ECONNREFUSED") }),
        )
      ).result,
    ).toBe("tcp_5432");
    expect(
      (
        await classifyTarget(
          auth,
          probe({ secure: () => fail("SELF_SIGNED_CERT_IN_CHAIN") }),
        )
      ).result,
    ).toBe("tls");
    expect((await classifyTarget(database, probe())).result).toBe("ok");
  });

  it("keeps the error code and closes the socket", async () => {
    const open = socket();
    const result = await classifyTarget(
      auth,
      probe({
        connect: async () => open,
        secure: () => fail("ECONNRESET"),
      }),
    );
    expect(result).toMatchObject({ result: "tls", code: "ECONNRESET" });
    expect(open.destroy).toHaveBeenCalled();
  });
});

describe("diagnosis", () => {
  const row = (result: HostResult["result"]): HostResult => ({
    role: "auth",
    host: "h",
    port: 443,
    result,
    ms: 1,
  });

  it("reports the most basic failure", () => {
    expect(overallCause([row("ok"), row("tls"), row("dns")])).toBe("dns");
    expect(overallCause([row("tls"), row("tcp_5432")])).toBe("tcp_5432");
    expect(overallCause([row("ok")])).toBe("ok");
    expect(overallCause([])).toBe("ok");
  });

  it("logs every host and a summary, with no secrets", async () => {
    const lines: string[] = [];
    const diagnosis = await runNetworkSelfTest(env, {
      probe: probe({
        lookup: async (host) => {
          if (host.includes("realtime")) {
            throw Object.assign(new Error("x"), { code: "EAI_AGAIN" });
          }
          return "52.0.0.1";
        },
      }),
      log: (line) => lines.push(line),
    });
    expect(diagnosis.cause).toBe("dns");
    expect(lines).toHaveLength(5);
    expect(lines[0]).toMatch(
      /^\[network-self-test\] database ep-x-pooler\.region\.aws\.neon\.tech:5432 ok \d+ms$/,
    );
    expect(lines[3]).toContain("realtime");
    expect(lines[3]).toContain("dns (EAI_AGAIN)");
    expect(lines[4]).toMatch(/^\[network-self-test\] result=dns at /);
    const text = lines.join("\n");
    expect(text).not.toContain("sup3rsecret");
    expect(text).not.toContain("app:");
    expect(text).not.toContain("neondb");
    expect(formatDiagnosis(diagnosis)).toEqual(lines);
  });
});

describe("banner cause", () => {
  it("is off unless the till turned the check on", () => {
    expect(networkCauseForBanner(env)).toBeNull();
  });

  it("returns the latest cause and re-checks a stale one in the background", async () => {
    const log = vi.spyOn(console, "log").mockImplementation(() => {});
    try {
      await runNetworkSelfTest(env, {
        probe: probe({ connect: () => fail("ETIMEDOUT") }),
        log: () => {},
      });
      startNetworkSelfTest({}); // enables; checks nothing (no hosts)
      await vi.waitFor(() =>
        expect(log).toHaveBeenCalledWith(expect.stringContaining("result=ok")),
      );
      // The empty re-run replaced the result.
      expect(networkCauseForBanner({}, () => Date.now())).toBe("ok");
    } finally {
      log.mockRestore();
    }
  });

  it("keeps showing the last cause while a re-check runs", async () => {
    await runNetworkSelfTest(env, {
      probe: probe({ lookup: () => fail("ENOTFOUND") }),
      log: () => {},
    });
    // A re-check that never finishes, then the till turns the check on.
    void runNetworkSelfTest(env, {
      probe: probe({ lookup: () => new Promise(() => {}) }),
      log: () => {},
    });
    startNetworkSelfTest({});
    const later = () => Date.now() + 5 * 60_000;
    expect(networkCauseForBanner({}, later)).toBe("dns");
  });
});
