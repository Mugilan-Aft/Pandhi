import {
  cp,
  mkdtemp,
  readFile,
  readdir,
  rm,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";

import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import {
  OFFLINE_MAX_MS,
  recallStaff,
  rememberStaff,
  type OfflineStaff,
} from "@/lib/offline/identity";
import { createReachability } from "@/lib/offline/reachability";
import { snapshotFetch } from "@/lib/offline/snapshot";
import { createVault, type KeySealer } from "@/lib/offline/vault";

/** Stands in for Windows: opens only what the same "PC" sealed. */
function pc(id: number): KeySealer {
  return {
    seal: async (plain) =>
      Buffer.concat([Buffer.from([id]), plain.map((byte) => byte ^ id)]),
    open: async (sealed) => {
      if (sealed[0] !== id) {
        throw new Error("other PC");
      }
      return Buffer.from(sealed.subarray(1).map((byte) => byte ^ id));
    },
  };
}

const NOW = Date.parse("2026-12-08T10:00:00Z");
const DAY = 24 * 60 * 60 * 1000;
const cashier: OfflineStaff = {
  userId: "user-1",
  email: "cashier@example.test",
  restaurantId: "shop-1",
  role: "cashier",
  displayName: "Asha",
};

let dir: string;
beforeEach(async () => {
  dir = await mkdtemp(path.join(tmpdir(), "pos-vault-"));
});
afterEach(() => rm(dir, { recursive: true, force: true }));

describe("vault", () => {
  it("keeps values encrypted on disk and reads them back", async () => {
    await createVault(dir, pc(7)).write("staff", cashier);
    for (const file of await readdir(dir)) {
      expect(await readFile(path.join(dir, file), "latin1")).not.toMatch(
        /cashier@example|Asha/,
      );
    }
    expect(await createVault(dir, pc(7)).read("staff")).toEqual(cashier);
  });

  it("is unreadable on another PC, when changed, or under another name", async () => {
    await createVault(dir, pc(7)).write("staff", cashier);
    const copy = `${dir}-copy`;
    await cp(dir, copy, { recursive: true });
    try {
      expect(await createVault(copy, pc(9)).read("staff")).toBeNull();
    } finally {
      await rm(copy, { recursive: true, force: true });
    }
    const bytes = await readFile(path.join(dir, "staff.bin"));
    await writeFile(path.join(dir, "other.bin"), bytes);
    expect(await createVault(dir, pc(7)).read("other")).toBeNull();
    bytes[bytes.length - 1] ^= 1;
    await writeFile(path.join(dir, "staff.bin"), bytes);
    expect(await createVault(dir, pc(7)).read("staff")).toBeNull();
  });

  it("forgets everything on clear, and refuses odd names", async () => {
    const vault = createVault(dir, pc(7));
    await vault.write("staff", cashier);
    await vault.clear();
    expect(await vault.read("staff")).toBeNull();
    await expect(vault.write("../x", 1)).rejects.toThrow();
  });
});

describe("offline staff", () => {
  const setup = async () => {
    const vault = createVault(dir, pc(7));
    await rememberStaff(vault, "cookie-a", cashier, NOW);
    return vault;
  };

  it("accepts the same sign-in for seven days", async () => {
    const vault = await setup();
    expect(await recallStaff(vault, "cookie-a", NOW + 6 * DAY)).toMatchObject({
      staff: cashier,
      verifiedAt: NOW,
    });
    expect(
      await recallStaff(vault, "cookie-a", NOW + OFFLINE_MAX_MS + 1),
    ).toEqual({ staff: null, reason: "too_old" });
  });

  it("refuses another session, no session, and an empty till", async () => {
    const vault = await setup();
    expect((await recallStaff(vault, "cookie-b", NOW)).reason).toBe(
      "other_session",
    );
    expect((await recallStaff(vault, undefined, NOW)).reason).toBe("none");
    await vault.clear();
    expect((await recallStaff(vault, "cookie-a", NOW)).reason).toBe("none");
  });

  it("notices a clock moved back to stretch the seven days", async () => {
    const vault = await setup();
    expect((await recallStaff(vault, "cookie-a", NOW + 5 * DAY)).staff).toEqual(
      cashier,
    );
    expect((await recallStaff(vault, "cookie-a", NOW + DAY)).reason).toBe(
      "clock_moved_back",
    );
  });

  it("follows a role change at the next online check", async () => {
    const vault = await setup();
    await rememberStaff(
      vault,
      "cookie-a",
      { ...cashier, role: "captain" },
      NOW + 1000,
    );
    expect((await recallStaff(vault, "cookie-a", NOW + 2000)).staff?.role).toBe(
      "captain",
    );
  });
});

describe("reachability", () => {
  it("asks twice before saying offline, and answers at once while offline", async () => {
    let now = NOW;
    let up = true;
    const probe = vi.fn(async () => up);
    const reach = createReachability(probe, () => now);
    expect(await reach.isOffline()).toBe(false);
    expect(await reach.isOffline()).toBe(false);
    expect(probe).toHaveBeenCalledTimes(1);

    up = false;
    now += 11_000;
    expect(await reach.isOffline()).toBe(true);
    expect(probe).toHaveBeenCalledTimes(3);

    up = true;
    now += 5_000;
    expect(await reach.isOffline()).toBe(true);
    await vi.waitFor(async () => expect(await reach.isOffline()).toBe(false));
  });

  it("forgives one dropped connection", async () => {
    const probe = vi.fn().mockResolvedValueOnce(false).mockResolvedValue(true);
    expect(await createReachability(probe).isOffline()).toBe(false);
  });
});

describe("saved page data", () => {
  const URL_A = "https://api.test/rest/v1/menu_items?select=id";

  it("serves the last good answer offline, per user and request", async () => {
    const vault = createVault(dir, pc(7));
    let offline = false;
    const fetchFn = vi.fn(async () =>
      Response.json([{ id: 1 }], {
        headers: { "content-range": "0-0/1", "set-cookie": "x=1" },
      }),
    );
    const onUsed = vi.fn();
    const make = (userId: string) =>
      snapshotFetch({
        vault,
        userId,
        isOffline: async () => offline,
        recheck: async () => offline,
        onUsed,
        fetchFn: fetchFn as unknown as typeof fetch,
        now: () => NOW,
      });
    expect(await (await make("u1")(URL_A)).json()).toEqual([{ id: 1 }]);
    await vi.waitFor(async () => expect((await readdir(dir)).length).toBe(2));

    offline = true;
    const again = await make("u1")(URL_A);
    expect(await again.json()).toEqual([{ id: 1 }]);
    expect(again.headers.get("content-range")).toBe("0-0/1");
    expect(again.headers.get("set-cookie")).toBeNull();
    expect(onUsed).toHaveBeenCalledWith(NOW);
    expect(fetchFn).toHaveBeenCalledTimes(1);
    await expect(make("u2")(URL_A)).rejects.toThrow("not been loaded");
    await expect(make("u1")(`${URL_A}&x=1`)).rejects.toThrow();
  });

  it("keeps server errors as errors and does not save them", async () => {
    const vault = createVault(dir, pc(7));
    const call = snapshotFetch({
      vault,
      userId: "u1",
      isOffline: async () => false,
      recheck: async () => false,
      fetchFn: (async () =>
        new Response("{}", { status: 403 })) as unknown as typeof fetch,
    });
    expect((await call(URL_A)).status).toBe(403);
    expect(await readdir(dir)).toEqual([]);
  });
});
