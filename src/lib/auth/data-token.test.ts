import { afterEach, describe, expect, it, vi } from "vitest";

import {
  tokenCookieMaxAge,
  tokenExpiry,
  tokenIsFresh,
  requestDataToken,
} from "@/lib/auth/data-token";

function jwt(payload: Record<string, unknown>): string {
  const encode = (value: unknown) =>
    Buffer.from(JSON.stringify(value)).toString("base64url");
  return `${encode({ alg: "EdDSA" })}.${encode(payload)}.signature`;
}

describe("data token helpers", () => {
  const now = 1_800_000_000;

  it("reads the expiry claim", () => {
    expect(tokenExpiry(jwt({ exp: now + 900 }))).toBe(now + 900);
    expect(tokenExpiry("not-a-token")).toBeNull();
    expect(tokenExpiry(undefined)).toBeNull();
  });

  it("treats a token within a minute of expiry as stale", () => {
    expect(tokenIsFresh(jwt({ exp: now + 900 }), now)).toBe(true);
    expect(tokenIsFresh(jwt({ exp: now + 60 }), now)).toBe(false);
    expect(tokenIsFresh(jwt({ sub: "no-exp" }), now)).toBe(false);
  });

  it("keeps the cookie until a minute before expiry", () => {
    expect(tokenCookieMaxAge(jwt({ exp: now + 900 }), now)).toBe(840);
    expect(tokenCookieMaxAge(jwt({ exp: now - 10 }), now)).toBe(0);
  });
});

describe("requestDataToken", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  function answer(status: number, body: unknown = {}) {
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => new Response(JSON.stringify(body), { status })),
    );
  }

  it("returns the token Neon Auth gives", async () => {
    answer(200, { token: "jwt" });
    expect(await requestDataToken("https://auth.example/", "c=1", "o")).toEqual(
      { token: "jwt", reason: null },
    );
  });

  it("tells a signed-out session from an unreachable service", async () => {
    answer(401);
    expect(
      (await requestDataToken("https://auth.example", "c=1", "o")).reason,
    ).toBe("signed_out");
    answer(503);
    expect(
      (await requestDataToken("https://auth.example", "c=1", "o")).reason,
    ).toBe("unreachable");
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => {
        throw new TypeError("fetch failed");
      }),
    );
    expect(
      (await requestDataToken("https://auth.example", "c=1", "o")).reason,
    ).toBe("unreachable");
  });
});
