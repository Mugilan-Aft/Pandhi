import { existsSync } from "node:fs";
import path from "node:path";

import { describe, expect, it } from "vitest";

import { renderTamilEscPosRaster } from "@/lib/pos/tamil-raster";

describe("renderTamilEscPosRaster", () => {
  it(
    "emits GS v 0 when the bundled Tamil font is present",
    async () => {
      const font = path.join(
        process.cwd(),
        "assets",
        "fonts",
        "NotoSansTamil-Regular.ttf",
      );
      const bold = path.join(
        process.cwd(),
        "assets",
        "fonts",
        "NotoSansTamil-Bold.ttf",
      );
      expect(existsSync(font)).toBe(true);
      expect(existsSync(bold)).toBe(true);
      const bytes = await renderTamilEscPosRaster("நன்றி! மீண்டும் வருக!");
      expect(bytes).not.toBeNull();
      // GS v 0 m …
      expect(bytes!.includes(Buffer.from([0x1d, 0x76, 0x30]))).toBe(true);
      // Never embed Tamil UTF-8 as a text run in the raster header path.
      expect(bytes!.includes(Buffer.from("நன்றி", "utf8"))).toBe(false);
      const shop = await renderTamilEscPosRaster("அன்னமித்ரா", {
        fontSize: 40,
        bold: true,
      });
      expect(shop).not.toBeNull();
    },
    30_000,
  );

  it("returns null for ASCII-only input", async () => {
    expect(await renderTamilEscPosRaster("Nandri!")).toBeNull();
  });
});
