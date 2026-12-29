import { describe, expect, it } from "vitest";

import { menuImageError } from "@/lib/menu/image";

describe("menuImageError", () => {
  it("rejects a type that is not on the allowlist", () => {
    expect(menuImageError({ type: "image/gif", size: 100 })).toBe(
      "Use a JPEG, PNG, or WebP image.",
    );
  });

  it("rejects a file over the size cap", () => {
    expect(menuImageError({ type: "image/png", size: 2_097_153 })).toBe(
      "Image must be 2 MB or smaller.",
    );
  });

  it("accepts a small webp", () => {
    expect(menuImageError({ type: "image/webp", size: 1000 })).toBeNull();
  });
});
