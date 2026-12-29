import type { ReactNode } from "react";
import { Grid, GridSpan } from "@astryxdesign/core/Grid";

/**
 * Lays form fields out in columns of at least 240px with a 16px gap, so
 * short fields sit side by side instead of stretching across the page.
 * Field widths come from the field-size tokens in globals.css.
 */
export function FormGrid({ children }: { children: ReactNode }) {
  return (
    <Grid columns={{ minWidth: 240, repeat: "fill" }} gap={4}>
      {children}
    </Grid>
  );
}

/** A FormGrid cell that takes the whole row (notes, addresses). */
export function FormGridFull({ children }: { children: ReactNode }) {
  return <GridSpan columns="full">{children}</GridSpan>;
}

/**
 * Cards in two columns once there is room, as on Settings: one column on a
 * narrow window, two at 1280px and wider.
 */
export function CardGrid({ children }: { children: ReactNode }) {
  return (
    <Grid columns={{ minWidth: 360, max: 2 }} gap={4}>
      {children}
    </Grid>
  );
}
