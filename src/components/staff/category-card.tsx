"use client";

import { Badge } from "@astryxdesign/core/Badge";
import { Button } from "@astryxdesign/core/Button";
import { VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";

import { StatusPill } from "@/components/staff/status-pill";

export function CategoryCard({
  name,
  count,
  tone,
  isSelected,
  needsRestock,
  onSelect,
}: {
  name: string;
  count: number;
  tone: 0 | 1 | 2;
  isSelected: boolean;
  needsRestock: boolean;
  onSelect: () => void;
}) {
  const status = needsRestock ? "Need to re-stock" : "Available";
  const onFill = isSelected && tone === 0;
  return (
    <Button
      label={`${name}, ${count} items, ${status}`}
      variant={onFill ? "primary" : "secondary"}
      className="pos-category"
      data-tone={isSelected ? String(tone) : undefined}
      onClick={onSelect}
    >
      <VStack gap={2} hAlign="start" width="100%">
        {needsRestock ? (
          <StatusPill status="restock" />
        ) : (
          <Badge
            label="Available"
            variant={isSelected ? "neutral" : "success"}
          />
        )}
        <Text weight="bold" className={onFill ? "pos-on-fill" : undefined}>
          {name}
        </Text>
        <Text
          type={onFill ? undefined : "supporting"}
          className={onFill ? "pos-on-fill" : undefined}
        >
          {count} {count === 1 ? "item" : "items"}
        </Text>
      </VStack>
    </Button>
  );
}
