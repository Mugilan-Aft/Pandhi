import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

const mocks = vi.hoisted(() => ({
  session: "token/1=" as string | undefined,
  query: vi.fn(),
  fetch: vi.fn(),
}));

vi.mock("next/headers", () => ({
  cookies: async () => ({
    get: () => (mocks.session ? { value: mocks.session } : undefined),
  }),
  headers: async () => new Headers({ origin: "http://localhost:3000" }),
}));
vi.mock("@/lib/db/pool", () => ({ getPool: () => ({ query: mocks.query }) }));

const { checkOwnPassword } = await import("@/lib/auth/own-password");

const answers = (...may: boolean[]) => {
  for (const each of may) {
    mocks.query.mockResolvedValueOnce({ rows: [{ may: each }] });
  }
};

beforeEach(() => {
  mocks.session = "token/1=";
  mocks.query.mockReset();
  mocks.fetch.mockReset();
  vi.stubEnv("NEON_AUTH_BASE_URL", "https://auth.example.test/");
  vi.stubGlobal("fetch", mocks.fetch);
});
afterEach(() => vi.unstubAllGlobals());

describe("checking one's own password", () => {
  it("asks Neon Auth with the current session, and only reads the answer", async () => {
    answers(true, true);
    mocks.fetch.mockResolvedValue(Response.json({ status: true }));
    expect(await checkOwnPassword("owner-1", "right")).toBe("ok");
    const [url, init] = mocks.fetch.mock.calls[0] as [string, RequestInit];
    expect(url).toBe("https://auth.example.test/verify-password");
    expect(init.body).toBe(JSON.stringify({ password: "right" }));
    expect(new Headers(init.headers).get("cookie")).toBe(
      "__Secure-neon-auth.session_token=token%2F1%3D",
    );
    expect(mocks.query.mock.calls.map((call) => call[1])).toEqual([
      ["owner-1", null],
      ["owner-1", true],
    ]);
  });

  const invalid = () =>
    Response.json({ code: "INVALID_PASSWORD" }, { status: 400 });

  it("counts a wrong one", async () => {
    answers(true, true);
    mocks.fetch.mockResolvedValue(invalid());
    expect(await checkOwnPassword("owner-1", "no")).toBe("wrong");
    expect(mocks.query.mock.calls[1]?.[1]).toEqual(["owner-1", false]);
  });

  it("stops after too many, without asking Neon Auth", async () => {
    answers(true, false);
    mocks.fetch.mockResolvedValue(invalid());
    expect(await checkOwnPassword("owner-1", "no")).toBe("limited");
    answers(false);
    expect(await checkOwnPassword("owner-1", "right")).toBe("limited");
    expect(mocks.fetch).toHaveBeenCalledTimes(1);
  });

  it("does not count an outage as a wrong password", async () => {
    answers(true);
    mocks.fetch.mockRejectedValue(new TypeError("fetch failed"));
    expect(await checkOwnPassword("owner-1", "right")).toBe("unavailable");
    answers(true);
    mocks.fetch.mockResolvedValue(new Response("", { status: 503 }));
    expect(await checkOwnPassword("owner-1", "right")).toBe("unavailable");
    expect(mocks.query).toHaveBeenCalledTimes(2);
  });

  it("needs a session", async () => {
    mocks.session = undefined;
    expect(await checkOwnPassword("owner-1", "right")).toBe("unavailable");
    expect(mocks.fetch).not.toHaveBeenCalled();
  });
});
