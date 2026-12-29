import { Badge } from "@astryxdesign/core/Badge";
import { HStack } from "@astryxdesign/core/Stack";
import type { ReactNode } from "react";

import { countBadgeLabel } from "@/lib/ui/count-badge";

/**
 * Wraps a header button and overlaps its top-right corner with a small round
 * count. The button's own accessible name carries the count, so the badge is
 * hidden from screen readers.
 */
export function CountAnchor({
  count,
  tone,
  children,
}: {
  count: number;
  tone: "error" | "warning";
  children: ReactNode;
}) {
  const label = countBadgeLabel(count);
  return (
    <HStack gap={0} vAlign="center" className="staff-count-anchor">
      {children}
      {label ? (
        <Badge
          label={label}
          variant={tone}
          aria-hidden="true"
          className={`staff-count-badge staff-count-badge-${tone}`}
        />
      ) : null}
    </HStack>
  );
}
