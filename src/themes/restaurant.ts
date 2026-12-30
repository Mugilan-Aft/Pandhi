import { logoUrl } from "../lib/restaurant/logo";
import { themePalette, type ThemePalette } from "@astryxdesign/core/palette";
import { defineTheme } from "@astryxdesign/core/theme";
import { neutralTheme } from "@astryxdesign/theme-neutral";

/**
 * PANDHI Maroon Design System:
 * - Primary Maroon: #77050F (buttons, active tab, active category, active sidebar)
 * - Maroon Hover: #5E040C, Soft Maroon Tint: #F8E9E9
 * - Warm Cream Page: #F3EBE1, Panels: #FFFBF5, Borders: #E6D8C8
 * - Text: #2B1B1B, Secondary Text: #6B5B57
 * - Shift Warning Amber: #F3D675
 * - Secondary buttons: white (#FFFBF5) with border (#E6D8C8) and dark text (#2B1B1B)
 */
export const staffPalette = {
  page: "#F3EBE1",
  surface: "#FFFBF5",
  primary: "#77050F",
  primaryHover: "#5E040C",
  accentStrong: "#77050F",
  accentTint: "#F8E9E9",
  confirm: "#77050F",
  text: "#2B1B1B",
  muted: "#6B5B57",
  line: "#E6D8C8",
  coral: "#B91C1C",
  salmon: "#F8E9E9",
  ochre: "#F3D675",
  chartYellow: "#F3D675",
  gaugeLime: "#77050F",
  darkPage: "#1F1918",
  darkSurface: "#302522",
  darkText: "#F3EBE1",
  darkMuted: "#C9BDB0",
  disabledBg: "#E9E1D8",
  /** Earlier sample brands. Treated as unset so the PANDHI palette stays. */
  retiredPrimary: "#8C3A2F",
  retiredForest: "#075A2E",
  retiredLime: "#8ED937",
} as const;

/** Brand settings for one restaurant. Primary and accent are #RRGGBB seeds. */
export type RestaurantBrandSettings = {
  primary: string;
  accent: string;
  logo: string;
};

/**
 * Defaults until a restaurant stores its own primary, accent, and logo.
 * This file is the theme layer: the only place a brand hex is written.
 */
export const restaurantBrand = {
  primary: staffPalette.primary,
  accent: staffPalette.coral,
  logo: "/brand/pandhi-logo.png",
} satisfies RestaurantBrandSettings;

/** A settings color the theme test uses to prove the seed is replaced. */
export const themeProbe = {
  primary: "#123456",
  accent: "#654321",
  logo: "/brand/probe.svg",
} satisfies RestaurantBrandSettings;

/** Page grey, kept inside the theme layer for the browser chrome. */
export const pwaThemeColor = staffPalette.page;

const fontTokens = {
  // Noto Sans Tamil covers Tamil in inputs/labels; Latin stays on Jakarta.
  "--font-family-body":
    "var(--font-jakarta), var(--font-noto-tamil), \"Noto Sans Tamil\", sans-serif",
  "--font-family-heading":
    "var(--font-jakarta), var(--font-noto-tamil), \"Noto Sans Tamil\", sans-serif",
} as const;

const coarseFont = {
  rules: [
    {
      when: { width: { below: "lg" as const } },
      value: { tokens: fontTokens },
    },
    {
      when: { width: { from: "lg" as const } },
      value: { tokens: fontTokens },
    },
  ],
};

const shapeTokens = {
  "--border-width": "1px",
  // Controls are slightly rounded rectangles, not pills; cards and dialogs
  // a step rounder. Only avatars, count badges, the spinner and radio or
  // checkbox marks stay fully round (they use --radius-full).
  "--radius-element": "12px",
  "--radius-control": "12px",
  "--radius-inner": "8px",
  "--radius-container": "16px",
  "--radius-page": "16px",
  "--size-element-md": "44px",
  "--size-element-lg": "48px",
  "--shadow-low": "0 1px 2px rgba(43, 27, 27, 0.05)",
  "--shadow-med": "0 4px 12px rgba(43, 27, 27, 0.06)",
  "--shadow-high": "0 8px 24px rgba(43, 27, 27, 0.08)",
  "--focus-outline-width": "2px",
  "--focus-outline-offset": "2px",
  ...fontTokens,
  // 16px body, 14px+ labels, readable scale.
  "--text-body-size": "1rem",
  "--text-label-size": "0.875rem",
  "--text-supporting-size": "0.8125rem",
  "--text-heading-2-size": "1.125rem",
  "--text-heading-3-size": "1.0625rem",
} as const;

function pair(light: string, dark: string): [string, string] {
  return [light, dark];
}

function darkOf(tokens: ThemePalette["tokens"], name: string): string {
  const pair = tokens[name];
  if (!pair) {
    throw new Error(`Missing palette token ${name}`);
  }
  return pair[1];
}

function themeFields(brand: RestaurantBrandSettings) {
  const generated = themePalette({
    accent: brand.primary,
    neutral: staffPalette.muted,
    danger: brand.accent,
    warning: staffPalette.ochre,
    success: staffPalette.confirm,
    recipe: "astryx-oklch-v2",
  });
  const dark = (name: string) => darkOf(generated.tokens, name);

  return {
    palette: generated,
    localTokens: {
      "--logo": `url("${brand.logo}")`,
      "--color-salmon": `light-dark(${staffPalette.salmon}, ${dark("--color-error-muted")})`,
      "--color-chart-yellow": `light-dark(${staffPalette.chartYellow}, ${dark("--color-warning")})`,
      "--color-gauge-lime": `light-dark(${staffPalette.gaugeLime}, ${dark("--color-success")})`,
      "--color-confirm": `light-dark(${staffPalette.confirm}, ${dark("--color-success")})`,
      "--color-on-confirm": `light-dark(${staffPalette.surface}, ${dark("--color-on-accent")})`,
      "--color-accent-tint": `light-dark(${staffPalette.accentTint}, ${dark("--color-accent-muted")})`,
      "--color-accent-strong": `light-dark(${staffPalette.accentStrong}, ${dark("--color-accent")})`,
      "--color-primary-hover": `light-dark(${staffPalette.primaryHover}, ${dark("--color-accent")})`,
      "--color-disabled-bg": `light-dark(${staffPalette.disabledBg}, ${staffPalette.darkSurface})`,
      "--color-disabled-text": `light-dark(${staffPalette.muted}, ${staffPalette.darkMuted})`,
    },
    tokens: {
      ...shapeTokens,
      "--color-background-body": pair(
        staffPalette.page,
        staffPalette.darkPage,
      ),
      "--color-background-surface": pair(
        staffPalette.surface,
        staffPalette.darkSurface,
      ),
      "--color-background-card": pair(
        staffPalette.surface,
        staffPalette.darkSurface,
      ),
      "--color-text-primary": pair(
        staffPalette.text,
        staffPalette.darkText,
      ),
      "--color-text-secondary": pair(
        staffPalette.muted,
        staffPalette.darkMuted,
      ),
      "--color-icon-primary": pair(
        staffPalette.text,
        staffPalette.darkText,
      ),
      "--color-icon-secondary": pair(
        staffPalette.muted,
        staffPalette.darkMuted,
      ),
      "--color-accent": pair(
        brand.primary,
        brand.primary === staffPalette.primary
          ? staffPalette.accentTint
          : dark("--color-accent"),
      ),
      "--color-on-accent": pair(
        staffPalette.surface,
        brand.primary === staffPalette.primary
          ? staffPalette.text
          : dark("--color-on-accent"),
      ),
      "--color-border": pair(staffPalette.line, staffPalette.darkSurface),
      "--color-border-emphasized": pair(
        staffPalette.text,
        staffPalette.darkMuted,
      ),
      "--color-error": pair(brand.accent, dark("--color-error")),
      "--color-warning": pair(staffPalette.ochre, dark("--color-warning")),
      "--color-success": pair(staffPalette.confirm, dark("--color-success")),
      "--focus-outline-color": pair(
        staffPalette.accentStrong,
        dark("--color-accent"),
      ),
    },
    typography: {
      scale: { base: 16, ratio: 1.2 },
      heading: { weight: "semibold" },
    },
    radius: { base: 4, multiplier: 1.5 },
    components: {
      button: {
        base: {
          borderRadius: "var(--radius-element)",
          fontSize: "0.875rem",
          fontWeight: "var(--font-weight-medium)",
        },
        "variant:primary": {
          backgroundColor: "var(--color-accent)",
          color: "var(--color-on-accent)",
        },
        "variant:secondary": {
          borderWidth: "var(--border-width)",
          borderStyle: "solid",
          borderColor: "var(--color-border)",
          backgroundColor: "var(--color-background-surface)",
          color: "var(--color-text-primary)",
        },
      },
      badge: {
        base: {
          fontSize: "0.75rem",
          fontWeight: "var(--font-weight-semibold)",
        },
      },
      card: {
        base: {
          borderRadius: "var(--radius-container)",
          boxShadow: "none",
          backgroundColor: "var(--color-background-surface)",
        },
      },
      tab: {
        base: {
          borderRadius: "var(--radius-inner)",
          color: "var(--color-text-primary)",
        },
        selected: {
          backgroundColor: "var(--color-accent)",
          color: "var(--color-on-accent)",
        },
      },
      "tab-list": {
        base: {
          backgroundColor: "var(--color-background-muted)",
          borderRadius: "var(--radius-element)",
        },
      },
      // Dialog titles are 20/600. Set on the header row, not the title, so
      // the close button's centring (which reads this size) stays aligned.
      "dialog-header": {
        base: {
          "--text-heading-2-size": "1.25rem",
        },
      },
    },
    adaptations: coarseFont,
  };
}

/** Runtime theme for a restaurant's stored primary, accent, and logo. */
export function themeForRestaurant(brand: RestaurantBrandSettings) {
  const fields = themeFields(brand);
  return defineTheme({
    name: "restaurant",
    extends: neutralTheme,
    palette: fields.palette,
    localTokens: fields.localTokens,
    tokens: fields.tokens,
    typography: fields.typography,
    radius: fields.radius,
    components: fields.components,
    adaptations: fields.adaptations,
  });
}

const staffFields = themeFields(restaurantBrand);

export const restaurantTheme = defineTheme({
  name: "restaurant",
  extends: neutralTheme,
  palette: staffFields.palette,
  localTokens: staffFields.localTokens,
  tokens: staffFields.tokens,
  typography: staffFields.typography,
  radius: staffFields.radius,
  components: staffFields.components,
  adaptations: staffFields.adaptations,
});

const hexColour = /^#[0-9A-Fa-f]{6}$/;

function readHex(value: unknown): string | null {
  return typeof value === "string" && hexColour.test(value) ? value : null;
}

/**
 * Maps restaurant settings onto the staff palette.
 * A missing colour, or the retired sample primary, keeps the default.
 */
export function brandFromSettings(
  brand: unknown,
  logoPath: string | null,
): RestaurantBrandSettings {
  const record =
    brand && typeof brand === "object" && !Array.isArray(brand)
      ? (brand as Record<string, unknown>)
      : {};
  const primary = readHex(record.primary);
  const accent = readHex(record.accent);
  // An uploaded logo's public address, or "" for none: the header then
  // shows the first letter of the name. The old built-in placeholders
  // (brand/*.svg) count as none.
  const logo = logoUrl(logoPath) ?? "";

  return {
    primary:
      primary &&
      ![
        staffPalette.retiredPrimary,
        staffPalette.retiredForest,
        staffPalette.retiredLime,
      ].some((retired) => retired.toLowerCase() === primary.toLowerCase())
        ? primary
        : restaurantBrand.primary,
    accent: accent ?? restaurantBrand.accent,
    logo,
  };
}
