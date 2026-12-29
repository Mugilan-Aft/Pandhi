import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("next/headers", () => ({ cookies: vi.fn(), headers: vi.fn() }));
vi.mock("next/navigation", () => ({ redirect: vi.fn() }));
vi.mock("@/lib/restaurant/shop-brand", () => ({ rememberShop: vi.fn() }));
vi.mock("@/lib/auth/neon", () => ({ getAuth: vi.fn() }));
vi.mock("@/lib/auth/session", () => ({ getSessionUser: vi.fn() }));
vi.mock("@/lib/db/pool", () => ({ getPool: vi.fn() }));
vi.mock("@/lib/offline/till", () => ({
  forgetOfflineData: vi.fn(),
  tillIsOffline: vi.fn(),
}));

const mocks = vi.hoisted(() => ({
  requireStaff: vi.fn(),
  requireOwnerArea: vi.fn(),
  rpc: vi.fn(),
  adminCreateUser: vi.fn(),
  adminRemoveUser: vi.fn(),
  closeLogin: vi.fn(),
}));
vi.mock("@/lib/auth/dal", () => ({ requireStaff: mocks.requireStaff }));
vi.mock("@/lib/auth/owner-area", () => ({
  openOwnerArea: vi.fn(),
  requireOwnerArea: mocks.requireOwnerArea,
}));
vi.mock("@/lib/db/server", () => ({
  createClient: async () => ({ schema: () => ({ rpc: mocks.rpc }) }),
}));
vi.mock("@/lib/auth/admin", () => ({
  adminCreateUser: mocks.adminCreateUser,
  adminRemoveUser: mocks.adminRemoveUser,
  adminSetPassword: vi.fn(),
  closeLogin: mocks.closeLogin,
}));

import { createStaff, deleteStaff } from "@/lib/auth/actions";

const STAFF_ID = "11111111-1111-4111-8111-11111111aa01";
const USER_ID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa9";
const person = {
  displayName: "Asha",
  email: "  Asha@Example.TEST ",
  password: "temp-password-1",
  role: "cashier" as const,
};

beforeEach(() => {
  vi.resetAllMocks();
  mocks.requireOwnerArea.mockResolvedValue({ restaurantId: "r1" });
  vi.spyOn(console, "error").mockImplementation(() => undefined);
});

describe("createStaff", () => {
  it("trims and lowercases the email", async () => {
    mocks.adminCreateUser.mockResolvedValue({
      data: { id: USER_ID },
      error: null,
    });
    mocks.rpc.mockResolvedValue({ error: null });
    expect(await createStaff(person)).toEqual({ error: null });
    expect(mocks.adminCreateUser).toHaveBeenCalledWith(
      expect.objectContaining({ email: "asha@example.test" }),
    );
  });

  it.each([
    ["email_exists", /already has a login/],
    ["password_rejected", /password/i],
    ["admin_login", /SUPABASE_SERVICE_ROLE_KEY/],
    ["unreachable", /internet/],
    ["unknown", /ab12cd34/],
  ])("explains %s and adds nobody", async (reason, message) => {
    mocks.adminCreateUser.mockResolvedValue({
      data: null,
      error: { reason, ref: "ab12cd34" },
    });
    expect((await createStaff(person)).error).toMatch(message);
    // Never attach a login that already exists to this restaurant.
    expect(mocks.rpc).not.toHaveBeenCalled();
  });
});

describe("deleteStaff", () => {
  it("is for owners", async () => {
    mocks.requireOwnerArea.mockRejectedValue(new Error("forbidden"));
    await expect(deleteStaff({ staffId: STAFF_ID })).rejects.toThrow();
    expect(mocks.requireOwnerArea).toHaveBeenCalled();
    expect(mocks.rpc).not.toHaveBeenCalled();
  });

  it("leaves the login alone when the database refuses", async () => {
    mocks.rpc.mockResolvedValue({
      data: null,
      error: { message: "You cannot delete yourself" },
    });
    expect((await deleteStaff({ staffId: STAFF_ID })).error).toBe(
      "You cannot delete yourself",
    );
    expect(mocks.closeLogin).not.toHaveBeenCalled();
  });

  it.each(["archived", "deleted"])(
    "closes the login the database named (%s)",
    async (outcome) => {
      mocks.rpc.mockResolvedValue({
        data: { outcome, user_id: USER_ID },
        error: null,
      });
      mocks.closeLogin.mockResolvedValue({ data: null, error: null });
      expect(await deleteStaff({ staffId: STAFF_ID })).toEqual({
        error: null,
        outcome,
        warning: null,
      });
      expect(mocks.closeLogin).toHaveBeenCalledWith(USER_ID, outcome);
    },
  );

  it("warns, and logs the orphan login, when the login stays open", async () => {
    mocks.rpc.mockResolvedValue({
      data: { outcome: "archived", user_id: USER_ID },
      error: null,
    });
    mocks.closeLogin.mockResolvedValue({
      data: null,
      error: { reason: "unreachable", ref: "ab12cd34" },
    });
    const result = await deleteStaff({ staffId: STAFF_ID });
    expect(result.error).toBeNull();
    expect(result.warning).toMatch(/email cannot be used again/);
    expect(result.warning).toContain("ab12cd34");
    expect(vi.mocked(console.error).mock.calls.flat().join()).toContain(
      USER_ID,
    );
  });
});
