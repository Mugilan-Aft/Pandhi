import { describe, expect, it } from "vitest";

import {
  imageSize,
  isStoredLogo,
  logoFileError,
  logoInitial,
  logoKey,
  logoSizeError,
  logoUrl,
  sniffLogoType,
  squareCrop,
} from "@/lib/restaurant/logo";

const RID = "11111111-1111-4111-8111-111111111111";

function png(width: number, height: number) {
  const bytes = new Uint8Array(33);
  bytes.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  bytes.set([0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52], 8);
  new DataView(bytes.buffer).setUint32(16, width);
  new DataView(bytes.buffer).setUint32(20, height);
  return bytes;
}

function jpeg(width: number, height: number) {
  // SOI, an APP0 segment, then SOF0 with height and width.
  return new Uint8Array([
    0xff,
    0xd8,
    0xff,
    0xe0,
    0x00,
    0x04,
    0x00,
    0x00,
    0xff,
    0xc0,
    0x00,
    0x11,
    0x08,
    height >> 8,
    height & 0xff,
    width >> 8,
    width & 0xff,
    0x03,
    0x00,
  ]);
}

function webpVp8x(width: number, height: number) {
  const bytes = new Uint8Array(30);
  bytes.set([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50]);
  bytes.set([0x56, 0x50, 0x38, 0x58], 12);
  const w = width - 1;
  const h = height - 1;
  bytes.set([w & 0xff, (w >> 8) & 0xff, (w >> 16) & 0xff], 24);
  bytes.set([h & 0xff, (h >> 8) & 0xff, (h >> 16) & 0xff], 27);
  return bytes;
}

describe("logo file rules", () => {
  it("accepts PNG, JPG and WebP up to 1 MB", () => {
    expect(logoFileError({ type: "image/png", size: 1000 })).toBeNull();
    expect(logoFileError({ type: "image/jpeg", size: 1024 * 1024 })).toBeNull();
    expect(logoFileError({ type: "image/webp", size: 5 })).toBeNull();
  });

  it("refuses SVG and other types", () => {
    expect(logoFileError({ type: "image/svg+xml", size: 100 })).toMatch(/SVG/);
    expect(logoFileError({ type: "image/gif", size: 100 })).not.toBeNull();
  });

  it("refuses files over 1 MB and empty files", () => {
    expect(logoFileError({ type: "image/png", size: 1024 * 1024 + 1 })).toBe(
      "The logo must be 1 MB or smaller.",
    );
    expect(logoFileError({ type: "image/png", size: 0 })).toBe(
      "That file is empty.",
    );
  });

  it("refuses images smaller than 128 x 128", () => {
    expect(logoSizeError({ width: 127, height: 400 })).toMatch(/128/);
    expect(logoSizeError({ width: 400, height: 100 })).toMatch(/128/);
    expect(logoSizeError({ width: 128, height: 128 })).toBeNull();
  });
});

describe("imageSize", () => {
  it("reads PNG, JPEG and WebP headers", () => {
    expect(imageSize(png(300, 200))).toEqual({ width: 300, height: 200 });
    expect(imageSize(jpeg(640, 480))).toEqual({ width: 640, height: 480 });
    expect(imageSize(webpVp8x(512, 256))).toEqual({ width: 512, height: 256 });
  });

  it("returns null for anything else", () => {
    expect(imageSize(new TextEncoder().encode("<svg></svg>"))).toBeNull();
    expect(imageSize(new Uint8Array([1, 2, 3]))).toBeNull();
  });

  it("knows the real format from the bytes", () => {
    expect(sniffLogoType(png(1, 1))).toBe("image/png");
    expect(sniffLogoType(jpeg(1, 1))).toBe("image/jpeg");
    expect(sniffLogoType(webpVp8x(1, 1))).toBe("image/webp");
    expect(sniffLogoType(new TextEncoder().encode("<svg/>"))).toBeNull();
  });
});

describe("square crop", () => {
  it("takes the centred square", () => {
    expect(squareCrop({ width: 400, height: 200 })).toEqual({
      x: 100,
      y: 0,
      side: 200,
    });
    expect(squareCrop({ width: 150, height: 301 })).toEqual({
      x: 0,
      y: 75,
      side: 150,
    });
  });
});

describe("logo paths", () => {
  it("names each upload with a timestamp under the restaurant", () => {
    expect(logoKey(RID, 1796241897699, "image/png")).toBe(
      `${RID}/logo-1796241897699.png`,
    );
    expect(logoKey(RID, 1796241897699, "image/jpeg")).toMatch(/\.jpg$/);
  });

  it("tells uploaded logos from the old built-in placeholders", () => {
    expect(isStoredLogo(`${RID}/logo-1796241897699.webp`)).toBe(true);
    expect(isStoredLogo("brand/harbour.svg")).toBe(false);
    expect(isStoredLogo(`${RID}/logo-1.png`)).toBe(false);
    expect(isStoredLogo(`../${RID}/logo-1796241897699.png`)).toBe(false);
    expect(isStoredLogo(null)).toBe(false);
  });

  it("builds the public address, or none for a placeholder", () => {
    expect(
      logoUrl(`${RID}/logo-1796241897699.png`, "https://storage.example.test/"),
    ).toBe(`https://storage.example.test/menu/${RID}/logo-1796241897699.png`);
    expect(logoUrl("brand/harbour.svg", "https://storage.example.test")).toBe(
      null,
    );
  });

  it("uses the first letter of the name when there is no logo", () => {
    expect(logoInitial("Annamithra")).toBe("A");
    expect(logoInitial("  test counter")).toBe("T");
    expect(logoInitial("")).toBe("?");
  });
});
