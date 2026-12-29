import { describe, expect, it } from "vitest";

import {
  buildEscPosSlip,
  buildEscPosSlipSync,
  classifySlipLines,
  splitSlipHeader,
} from "@/lib/pos/escpos";
import {
  TAMIL_FOOTER_FALLBACK,
  tamilFooterMarker,
  tamilMarker,
} from "@/lib/pos/tamil-text";

const sample = [
  "                   ANNAMITHRA                   ",
  "                 1 Fixture Lane                 ",
  "              GST-33AABCU9603R1ZX              ",
  "------------------------------------------------",
  "Token No.: 37",
  "Item                   Qty.     Price     Amount",
  "Grand Total                           Rs. 100.00",
  "------------------------------------------------",
].join("\n");

describe("splitSlipHeader", () => {
  it("cuts the shop header above the first dashed rule", () => {
    const { header, body } = splitSlipHeader(sample);
    expect(header.map((line) => line.trim())).toEqual([
      "ANNAMITHRA",
      "1 Fixture Lane",
      "GST-33AABCU9603R1ZX",
    ]);
    expect(body[0]).toMatch(/^-{8,}$/);
    expect(body.some((line) => line.includes("Grand Total"))).toBe(true);
  });
});

describe("classifySlipLines", () => {
  it("marks shop, token, item head and grand for bold/size", () => {
    const kinds = classifySlipLines(sample);
    expect(kinds[0]).toBe("shop");
    expect(kinds).toContain("token");
    expect(kinds).toContain("itemHead");
    expect(kinds).toContain("grand");
  });
});

describe("buildEscPosSlip", () => {
  it("centres the header and applies bold/size hierarchy", async () => {
    const bytes = await buildEscPosSlip(sample);
    // ESC @ init
    expect(bytes[0]).toBe(0x1b);
    expect(bytes[1]).toBe(0x40);
    // ESC a 1 — centre align before the name
    expect(bytes.includes(Buffer.from([0x1b, 0x61, 0x01]))).toBe(true);
    // ESC E 1 — bold on (shop / token / grand)
    expect(bytes.includes(Buffer.from([0x1b, 0x45, 0x01]))).toBe(true);
    // GS ! 0x11 — double-height + double-width (shop name + grand total)
    expect(bytes.includes(Buffer.from([0x1d, 0x21, 0x11]))).toBe(true);
    // ESC M 1 — Font B for address / GST
    expect(bytes.includes(Buffer.from([0x1b, 0x4d, 0x01]))).toBe(true);
    expect(bytes.includes(Buffer.from("ANNAMITHRA", "ascii"))).toBe(true);
    expect(bytes.includes(Buffer.from("Token No.: 37", "ascii"))).toBe(true);
    // GS V A … cut
    expect(
      bytes.subarray(-4).equals(Buffer.from([0x1d, 0x56, 0x41, 0x10])),
    ).toBe(true);
  });

  it("rasters Tamil footer or falls back to transliteration", async () => {
    const tamil = "நன்றி! மீண்டும் வருக!";
    const slip = [
      "ANNAMITHRA",
      "------------------------------------------------",
      tamilFooterMarker(tamil),
      "Powered by The Plot Infotech",
    ].join("\n");
    const bytes = await buildEscPosSlip(slip);
    // Never emit Tamil UTF-8 as plain text bytes in the job.
    expect(bytes.includes(Buffer.from(tamil, "utf8"))).toBe(false);
    const hasRaster = bytes.includes(Buffer.from([0x1d, 0x76, 0x30]));
    const hasFallback = bytes.includes(
      Buffer.from(TAMIL_FOOTER_FALLBACK, "ascii"),
    );
    expect(hasRaster || hasFallback).toBe(true);
  }, 30_000);

  it("rasters Tamil address as small bold (same size family, true Bold TTF)", async () => {
    const address = "முகவரி சோதனை 638656";
    const slip = [
      tamilMarker("அன்னமித்ரா", "shop"),
      tamilMarker(address, "small"),
      "------------------------------------------------",
      "Bill No.: TC/2026-27/000041",
      "Grand Total                           Rs. 100.00",
    ].join("\n");
    const bytes = await buildEscPosSlip(slip);
    expect(bytes.includes(Buffer.from(address, "utf8"))).toBe(false);
    expect(bytes.includes(Buffer.from([0x1d, 0x76, 0x30]))).toBe(true);
    expect(
      bytes.includes(Buffer.from("Bill No.: TC/2026-27/000041", "ascii")),
    ).toBe(true);
    // Bold on for the Bill No. line (ESC E 1).
    expect(bytes.includes(Buffer.from([0x1b, 0x45, 0x01]))).toBe(true);
    let rasters = 0;
    for (let i = 0; i < bytes.length - 2; i++) {
      if (bytes[i] === 0x1d && bytes[i + 1] === 0x76 && bytes[i + 2] === 0x30) {
        rasters += 1;
      }
    }
    expect(rasters).toBeGreaterThanOrEqual(2);
  });

  it("prints the amount due as large as the Grand Total", () => {
    const kinds = classifySlipLines(
      [
        "ANNAMITHRA",
        "------------------------------------------------",
        "Amount due                            Rs. 100.00",
      ].join("\n"),
    );
    expect(kinds[2]).toBe("grand");
  });

  it("prints the kitchen's token large", () => {
    const kinds = classifySlipLines(
      ["ANNAMITHRA", "-".repeat(48), "TOKEN 37"].join(String.fromCharCode(10)),
    );
    expect(kinds[2]).toBe("grand");
  });

  it("sync builder rejects Tamil markers", () => {
    expect(() =>
      buildEscPosSlipSync(`x\n${tamilFooterMarker("நன்றி")}\n`),
    ).toThrow(/buildEscPosSlip/);
  });
});
