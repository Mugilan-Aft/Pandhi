"use client";

import { Button } from "@astryxdesign/core/Button";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";

import type { TableStatus } from "@/app/(staff)/floor-map";
import { StatusPill, statusText } from "@/components/staff/status-pill";

export function TableTile({
  name,
  floorName,
  seats,
  status,
  reservationLabel,
  isSelected = false,
  onSelect,
}: {
  name: string;
  floorName?: string | null;
  seats?: number;
  status: TableStatus;
  reservationLabel?: string | null;
  isSelected?: boolean;
  onSelect: () => void;
}) {
  const accessibleStatus =
    status === "reserved" && reservationLabel
      ? reservationLabel
      : statusText(status);

  return (
    <Button
      label={`${name}, ${accessibleStatus}`}
      variant="secondary"
      className="pos-category pos-tile"
      data-tone={isSelected ? "0" : undefined}
      data-status={status}
      onClick={onSelect}
    >
      <VStack gap={2} hAlign="center" width="100%">
        <HStack hAlign="center" vAlign="center" className="pos-table-shape">
          <Text weight="bold" className="pos-tile-name">
            {name}
          </Text>
        </HStack>
        <StatusPill status={status} isOnFill={isSelected} />
        {floorName || seats ? (
          <Text
            type="supporting"
            className={isSelected ? "pos-on-fill" : undefined}
          >
            {[floorName, seats ? `${seats} seats` : null]
              .filter(Boolean)
              .join(" · ")}
          </Text>
        ) : null}
        {status === "reserved" && reservationLabel ? (
          <Text
            type="supporting"
            className={isSelected ? "pos-on-fill" : undefined}
          >
            {reservationLabel}
          </Text>
        ) : null}
      </VStack>
    </Button>
  );
}
