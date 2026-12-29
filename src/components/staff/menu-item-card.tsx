"use client";

import { Badge } from "@astryxdesign/core/Badge";
import { Button } from "@astryxdesign/core/Button";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";

import type { MenuDensity } from "@/components/staff/pos-menu";
import { categoryIcon } from "@/components/icons/app-icon";
import { DishPhoto } from "@/components/staff/dish-photo";
import { StatusPill } from "@/components/staff/status-pill";

/**
 * One product on the POS. The whole card is a single button: each press
 * adds one (items with add-ons open their dialog instead). A badge shows
 * how many are already in the order, and the card flashes briefly when
 * one is added. Sold-out items are disabled and say so.
 */
export function MenuItemCard({
  name,
  detail,
  imageUrl,
  categoryName = null,
  priceLabel,
  available,
  low,
  density,
  qty = 0,
  isHighlighted = false,
  flashKey = 0,
  index,
  onAdd,
}: {
  name: string;
  detail?: string;
  imageUrl: string | null;
  /** Picks the icon shown when there is no photo. */
  categoryName?: string | null;
  priceLabel: string;
  available: boolean;
  low?: boolean;
  density: MenuDensity;
  /** How many of this item are in the current order. */
  qty?: number;
  /** The card Enter adds from the search box. */
  isHighlighted?: boolean;
  /** Changes each time this item is added, to replay the flash. */
  flashKey?: number;
  /** Position in the grid, for arrow-key movement. */
  index: number;
  onAdd: () => void;
}) {
  const label = available
    ? `Add ${name}${qty > 0 ? `, ${qty} in order` : ""}`
    : `${name}, sold out`;
  const photo = imageUrl ?? undefined;
  const classes = [
    density === "compact" ? "pos-item-row" : "pos-item-card",
    available ? null : "pos-unavailable",
  ]
    .filter(Boolean)
    .join(" ");

  const qtyBadge =
    qty > 0 ? (
      <Badge label={`×${qty}`} variant="orange" className="pos-qty-badge" />
    ) : null;
  const flash =
    flashKey > 0 ? (
      <HStack key={flashKey} className="pos-card-flash" aria-hidden="true" />
    ) : null;

  if (density === "compact") {
    return (
      <Button
        label={label}
        isDisabled={!available}
        className={classes}
        width="100%"
        data-catalog-index={index}
        data-highlighted={isHighlighted ? "true" : undefined}
        onClick={onAdd}
      >
        <HStack gap={2} vAlign="center" hAlign="between" width="100%">
          {flash}
          <HStack gap={2} vAlign="center">
            <DishPhoto
              src={photo}
              size="thumb"
              icon={categoryIcon(categoryName)}
            />
            <VStack gap={1} hAlign="start">
              <Text weight="bold">{name}</Text>
              <Text type="supporting">{priceLabel}</Text>
            </VStack>
          </HStack>
          {available ? qtyBadge : <StatusPill status="unavailable" />}
        </HStack>
      </Button>
    );
  }

  return (
    <Button
      label={label}
      isDisabled={!available}
      className={classes}
      width="100%"
      data-catalog-index={index}
      data-selected={qty > 0 ? "true" : undefined}
      data-highlighted={isHighlighted ? "true" : undefined}
      onClick={onAdd}
    >
      <VStack gap={2} width="100%" hAlign="start" className="pos-card-body">
        {flash}
        <HStack width="100%" hAlign="center" className="pos-photo">
          {low && available ? (
            <HStack className="pos-photo-status">
              <StatusPill status="restock" />
            </HStack>
          ) : null}
          <DishPhoto src={photo} icon={categoryIcon(categoryName)} />
          {qtyBadge ? <HStack className="pos-qty">{qtyBadge}</HStack> : null}
        </HStack>
        <Text weight="semibold" maxLines={2} className="pos-item-name">
          {name}
        </Text>
        {detail ? (
          <Text type="supporting" className="pos-detail">
            {detail}
          </Text>
        ) : null}
        <HStack hAlign="start" vAlign="center" className="pos-price-row">
          {available ? (
            <Text weight="bold">{priceLabel}</Text>
          ) : (
            <Text weight="bold" className="pos-sold-out">
              Sold out
            </Text>
          )}
        </HStack>
      </VStack>
    </Button>
  );
}
