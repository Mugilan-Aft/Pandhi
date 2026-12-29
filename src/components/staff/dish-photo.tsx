"use client";

import { HStack } from "@astryxdesign/core/Stack";
import { useState } from "react";

import { AppIcon, type AppIconName } from "@/components/icons/app-icon";

/**
 * A dish photo in a circle, or the same circle tinted with the dish's
 * category icon when there is no photo (or it fails to load), so every card
 * and order line lines up. Decorative: the surrounding label names the dish.
 */
export function DishPhoto({
  src,
  size = "card",
  icon = "dish",
}: {
  src: string | null | undefined;
  /** Shown on a tinted circle when there is no photo: the category's icon. */
  icon?: AppIconName;
  /** card: the POS product card. thumb: order lines and compact rows. */
  size?: "card" | "thumb";
}) {
  const [failedSrc, setFailedSrc] = useState<string | null>(null);
  const frame =
    size === "thumb" ? "pos-photo-image pos-photo-thumb" : "pos-photo-image";
  if (src && failedSrc !== src) {
    return (
      // eslint-disable-next-line @next/next/no-img-element -- dynamic menu storage URLs
      <img
        src={src}
        alt=""
        className={frame}
        onError={() => setFailedSrc(src)}
      />
    );
  }
  return (
    <HStack
      hAlign="center"
      vAlign="center"
      aria-hidden="true"
      className={`${frame} pos-photo-placeholder`}
    >
      <AppIcon name={icon} className="pos-photo-placeholder-icon" />
    </HStack>
  );
}
