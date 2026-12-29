import type net from "node:net";

import { afterEach, describe, expect, it, vi } from "vitest";

import { reportText, resultText } from "@/lib/network-report";
import {
  classifyTarget,
  overallCause,
  resetNetworkSelfTest,
  runNetworkSelfTest,
  selfTestTargets,
  type Probe,
} from "@/lib/network-self-test";

const env = {
  DATABASE_URL:
    "postgresql://app:sup3rsecret@ep-x-pooler.region.aws.neon.tech/neondb?sslmode=require",
  NEON_AUTH_BASE_URL: "https://ep-x.neonauth.region.aws.neon.tech/neondb/auth",
  AWS_ENDPOINT_URL_S3: "https://br-x.storage.region.aws.neon.tech",
};
const [database, auth, storage] = selfTestTargets(env);

/** A network where only `working` addresses complete TLS for the host. */
function probe(system: string, doh: string[], working: string[]) {
  const adopt = vi.fn();
  const connected = new Map<net.Socket, string>();
  const fake: Probe = {
    lookup: async () => system,
    connect: async (address) => {
      const socket = { destroy: vi.fn() } as unknown as net.Socket;
      connected.set(socket, address);
      return socket;
    },
    secure: async (socket) => {
      if (!working.includes(connected.get(socket) ?? "")) {
        throw Object.assign(new Error("x"), {
          code: "ERR_TLS_CERT_ALTNAME_INVALID",
        });
      }
    },
    alternates: async () => doh,
    adopt,
  };
  return { fake, adopt };
}

afterEach(() => resetNetworkSelfTest());

describe("a name that resolves to the wrong server", () => {
  it("moves to DNS-over-HTTPS once that address is proven", async () => {
    const { fake, adopt } = probe("203.0.113.9", ["52.0.0.1"], ["52.0.0.1"]);
    const result = await classifyTarget(auth, fake);
    expect(result).toMatchObject({ result: "ok", viaDoh: true });
    expect(adopt).toHaveBeenCalledWith(auth.host);
    expect(resultText(result)).toContain("Working");
  });

  it("keeps the real failure when no address passes the TLS check", async () => {
    const { fake, adopt } = probe("203.0.113.9", ["203.0.113.10"], []);
    const result = await classifyTarget(auth, fake);
    expect(result).toMatchObject({
      result: "tls",
      code: "ERR_TLS_CERT_ALTNAME_INVALID",
    });
    expect(result.viaDoh).toBeUndefined();
    expect(adopt).not.toHaveBeenCalled();
  });

  it("does not ask when the system's address works", async () => {
    const { fake, adopt } = probe("52.0.0.1", ["52.0.0.2"], ["52.0.0.1"]);
    expect((await classifyTarget(database, fake)).viaDoh).toBeUndefined();
    expect(adopt).not.toHaveBeenCalled();
  });
});

describe("connection report", () => {
  it("does not call lost photo storage a connection failure", () => {
    const row = { host: "h", port: 443, ms: 1 };
    expect(
      overallCause([
        { ...row, role: "auth", result: "ok" },
        { ...row, role: storage.role, result: "dns" },
      ]),
    ).toBe("ok");
  });

  it("names hosts and codes, and holds no secrets", async () => {
    const { fake } = probe("203.0.113.9", [], []);
    const diagnosis = await runNetworkSelfTest(env, {
      probe: fake,
      log: () => {},
    });
    const text = reportText(diagnosis, "0.3.1");
    expect(text).toContain("Annamithra POS 0.3.1");
    expect(text).toContain("Result: tls");
    expect(text).toContain("auth: tls (ERR_TLS_CERT_ALTNAME_INVALID)");
    for (const secret of ["sup3rsecret", "app:", "neondb", "sslmode"]) {
      expect(text).not.toContain(secret);
    }
    expect(reportText(null, "0.3.1")).toContain("No result yet");
  });
});
