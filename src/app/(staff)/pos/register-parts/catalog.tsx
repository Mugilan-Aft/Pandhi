"use client";

import type { KeyboardEvent } from "react";

import { Badge } from "@astryxdesign/core/Badge";
import { Button } from "@astryxdesign/core/Button";
import { Grid } from "@astryxdesign/core/Grid";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";

import { AppIcon } from "@/components/icons/app-icon";
import { moveInGrid } from "@/lib/pos/catalog-nav";
import type {
  RegisterCategory,
  RegisterItem,
} from "@/app/(staff)/pos/register";
import { MenuItemCard } from "@/components/staff/menu-item-card";
import type { MenuDensity } from "@/components/staff/pos-menu";
import { StaffSearch } from "@/components/staff/staff-search";
import { dietLabel } from "@/lib/menu/diet";

/**
 * The left side of the register: category chips with the product search on
 * the same row, then the dish grid. Prices come in already formatted from
 * server paise; this component never computes money.
 */
export function RegisterCatalog({
  categories,
  items,
  visible,
  categoryId,
  density,
  columns,
  onCategory,
  onToggleDensity,
  priceLabel,
  onAdd,
  quantities,
  highlightedId,
  flash,
  onLeaveGrid,
}: {
  categories: RegisterCategory[];
  items: RegisterItem[];
  visible: RegisterItem[];
  /** "" means every product. */
  categoryId: string;
  density: MenuDensity;
  columns: number;
  onCategory: (categoryId: string) => void;
  /** Null when there is no menu context to switch density with. */
  onToggleDensity: (() => void) | null;
  priceLabel: (item: RegisterItem) => string;
  onAdd: (item: RegisterItem) => void;
  /** Quantity of each item already in the order, by item id. */
  quantities: ReadonlyMap<string, number>;
  /** The card Enter adds from the search box. */
  highlightedId: string | null;
  /** The item just added, to flash its card. */
  flash: { itemId: string; nonce: number } | null;
  /** Esc inside the grid: back to an empty search box. */
  onLeaveGrid: () => void;
}) {
  /** Arrow keys move focus card to card; Enter or Space adds it. */
  function onGridKeyDown(event: KeyboardEvent<HTMLElement>) {
    const card = (event.target as HTMLElement).closest<HTMLElement>(
      "[data-catalog-index]",
    );
    if (!card) {
      return;
    }
    if (event.key === "Escape") {
      event.preventDefault();
      onLeaveGrid();
      return;
    }
    const cards = Array.from(
      event.currentTarget.querySelectorAll<HTMLElement>("[data-catalog-index]"),
    );
    const grid = event.currentTarget.querySelector<HTMLElement>(".pos-grid");
    const columns = grid
      ? getComputedStyle(grid).gridTemplateColumns.split(" ").filter(Boolean)
          .length
      : 1;
    const next = moveInGrid(
      cards.length,
      columns,
      Number(card.dataset.catalogIndex),
      event.key,
    );
    if (next === null) {
      return;
    }
    event.preventDefault();
    cards[next]?.focus();
  }

  return (
    <VStack gap={2} width="100%" className="pos-catalog">
      <Heading level={2} className="pos-page-title">
        Menu
      </Heading>
      <HStack
        gap={2}
        vAlign="center"
        hAlign="between"
        width="100%"
        className="pos-categories"
      >
        <HStack gap={2} vAlign="center" wrap="wrap" className="pos-chip-row">
          <Button
            label="All products"
            variant="secondary"
            size="sm"
            className={
              categoryId === "" ? "pos-chip pos-chip-selected" : "pos-chip"
            }
            endContent={
              <Badge
                label={String(items.length)}
                variant="neutral"
                className="pos-chip-count"
              />
            }
            onClick={() => onCategory("")}
          >
            All products
          </Button>
          {categories.map((category) => {
            const count = items.filter(
              (item) => item.categoryId === category.id,
            ).length;
            const low = items.some(
              (item) => item.categoryId === category.id && item.low,
            );
            const selected = category.id === categoryId;
            return (
              <Button
                key={category.id}
                label={
                  low ? `${category.name}, need to re-stock` : category.name
                }
                variant="secondary"
                size="sm"
                className={selected ? "pos-chip pos-chip-selected" : "pos-chip"}
                endContent={
                  <Badge
                    label={String(count)}
                    variant="neutral"
                    className="pos-chip-count"
                  />
                }
                onClick={() => onCategory(category.id)}
              >
                {category.name}
              </Button>
            );
          })}
        </HStack>
        <HStack gap={2} vAlign="center" className="pos-search">
          <StaffSearch destinations={[]} placeholder="Search products" />
          {onToggleDensity ? (
            <Button
              label={
                density === "photo" ? "Use compact items" : "Use photo cards"
              }
              tooltip={
                density === "photo" ? "Use compact items" : "Use photo cards"
              }
              className="pos-icon"
              icon={<AppIcon name="columns" />}
              isIconOnly
              variant="secondary"
              size="sm"
              onClick={onToggleDensity}
            />
          ) : null}
        </HStack>
      </HStack>
      <Text type="supporting" className="pos-search-hint">
        Type to search · Enter adds · arrows to browse
      </Text>
      {visible.length === 0 ? (
        <Text>No matching items.</Text>
      ) : (
        <VStack gap={3} className="pos-grid-scroll" onKeyDown={onGridKeyDown}>
          <Grid
            className="pos-grid"
            columns={density === "photo" ? columns : 1}
            gap={3}
          >
            {visible.map((item, index) => (
              <MenuItemCard
                key={item.id}
                index={index}
                qty={quantities.get(item.id) ?? 0}
                isHighlighted={item.id === highlightedId}
                flashKey={flash?.itemId === item.id ? flash.nonce : 0}
                name={item.name}
                detail={dietLabel(item.diet)}
                imageUrl={item.imageUrl}
                categoryName={
                  categories.find((category) => category.id === item.categoryId)
                    ?.name ?? null
                }
                low={item.low}
                priceLabel={priceLabel(item)}
                available={item.available && item.variants.length > 0}
                density={density}
                onAdd={() => onAdd(item)}
              />
            ))}
          </Grid>
        </VStack>
      )}
    </VStack>
  );
}
