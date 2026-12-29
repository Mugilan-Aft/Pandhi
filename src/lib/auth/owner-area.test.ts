import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

const mocks = vi.hoisted(() => ({
  jar: new Map<string, string>(),
  options: null as Record<string, unknown> | null,
  path: "/admin/restaurant",
  requireStaff: vi.fn(),
  checkOwnPassword: vi.fn(),
}));

vi.mock("next/headers", () => ({
  cookies: async () => ({
    get: (name: string) =>
      mocks.jar.has(name) ? { value: mocks.jar.get(name) } : undefined,
    set: (name: string, value: string, options: Record<string, unknown>) => {
      mocks.jar.set(name, value);
      mocks.options = options;
    },
  }),
  headers: async () => new Headers({ "x-pathname": mocks.path }),
}));
vi.mock("next/navigation", () => ({
  redirect: (path: string) => {
    throw new Error(`redirect ${path}`);
  },
}));
vi.mock("@/lib/auth/dal", () => ({ requireStaff: mocks.requireStaff }));
vi.mock("@/lib/auth/own-password", () => ({
  checkOwnPassword: mocks.checkOwnPassword,
}));

const { keepOwnerAreaOpen, unlockOwnerArea } =
  await import("@/lib/auth/owner-actions");
const { openOwnerArea, ownerAreaIsOpen, requireOwnerArea } =
  await import("@/lib/auth/owner-area");
const { OWNER_IDLE_MS } = await import("@/lib/auth/owner-times");
const { OWNER_SEAL_COOKIE, makeOwnerSeal, ownerSealHolds } =
  await import("@/lib/auth/owner-seal");

const SECRET = "a-test-secret-that-is-long-enough-123";
const NOW = Date.parse("2026-12-09T10:00:00Z");

beforeEach(() => {
  vi.useRealTimers();
  vi.stubEnv("NEON_AUTH_COOKIE_SECRET", SECRET);
  mocks.jar.clear();
  mocks.options = null;
  mocks.path = "/admin/restaurant";
  mocks.checkOwnPassword.mockReset();
  mocks.requireStaff.mockReset();
  mocks.requireStaff.mockResolvedValue({ userId: "owner-1", role: "owner" });
});

describe("the owner's seal", () => {
  const seal = makeOwnerSeal("owner-1", SECRET, NOW);

  it("holds for 15 minutes after its last use", () => {
    expect(ownerSealHolds(seal, "owner-1", SECRET, NOW)).toBe(true);
    expect(
      ownerSealHolds(seal, "owner-1", SECRET, NOW + OWNER_IDLE_MS - 1),
    ).toBe(true);
    expect(ownerSealHolds(seal, "owner-1", SECRET, NOW + OWNER_IDLE_MS)).toBe(
      false,
    );
  });

  it("is worth nothing to anybody else, or when it was changed", () => {
    expect(ownerSealHolds(seal, "owner-2", SECRET, NOW)).toBe(false);
    expect(ownerSealHolds(seal, "owner-1", "another-secret", NOW)).toBe(false);
    const later = seal.replace(String(NOW), String(NOW + 600_000));
    expect(ownerSealHolds(later, "owner-1", SECRET, NOW + 600_000)).toBe(false);
    const future = makeOwnerSeal("owner-1", SECRET, NOW + 86_400_000);
    expect(ownerSealHolds(future, "owner-1", SECRET, NOW)).toBe(false);
    for (const bad of [undefined, "", "x", "1.2.3", `${NOW}.`]) {
      expect(ownerSealHolds(bad, "owner-1", SECRET, NOW)).toBe(false);
    }
    expect(
      ownerSealHolds(makeOwnerSeal("owner-1", "", NOW), "owner-1", "", NOW),
    ).toBe(false);
  });
});

describe("the owner's screens", () => {
  it("send an owner action back to its page when they are closed", async () => {
    await expect(requireOwnerArea()).rejects.toThrow(
      "redirect /admin/restaurant",
    );
    mocks.path = "/pos";
    await expect(requireOwnerArea()).rejects.toThrow("redirect /admin/staff");
  });

  it("open after a sign-in, for an HTTP-only cookie that ends by itself", async () => {
    await openOwnerArea("owner-1");
    expect(await ownerAreaIsOpen("owner-1")).toBe(true);
    expect(await requireOwnerArea()).toMatchObject({ userId: "owner-1" });
    expect(mocks.options).toMatchObject({
      httpOnly: true,
      secure: true,
      sameSite: "strict",
      maxAge: OWNER_IDLE_MS / 1000,
    });
  });

  it("open with the owner's own password", async () => {
    mocks.checkOwnPassword.mockResolvedValue("ok");
    expect(await unlockOwnerArea({ password: "right" })).toEqual({
      error: null,
    });
    expect(mocks.checkOwnPassword).toHaveBeenCalledWith("owner-1", "right");
    expect(await ownerAreaIsOpen("owner-1")).toBe(true);
  });

  it.each([
    ["wrong", /not right/],
    ["limited", /few minutes/],
    ["unavailable", /could not be checked/],
  ])("stay closed when the password check says %s", async (answer, text) => {
    mocks.checkOwnPassword.mockResolvedValue(answer);
    expect((await unlockOwnerArea({ password: "x" })).error).toMatch(text);
    expect(mocks.jar.has(OWNER_SEAL_COOKIE)).toBe(false);
  });

  it("do not ask Neon Auth about an empty password", async () => {
    expect((await unlockOwnerArea({ password: "" })).error).toBeTruthy();
    expect(mocks.checkOwnPassword).not.toHaveBeenCalled();
  });

  it("stay open while used, but use never opens them", async () => {
    expect(await keepOwnerAreaOpen()).toBe(false);
    expect(await ownerAreaIsOpen("owner-1")).toBe(false);
    vi.useFakeTimers();
    vi.setSystemTime(NOW);
    await openOwnerArea("owner-1");
    vi.setSystemTime(NOW + OWNER_IDLE_MS - 1000);
    expect(await keepOwnerAreaOpen()).toBe(true);
    vi.setSystemTime(NOW + OWNER_IDLE_MS + 60_000);
    expect(await ownerAreaIsOpen("owner-1")).toBe(true);
    vi.setSystemTime(NOW + 3 * OWNER_IDLE_MS);
    expect(await keepOwnerAreaOpen()).toBe(false);
  });
});
