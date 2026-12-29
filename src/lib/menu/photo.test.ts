import { describe, expect, it, vi } from "vitest";

import {
  chooseEncoding,
  fitWithin,
  PHOTO_TARGET_BYTES,
  type Encode,
} from "@/lib/menu/photo";

const blob = (size: number, type: string) =>
  new Blob([new Uint8Array(size)], { type });

describe("fitWithin", () => {
  it("shrinks the longest side and never enlarges", () => {
    expect(fitWithin(4000, 3000)).toEqual({ width: 1200, height: 900 });
    expect(fitWithin(3000, 4000)).toEqual({ width: 900, height: 1200 });
    expect(fitWithin(300, 200)).toEqual({ width: 300, height: 200 });
    expect(fitWithin(5000, 1)).toEqual({ width: 1200, height: 1 });
  });
});

describe("chooseEncoding", () => {
  it("stops at the first encoding under the target", async () => {
    const encode = vi.fn<Encode>(async (_side, type, quality) =>
      blob(quality > 0.75 ? 300_000 : 150_000, type),
    );
    const chosen = await chooseEncoding(encode);
    expect(chosen?.size).toBeLessThanOrEqual(PHOTO_TARGET_BYTES);
    expect(chosen?.type).toBe("image/webp");
    expect(encode).toHaveBeenCalledTimes(2);
  });

  it("uses JPEG when the browser cannot write WebP", async () => {
    const chosen = await chooseEncoding(async (_side, type) =>
      blob(100_000, type === "image/webp" ? "image/png" : type),
    );
    expect(chosen?.type).toBe("image/jpeg");
  });

  it("keeps the smallest result when none reaches the target", async () => {
    const chosen = await chooseEncoding(async (side, type) =>
      blob(side === 900 ? 400_000 : 900_000, type),
    );
    expect(chosen?.size).toBe(400_000);
  });

  it("gives up when nothing fits the upload limit", async () => {
    expect(
      await chooseEncoding(async (_side, type) => blob(3_000_000, type)),
    ).toBeNull();
    expect(await chooseEncoding(async () => null)).toBeNull();
  });
});
