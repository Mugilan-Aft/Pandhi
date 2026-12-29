import { describe, expect, it } from "vitest";

import {
  TAMIL_FOOTER_FALLBACK,
  asciiShopName,
  containsTamil,
  englishShopName,
  footerTextForSlip,
  logoMarker,
  parseLogoMarker,
  parseTamilMarker,
  tamilFooterMarker,
  tamilMarker,
} from "@/lib/pos/tamil-text";

describe("tamil-text helpers", () => {
  it("detects Tamil script", () => {
    expect(containsTamil("நன்றி!")).toBe(true);
    expect(containsTamil("Nandri!")).toBe(false);
  });

  it("keeps English shop names and returns null for Tamil-only", () => {
    expect(asciiShopName("Annamithra")).toBe("Annamithra");
    expect(asciiShopName("அன்னமித்ரா")).toBeNull();
    expect(asciiShopName("அன்னமித்ரா Annamithra")).toBe("Annamithra");
    // Never invent RESTAURANT for a Tamil POS name.
    expect(englishShopName("அன்னமித்ரா")).toBe("அன்னமித்ரா");
  });

  it("replaces Tamil footer with transliteration for plain slips", () => {
    expect(footerTextForSlip("நன்றி! மீண்டும் வருக!")).toBe(
      TAMIL_FOOTER_FALLBACK,
    );
    expect(footerTextForSlip("Thank You")).toBe("Thank You");
  });

  it("round-trips Tamil and logo markers", () => {
    const marked = tamilFooterMarker("நன்றி!");
    expect(parseTamilMarker(marked)).toEqual({
      tamil: "நன்றி!",
      role: "footer",
    });
    expect(parseTamilMarker(tamilMarker("அன்னமித்ரா", "shop"))).toEqual({
      tamil: "அன்னமித்ரா",
      role: "shop",
    });
    expect(parseTamilMarker(tamilMarker("முகவரி 638656", "small"))).toEqual({
      tamil: "முகவரி 638656",
      role: "small",
    });
    const logo = logoMarker("https://example.test/menu/r/logo.jpg");
    expect(parseLogoMarker(logo)).toEqual({
      url: "https://example.test/menu/r/logo.jpg",
    });
  });
});
