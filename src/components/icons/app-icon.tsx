import { Icon } from "@astryxdesign/core/Icon";
import type { SVGProps } from "react";

/**
 * The app's one icon system. Astryx icons are used wherever Astryx has the
 * concept; the curated set below fills the gaps, all drawn on the same
 * 24px grid with a 1.75 stroke and round caps and joins, in currentColor.
 * Everything renders through the Astryx <Icon>, so sizes and colours come
 * from the theme: sm 16px (buttons, badges), md 20px (sidebar), lg 24px
 * (empty states). No other inline SVG icons anywhere in the app.
 */

type Glyph = (props: SVGProps<SVGSVGElement>) => React.JSX.Element;

function glyph(d: string): Glyph {
  function CuratedGlyph(props: SVGProps<SVGSVGElement>) {
    return (
      <svg
        viewBox="0 0 24 24"
        fill="none"
        stroke="currentColor"
        strokeWidth={1.75}
        strokeLinecap="round"
        strokeLinejoin="round"
        aria-hidden
        {...props}
      >
        <path d={d} />
      </svg>
    );
  }
  return CuratedGlyph;
}

/** The curated set: only concepts Astryx does not draw. */
const curated = {
  // Destinations
  pos: glyph(
    "M6 3h12v18l-2-1.5-2 1.5-2-1.5-2 1.5-2-1.5L6 21z M9 8h6 M9 12h6 M9 16h3",
  ),
  tables: glyph(
    "M7 9h10v3H7z M9 12v6 M15 12v6 M3 7v11 M3 14h3 M21 7v11 M21 14h-3",
  ),
  kitchen: glyph(
    "M7 18h10 M7 21h10 M7 18v-4.5a3.5 3.5 0 1 1 1.6-6.6 4 4 0 0 1 6.8 0 3.5 3.5 0 1 1 1.6 6.6V18",
  ),
  menu: glyph(
    "M12 6.5C10 5 7 4.5 3 5v13c4-.5 7 0 9 1.5 2-1.5 5-2 9-1.5V5c-4-.5-7 0-9 1.5z M12 6.5v13",
  ),
  inventory: glyph("M3 13h8v8H3z M13 13h8v8h-8z M8 3h8v8H8z"),
  customers: glyph(
    "M9 11a3 3 0 1 0 0-6 3 3 0 0 0 0 6z M3 20c.8-3 3-4.5 6-4.5 1.5 0 2.7.3 3.7 1 M17.5 21l-3-3a1.8 1.8 0 0 1 3-2 1.8 1.8 0 0 1 3 2z",
  ),
  team: glyph(
    "M12 11a3 3 0 1 0 0-6 3 3 0 0 0 0 6z M6 20c.6-2.8 2.9-4.5 6-4.5s5.4 1.7 6 4.5 M5.5 11a2.2 2.2 0 1 1 0-4.4 M18.5 11a2.2 2.2 0 1 0 0-4.4 M2 18c.3-1.6 1.3-2.8 2.8-3.3 M22 18c-.3-1.6-1.3-2.8-2.8-3.3",
  ),
  reports: glyph("M4 20h16 M7 16v-5 M12 16V6 M17 16V9"),
  bills: glyph("M7 3h7l5 5v13H7z M14 3v5h5 M10 13h6 M10 17h4"),
  dashboard: glyph("M4 4h7v7H4z M13 4h7v4h-7z M13 10h7v10h-7z M4 13h7v7H4z"),
  settings: glyph(
    "M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6z M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z",
  ),
  restaurant: glyph(
    "M4 10v10h16V10 M3 6l1.5-3h15L21 6v2a3 3 0 0 1-6 0 3 3 0 0 1-6 0 3 3 0 0 1-6 0z M10 20v-5h4v5",
  ),
  floors: glyph("M3 3h18v18H3z M3 12h7 M14 3v6 M14 13v8 M10 12v3"),
  attendance: glyph("M7 3v3 M17 3v3 M4 6h16v15H4z M4 10h16 M9 15l2 2 4-4"),
  purchasing: glyph(
    "M3 6h11v10H3z M14 9h4l3 3v4h-7 M7.5 19a1.5 1.5 0 1 0 0-3 1.5 1.5 0 0 0 0 3z M17.5 19a1.5 1.5 0 1 0 0-3 1.5 1.5 0 0 0 0 3z",
  ),
  expenses: glyph(
    "M4 7h15a1 1 0 0 1 1 1v11H5a1 1 0 0 1-1-1V6a2 2 0 0 1 2-2h11v3 M16 13h2",
  ),
  audit: glyph("M12 3l8 3v6c0 4.5-3.4 8-8 9-4.6-1-8-4.5-8-9V6z M9 12l2 2 4-4"),
  signOut: glyph("M10 5H5v14h5 M14 8l4 4-4 4 M18 12H9"),
  // Actions
  add: glyph("M12 5v14 M5 12h14"),
  remove: glyph("M5 12h14"),
  edit: glyph("M4 20h4L19 9l-4-4L4 16z M14 6l4 4"),
  delete: glyph("M4 7h16 M9 7V4h6v3 M6 7l1 13h10l1-13 M10 11v6 M14 11v6"),
  notifications: glyph("M6 16v-5a6 6 0 0 1 12 0v5l2 2H4z M10 20a2 2 0 0 0 4 0"),
  requests: glyph("M4 17a8 8 0 0 1 16 0 M2.5 17h19 M12 9V7 M10 7h4 M4 20h16"),
  refresh: glyph(
    "M20 12a8 8 0 0 1-13.7 5.7M4 12a8 8 0 0 1 13.7-5.7M20 5v5h-5M4 19v-5h5",
  ),
  soundOn: glyph(
    "M11 5 6 9H2v6h4l5 4V5Z M15.5 8.5a5 5 0 0 1 0 7 M18.5 5.5a9 9 0 0 1 0 13",
  ),
  soundOff: glyph("M11 5 6 9H2v6h4l5 4V5Z m11 4-6 6 m0-6 6 6"),
  // Dishes without a photo
  dish: glyph("M3 17h18 M5 17a7 7 0 0 1 14 0 M12 8V6.5 M10.5 6.5h3 M4 20h16"),
  cutlery: glyph(
    "M7 3v8 M5 3v4a2 2 0 0 0 4 0V3 M7 11v10 M17 3c-1.7 0-3 2-3 5v5h3 M17 3v18",
  ),
  drink: glyph(
    "M5 8h12v5a6 6 0 0 1-12 0z M17 9h1.5a2.5 2.5 0 0 1 0 5H17 M8 3v2 M11 3v2 M14 3v2",
  ),
  dessert: glyph("M4 11h16a8 8 0 0 1-16 0z M8 11a4 4 0 0 1 8 0 M12 4.5V7"),
} satisfies Record<string, Glyph>;

/** Concepts Astryx draws itself. */
const astryx = {
  search: "search",
  close: "close",
  more: "moreHorizontal",
  filter: "funnel",
  shifts: "clock",
  check: "check",
  collapse: "chevronsLeft",
  expand: "chevronsRight",
  columns: "viewColumns",
  upload: "upload",
} as const;

export type AppIconName = keyof typeof curated | keyof typeof astryx;

export const APP_ICON_NAMES = [
  ...Object.keys(curated),
  ...Object.keys(astryx),
] as AppIconName[];

/** sm 16px: buttons and badges. md 20px: sidebar. lg 24px: empty states. */
export type AppIconSize = "sm" | "md" | "lg";

export function AppIcon({
  name,
  size = "sm",
  label,
  className,
}: {
  name: AppIconName;
  size?: AppIconSize;
  /** Only for a meaningful standalone icon; omit when text sits beside it. */
  label?: string;
  className?: string;
}) {
  const icon =
    name in astryx
      ? astryx[name as keyof typeof astryx]
      : curated[name as keyof typeof curated];
  return <Icon icon={icon} size={size} label={label} className={className} />;
}

/**
 * The icon for a dish without a photo, from its category name: drinks get
 * a cup, desserts a bowl, everything else cutlery.
 */
export function categoryIcon(
  categoryName: string | null | undefined,
): AppIconName {
  const name = (categoryName ?? "").toLowerCase();
  if (
    /(drink|beverage|juice|soda|shake|tea|coffee|lassi|cooler|mocktail)/.test(
      name,
    )
  ) {
    return "drink";
  }
  if (/(dessert|sweet|ice ?cream|cake|kulfi|payasam)/.test(name)) {
    return "dessert";
  }
  return "cutlery";
}
