import { describe, expect, it } from "vitest";

import { needsReload } from "@/lib/auth/auth-channel";

describe("auth-changed messages", () => {
  it("reloads a tab when another user signs in on this computer", () => {
    expect(needsReload({ type: "signed-in", userId: "b" }, "a")).toBe(true);
  });

  it("does not reload the tab of the user who just signed in", () => {
    expect(needsReload({ type: "signed-in", userId: "a" }, "a")).toBe(false);
  });

  it("reloads every tab on sign-out", () => {
    expect(needsReload({ type: "signed-out" }, "a")).toBe(true);
  });

  it("ignores anything else", () => {
    expect(needsReload(null, "a")).toBe(false);
    expect(needsReload({ type: "other" }, "a")).toBe(false);
    expect(needsReload("signed-out", "a")).toBe(false);
  });
});
