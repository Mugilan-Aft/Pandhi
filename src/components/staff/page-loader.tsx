import { Spinner } from "@astryxdesign/core/Spinner";
import { VStack } from "@astryxdesign/core/Stack";
import type { CSSProperties } from "react";

import { PosLogo } from "@/components/staff/pos-logo";

export type PageLoaderVariant = "screen" | "content";

/**
 * The one loading indicator for pages and route changes.
 *
 * - "screen" centres in the viewport: the root page, login, and the staff
 *   shell before it has rendered.
 * - "content" fills the page body and centres there, so the rail and the
 *   top bar stay in place while a staff route loads.
 *
 * It fades in after 150ms (CSS only), so quick loads never flash it. The
 * wrapper is a polite status region; the spinner carries a visible label.
 *
 * The centring and background are inline, so the loader is centred even
 * before the stylesheet applies and whatever its parent's height. The
 * content variant is absolutely positioned: it fills .staff-page (the page
 * under the section tabs), or the whole viewport if the shell is not there
 * yet. It must not cover the tabs, or a click during loading is lost.
 */
const frame: Record<PageLoaderVariant, CSSProperties> = {
  screen: {
    position: "fixed",
    inset: 0,
    display: "grid",
    placeItems: "center",
    minHeight: "100dvh",
    backgroundColor: "var(--color-background-body)",
  },
  content: {
    position: "absolute",
    inset: 0,
    display: "grid",
    placeItems: "center",
    backgroundColor: "var(--color-background-surface)",
  },
};

export function PageLoader({
  variant = "content",
  label = "Loading",
  hasLogo = false,
}: {
  variant?: PageLoaderVariant;
  label?: string;
  /** The POS logo above the spinner, on staff screens only. */
  hasLogo?: boolean;
}) {
  return (
    <VStack
      gap={0}
      role="status"
      aria-live="polite"
      data-page-loader={variant}
      className={`page-loader page-loader-${variant}`}
      style={frame[variant]}
    >
      <VStack gap={4} hAlign="center">
        {hasLogo ? <PosLogo size={64} /> : null}
        <Spinner size="xl" label={label} />
      </VStack>
    </VStack>
  );
}
