import { describe, expect, it, vi } from "vitest";

import { guestPhotoProblem } from "@/lib/menu/guest-photos";

const BASE = "https://shop.storage.example.test";
const check = {
  storageBase: BASE as string | null,
  menuSite: "https://menu.example.test/",
  table: { name: "T 1", token: "secret-token" },
  itemWithPhoto: "item-1",
};
const menu = (imageUrl: string | null) =>
  vi.fn<typeof fetch>(async () =>
    Response.json({
      items: [
        { id: "item-0", imageUrl: null },
        { id: "item-1", imageUrl },
      ],
    }),
  );

describe("guestPhotoProblem", () => {
  it("is quiet when guests get the POS's own photo address", async () => {
    const fetchFn = menu(`${BASE}/menu/r1/item-1/photo.webp`);
    expect(await guestPhotoProblem(check, fetchFn)).toBeNull();
    expect(String(fetchFn.mock.calls[0]?.[0])).toBe(
      "https://menu.example.test/api/public/menu?table=T+1&token=secret-token",
    );
  });

  // The live site on 7 December 2026: a bucket that does not exist.
  it.each([
    "https://s3.ap-southeast-1.amazonaws.com/neon-storage/menu/r1/item-1/photo.webp",
    `${BASE}.evil.test/menu/r1/item-1/photo.webp`,
    null,
  ])("warns, with the setting to fix, when guests get %s", async (url) => {
    const problem = await guestPhotoProblem(check, menu(url));
    expect(problem).toContain("NEXT_PUBLIC_NEON_STORAGE_URL");
    expect(problem).toContain(BASE);
    expect(problem).not.toContain("secret-token");
  });

  it("warns when the POS itself has no usable storage address", async () => {
    const fetchFn = menu(null);
    expect(
      await guestPhotoProblem({ ...check, storageBase: null }, fetchFn),
    ).toContain("NEXT_PUBLIC_NEON_STORAGE_URL");
    expect(fetchFn).not.toHaveBeenCalled();
  });

  it("says nothing when it cannot tell", async () => {
    const good = menu(null);
    for (const missing of [
      { menuSite: undefined },
      { menuSite: "http://localhost:3001" },
      { table: null },
      { itemWithPhoto: null },
    ]) {
      expect(
        await guestPhotoProblem({ ...check, ...missing }, good),
      ).toBeNull();
    }
    expect(good).not.toHaveBeenCalled();
    for (const down of [
      vi.fn<typeof fetch>(async () => new Response("no", { status: 503 })),
      vi.fn<typeof fetch>(async () => new Response("<html>")),
      vi.fn<typeof fetch>(async () => Promise.reject(new TypeError("down"))),
      vi.fn<typeof fetch>(async () => Response.json({ items: [] })),
    ]) {
      expect(await guestPhotoProblem(check, down)).toBeNull();
    }
  });
});
