"use client";

import { VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";

import type { KotSlip } from "@/lib/kitchen/actions";
import { variantLabel } from "@/lib/menu/variant-label";
import { billTokenNo } from "@/lib/pos/receipt-format";
import { kotPlace } from "@/lib/pos/receipt-slip";

import "./receipt.css";

export function PrintKot({
  slip,
  isPrinting,
}: {
  slip: KotSlip;
  isPrinting: boolean;
}) {
  return (
    <article
      className={isPrinting ? "pos-print kot" : "kot"}
      aria-label={`KOT ${slip.kotNo}, ${slip.stationName}`}
    >
      <header className="receipt-head">
        <h2 className="receipt-name">{slip.restaurantName}</h2>
        <p>
          KOT {slip.kotNo}, {slip.stationName}
        </p>
      </header>
      <VStack gap={1}>
        <Text>Order: {slip.billNo}</Text>
        <Text>{kotPlace(slip)}</Text>
        {slip.tableName ? null : (
          <Text weight="bold" size="lg">
            TOKEN {billTokenNo(slip.billNo)}
          </Text>
        )}
        {slip.lines.map((line, index) => (
          <Text key={`${line.itemName}-${index}`}>
            {line.qty}x {line.itemName}
            {variantLabel(line.variantName)
              ? `, ${variantLabel(line.variantName)}`
              : ""}
            {line.note ? `, ${line.note}` : ""}
          </Text>
        ))}
        {slip.note ? <Text>Note {slip.note}</Text> : null}
      </VStack>
    </article>
  );
}
