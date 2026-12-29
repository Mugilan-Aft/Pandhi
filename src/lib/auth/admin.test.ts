import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
vi.mock("next/headers", () => ({
  headers: async () => new Headers({ origin: "http://localhost:3000" }),
}));

const PASSWORD = "Temp-secret-99";
const ADMIN_PASSWORD = "admin-secret-77";

const signedIn = () =>
  new Response("{}", {
    status: 200,
    headers: { "set-cookie": "x.session_token=abc; Path=/" },
  });
const answer = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status });

const fetchMock = vi.fn<typeof fetch>();
let logged: string[] = [];

/** A fresh module each time: admin.ts remembers its sign-in. */
async function createUser() {
  vi.resetModules();
  const { adminCreateUser } = await import("@/lib/auth/admin");
  return adminCreateUser({
    email: "asha@example.test",
    password: PASSWORD,
    name: "Asha",
  });
}

beforeEach(() => {
  logged = [];
  fetchMock.mockReset();
  vi.stubGlobal("fetch", fetchMock);
  vi.stubEnv("NEON_AUTH_BASE_URL", "https://auth.example.test/neondb/auth");
  vi.stubEnv("NEON_AUTH_ADMIN_EMAIL", "admin@example.test");
  vi.stubEnv("NEON_AUTH_ADMIN_PASSWORD", ADMIN_PASSWORD);
  vi.spyOn(console, "error").mockImplementation((...parts: unknown[]) => {
    logged.push(parts.map(String).join(" "));
  });
});

afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
  vi.restoreAllMocks();
});

describe("adminCreateUser failures", () => {
  it("returns the new user's id", async () => {
    fetchMock
      .mockResolvedValueOnce(signedIn())
      .mockResolvedValueOnce(answer(200, { user: { id: "u1" } }));
    expect(await createUser()).toEqual({ data: { id: "u1" }, error: null });
    expect(logged).toEqual([]);
  });

  // The codes below are what Neon Auth answered on a test branch.
  it.each([
    [400, "USER_ALREADY_EXISTS_USE_ANOTHER_EMAIL", "email_exists"],
    [400, "PASSWORD_TOO_SHORT", "password_rejected"],
    [400, "PASSWORD_TOO_LONG", "password_rejected"],
    [403, "YOU_ARE_NOT_ALLOWED_TO_CREATE_USERS", "admin_login"],
    [503, undefined, "unreachable"],
    [429, undefined, "unreachable"],
    [400, "SOMETHING_NEW", "unknown"],
  ])("reads %i %s as %s", async (status, code, reason) => {
    fetchMock
      .mockResolvedValueOnce(signedIn())
      .mockResolvedValueOnce(answer(status, { code, message: "No." }));
    expect((await createUser()).error?.reason).toBe(reason);
  });

  it("reports an admin login that is not set up, without calling Neon", async () => {
    vi.stubEnv("NEON_AUTH_ADMIN_PASSWORD", "");
    expect((await createUser()).error?.reason).toBe("admin_login");
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("reports an admin login that Neon refuses", async () => {
    fetchMock.mockResolvedValue(
      answer(401, { code: "INVALID_EMAIL_OR_PASSWORD" }),
    );
    expect((await createUser()).error?.reason).toBe("admin_login");
  });

  it("does not blame the admin login when Neon is down", async () => {
    fetchMock.mockResolvedValue(answer(502, null));
    expect((await createUser()).error?.reason).toBe("unreachable");
  });

  it.each(["sign-in", "request"])(
    "returns a network failure in the %s instead of throwing",
    async (step) => {
      if (step === "request") {
        fetchMock.mockResolvedValueOnce(signedIn());
      }
      fetchMock.mockRejectedValue(
        new TypeError("fetch failed", {
          cause: Object.assign(new Error("dns"), { code: "ENOTFOUND" }),
        }),
      );
      expect((await createUser()).error?.reason).toBe("unreachable");
      expect(logged.join()).toContain("ENOTFOUND");
    },
  );

  it("logs the cause and a reference, but no password or cookie", async () => {
    fetchMock.mockResolvedValueOnce(signedIn()).mockResolvedValueOnce(
      answer(400, {
        code: "SOMETHING_NEW",
        message: `Password ${PASSWORD} for asha@example.test is odd`,
      }),
    );
    const { error } = await createUser();
    const log = logged.join("\n");
    expect(error?.ref).toMatch(/^[0-9a-f]{8}$/);
    expect(log).toContain(error?.ref ?? "missing");
    expect(log).toContain("SOMETHING_NEW");
    expect(log).toContain("create-user");
    for (const secret of [PASSWORD, ADMIN_PASSWORD, "asha@", "abc"]) {
      expect(log).not.toContain(secret);
    }
  });
});

describe("closeLogin", () => {
  async function close(outcome: "archived" | "deleted") {
    vi.resetModules();
    const { closeLogin } = await import("@/lib/auth/admin");
    return closeLogin("u1", outcome);
  }
  const calls = () =>
    fetchMock.mock.calls
      .map(([url]) => String(url).split("/admin/")[1])
      .filter(Boolean);

  it("removes the login of someone with no history", async () => {
    fetchMock
      .mockResolvedValueOnce(signedIn())
      .mockResolvedValueOnce(answer(200, { success: true }));
    expect((await close("deleted")).error).toBeNull();
    expect(calls()).toEqual(["remove-user"]);
  });

  it("bans, signs out and renames the login of someone with history", async () => {
    fetchMock.mockImplementation(async (url) =>
      String(url).includes("/sign-in/") ? signedIn() : answer(200, {}),
    );
    expect((await close("archived")).error).toBeNull();
    expect(calls()).toEqual([
      "ban-user",
      "revoke-user-sessions",
      "update-user",
    ]);
    const body = JSON.parse(String(fetchMock.mock.calls.at(-1)?.[1]?.body));
    expect(body).toEqual({
      userId: "u1",
      data: { email: "deleted-u1@deleted.invalid" },
    });
  });

  it("still tries every step after one fails, and reports the failure", async () => {
    fetchMock.mockImplementation(async (url) => {
      if (String(url).includes("/sign-in/")) return signedIn();
      return String(url).endsWith("/ban-user")
        ? answer(500, null)
        : answer(200, {});
    });
    expect((await close("archived")).error?.reason).toBe("unreachable");
    expect(calls()).toEqual([
      "ban-user",
      "revoke-user-sessions",
      "update-user",
    ]);
  });
});
