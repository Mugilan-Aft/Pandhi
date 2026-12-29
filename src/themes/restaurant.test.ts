import { resolveThemeTokens } from "@astryxdesign/core/theme/tokens";
import { describe, expect, it, vi } from "vitest";

import {
  brandFromSettings,
  restaurantBrand,
  restaurantTheme,
  staffPalette,
  themeForRestaurant,
  themeProbe,
} from "@/themes/restaurant";

describe("themeForRestaurant", () => {
  it("maps the staff palette and derives a different dark accent", () => {
    const light = resolveThemeTokens(restaurantTheme, { mode: "light" });
    const dark = resolveThemeTokens(restaurantTheme, { mode: "dark" });

    expect(light["--color-background-body"]).toBe(staffPalette.page);
    expect(light["--color-background-surface"]).toBe(staffPalette.surface);
    expect(light["--color-accent"]).toBe(staffPalette.primary);
    expect(light["--color-text-primary"]).toBe(staffPalette.text);
    expect(light["--color-text-secondary"]).toBe(staffPalette.muted);
    expect(light["--color-error"]).toBe(staffPalette.coral);
    // Square-ish corners: 8px controls, 12px cards and dialogs, round only
    // where --radius-full is asked for.
    expect(light["--radius-element"]).toBe("8px");
    expect(light["--radius-control"]).toBe("8px");
    expect(light["--radius-container"]).toBe("12px");
    expect(light["--radius-page"]).toBe("12px");
    expect(light["--radius-full"]).toBe("9999px");
    expect(light["--border-width"]).toBe("1px");
    expect(light["--color-on-accent"]).toBe(staffPalette.surface);
    expect(light["--color-success"]).toBe(staffPalette.confirm);
    expect(light["--focus-outline-color"]).toBe(staffPalette.accentStrong);
    expect(JSON.stringify(restaurantTheme.tokens)).toContain("--font-jakarta");
    expect(JSON.stringify(restaurantTheme.tokens)).toContain(
      "--font-noto-tamil",
    );
    expect(dark["--color-background-body"]).not.toBe(staffPalette.page);
    expect(dark["--color-accent"]).not.toBe(light["--color-accent"]);
    expect(dark["--color-on-accent"]).toMatch(/^#/);
  });

  it("uses the Cherry, Olive, and Butter PANDHI palette", () => {
    expect(staffPalette.primary).toBe("#76070D");
    expect(staffPalette.confirm).toBe("#52677A");
    expect(staffPalette.slateAccent).toBe("#91A9B7");
    expect(staffPalette.page).toBe("#F0E6DA");
    expect(staffPalette.surface).toBe("#FFFAF2");
    expect(staffPalette.accentTint).toBe("#FFEDAB");
    expect(staffPalette.text).toBe("#302522");
    expect(staffPalette.line).toBe("#DED1C1");
    expect(staffPalette.darkPage).toBe("#1F1918");
    expect(staffPalette.darkSurface).toBe("#302522");
    expect(staffPalette.darkText).toBe("#F0E6DA");
    expect(staffPalette.darkMuted).toBe("#C9BDB0");
    expect(restaurantBrand.primary).toBe(staffPalette.primary);
    expect(restaurantTheme.localTokens?.["--color-confirm"]).toContain(
      staffPalette.confirm,
    );
    expect(restaurantTheme.localTokens?.["--color-on-confirm"]).toContain(
      staffPalette.surface,
    );
    expect(restaurantTheme.localTokens?.["--color-accent-tint"]).toContain(
      staffPalette.accentTint,
    );
  });

  it("treats the old lime and forest seeds as unset", () => {
    for (const primary of [
      staffPalette.retiredLime,
      staffPalette.retiredForest,
      staffPalette.retiredPrimary,
    ]) {
      expect(brandFromSettings({ primary }, null).primary).toBe(
        restaurantBrand.primary,
      );
    }
  });

  it("maps the logo to the theme-local token", () => {
    expect(restaurantTheme.localTokens?.["--logo"]).toBe(
      `url("${restaurantBrand.logo}")`,
    );
  });

  it("maps a restaurant's stored colours and ignores the retired sample", () => {
    const themed = themeForRestaurant(themeProbe);
    const light = resolveThemeTokens(themed, { mode: "light" });

    expect(light["--color-accent"]).toBe(themeProbe.primary);
    expect(light["--color-error"]).toBe(themeProbe.accent);
    expect(themed.localTokens?.["--logo"]).toBe(`url("${themeProbe.logo}")`);

    const retired = brandFromSettings(
      { primary: staffPalette.retiredPrimary },
      null,
    );
    expect(retired.primary).toBe(restaurantBrand.primary);
    expect(retired.accent).toBe(restaurantBrand.accent);
    // No uploaded logo: the header shows the name's first letter.
    expect(retired.logo).toBe("");
    expect(brandFromSettings(null, "brand/harbour.svg").logo).toBe("");
  });

  it("points an uploaded logo at Object Storage", () => {
    vi.stubEnv("NEXT_PUBLIC_SUPABASE_URL", "https://example.supabase.co");
    const path = "11111111-1111-4111-8111-111111111111/logo-1796241897699.png";
    expect(brandFromSettings(null, path).logo).toMatch(
      new RegExp(`/menu/${path}$`),
    );
    vi.unstubAllEnvs();
  });
});
