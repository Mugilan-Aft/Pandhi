import { describe, expect, it } from "vitest";

import { rememberedEmail, rememberEmail } from "@/lib/auth/last-email";

describe("the email remembered on this computer", () => {
  it("is kept without spaces, and empty when there is none", () => {
    const map = new Map<string, string>();
    const store = {
      getItem: (key: string) => map.get(key) ?? null,
      setItem: (key: string, value: string) => void map.set(key, value),
    };
    expect(rememberedEmail(store)).toBe("");
    rememberEmail(" asha@example.test ", store);
    expect(rememberedEmail(store)).toBe("asha@example.test");
  });

  it("does not fail when the browser refuses storage", () => {
    const broken = {
      getItem: () => {
        throw new Error("denied");
      },
      setItem: () => {
        throw new Error("denied");
      },
    };
    expect(rememberedEmail(broken)).toBe("");
    expect(() => rememberEmail("a@b.c", broken)).not.toThrow();
  });
});
