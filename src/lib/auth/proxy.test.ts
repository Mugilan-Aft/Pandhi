import { NextRequest, NextResponse } from "next/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({
  till: {} as object | null,
  middleware: vi.fn(),
}));

vi.mock("@/lib/auth/neon", () => ({
  getAuth: () => ({ middleware: () => mocks.middleware }),
}));
vi.mock("@/lib/offline/till", () => ({
  till: () => mocks.till,
  tillIsOffline: async () => false,
}));
vi.mock("@/lib/auth/data-token", async (original) => ({
  ...(await original<typeof import("@/lib/auth/data-token")>()),
  tokenIsFresh: () => true,
}));

const { SESSION_COOKIE } = await import("@/lib/auth/data-token");
const { updateSession } = await import("@/lib/auth/proxy");

const open = (init: { method?: string; accept?: string } = {}) =>
  updateSession(
    new NextRequest("http://localhost:3000/pos", {
      method: init.method ?? "GET",
      headers: {
        accept: init.accept ?? "text/html",
        cookie: `${SESSION_COOKIE}=token-1`,
      },
    }),
  );

const sessionCookie = (response: NextResponse) =>
  response.headers
    .getSetCookie()
    .find((cookie) => cookie.startsWith(`${SESSION_COOKIE}=`));

beforeEach(() => {
  mocks.till = {};
  mocks.middleware.mockReset();
  mocks.middleware.mockImplementation(async () => NextResponse.next());
});

describe("staying signed in on the till", () => {
  it("renews the sign-in for 7 days with each opened page", async () => {
    const cookie = sessionCookie(await open());
    expect(cookie).toContain("token-1");
    // Without a Max-Age the browser forgets the cookie when the app closes.
    expect(cookie).toMatch(/Max-Age=604800/i);
    expect(cookie).toMatch(/HttpOnly/i);
    expect(cookie).toMatch(/Secure/i);
  });

  it("leaves data requests, actions and the web app alone", async () => {
    expect(sessionCookie(await open({ accept: "*/*" }))).toBeUndefined();
    expect(sessionCookie(await open({ method: "POST" }))).toBeUndefined();
    mocks.till = null;
    expect(sessionCookie(await open())).toBeUndefined();
  });

  it("does not bring back a session that Neon Auth ended", async () => {
    mocks.middleware.mockImplementation(async () => {
      const response = NextResponse.next();
      response.headers.append(
        "set-cookie",
        `${SESSION_COOKIE}=; Max-Age=0; Path=/`,
      );
      return response;
    });
    expect(sessionCookie(await open())).toContain("Max-Age=0");
  });
});
