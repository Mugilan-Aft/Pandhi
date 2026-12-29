"use client";

import { type ReactNode, useEffect, useRef, useState } from "react";

import { Button } from "@astryxdesign/core/Button";
import { DropdownMenu } from "@astryxdesign/core/DropdownMenu";
import { Icon } from "@astryxdesign/core/Icon";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { Token } from "@astryxdesign/core/Token";

import { AppIcon } from "@/components/icons/app-icon";
import type {
  CartLine,
  Quote,
  QuoteLine,
  SavedBill,
} from "@/app/(staff)/pos/register-parts/types";
import { formatRupees } from "@/lib/money/format";
import { variantLabel } from "@/lib/menu/variant-label";
import { DishPhoto } from "@/components/staff/dish-photo";
import { parseLineQty } from "@/lib/pos/line-qty";

/** The register's right column: the current order and its two actions. */
export function OrderPanel({
  billTitle,
  lines,
  quotedItems,
  savedBill,
  quote,
  quoteLoading,
  canPay,
  onReset,
  onGuest,
  onFloorMap,
  onUnpaid,
  onHide,
  onDecrease,
  onIncrease,
  onSetQty,
  onRemove,
  onContinue,
}: {
  /** Open-order tabs shown above the cart. */
  billTitle: string;
  lines: CartLine[];
  /** Server-priced item lines, index-aligned with `lines`. */
  quotedItems: QuoteLine[];
  /** A saved bill shown read-only while the cart is empty. */
  savedBill: SavedBill | null;
  quote: Quote | null;
  quoteLoading: boolean;
  canPay: boolean;
  onReset: () => void;
  onGuest: () => void;
  onFloorMap: () => void;
  onUnpaid: () => void;
  onHide: () => void;
  onDecrease: (key: string) => void;
  onIncrease: (key: string) => void;
  onSetQty: (key: string, qty: number) => void;
  onRemove: (key: string) => void;
  onContinue: () => void;
}) {
  const showingSaved = lines.length === 0 && savedBill !== null;
  const cartCount = showingSaved ? savedBill.lines.length : lines.length;

  return (
    <VStack gap={2} className="pos-bill">
      <HStack
        gap={2}
        vAlign="center"
        hAlign="between"
        className="pos-bill-head"
      >
        <HStack gap={2} vAlign="center" className="pos-bill-heading">
          <Heading level={2} className="pos-bill-title">
            Current order
          </Heading>
          <Text type="supporting" maxLines={1} className="pos-bill-number">
            {billTitle}
          </Text>
        </HStack>
        <HStack gap={1} vAlign="center">
          <Button
            label="Reset order"
            tooltip="Reset order"
            isIconOnly
            variant="secondary"
            size="sm"
            icon={<AppIcon name="delete" />}
            isDisabled={showingSaved || lines.length === 0}
            onClick={onReset}
          />
          <DropdownMenu
            alignment="end"
            button={{
              label: "More bill actions",
              tooltip: "More bill actions",
              variant: "secondary",
              size: "sm",
              isIconOnly: true,
              icon: <Icon icon="moreHorizontal" />,
            }}
            items={[
              { label: "Edit guest", onClick: onGuest },
              { label: "Floor map", onClick: onFloorMap },
              { label: "Unpaid bills", onClick: onUnpaid },
              { label: "Hide bill", onClick: onHide },
            ]}
          />
        </HStack>
      </HStack>
      <VStack gap={1.5} className="pos-bill-body">
        <VStack gap={1} className="pos-order-list">
          {showingSaved ? (
            savedBill.lines.length === 0 ? (
              <Text>No items yet.</Text>
            ) : (
              savedBill.lines.map((line) => (
                <HStack
                  key={line.key}
                  gap={2}
                  vAlign="center"
                  width="100%"
                  className="pos-order-line"
                >
                  <DishPhoto src={line.imageUrl} size="thumb" />
                  <VStack gap={0.5} hAlign="start" className="pos-line-main">
                    <Text
                      weight="semibold"
                      maxLines={1}
                      className="pos-line-name"
                    >
                      {line.itemName}
                    </Text>
                    <HStack gap={1} vAlign="center" wrap="wrap">
                      {variantLabel(line.variantName) ? (
                        <Token
                          size="sm"
                          label={variantLabel(line.variantName)}
                        />
                      ) : null}
                      {line.note ? <Token size="sm" label={line.note} /> : null}
                      <Text type="supporting">× {line.qty}</Text>
                    </HStack>
                  </VStack>
                  <Text
                    weight="semibold"
                    hasTabularNumbers
                    className="pos-line-price"
                  >
                    {formatRupees(line.preTaxPaise)}
                  </Text>
                </HStack>
              ))
            )
          ) : lines.length === 0 ? (
            <Text>No items yet.</Text>
          ) : (
            lines.map((line, index) => {
              const priced = quotedItems[index];
              const variantName = variantLabel(
                priced?.variant_name || line.variantName,
              );
              return (
                <HStack
                  key={line.key}
                  gap={2}
                  vAlign="center"
                  width="100%"
                  className="pos-order-line"
                >
                  <DishPhoto src={line.imageUrl} size="thumb" />
                  <VStack gap={0.5} hAlign="start" className="pos-line-main">
                    <Text
                      weight="semibold"
                      maxLines={1}
                      className="pos-line-name"
                    >
                      {priced?.item_name || line.itemName}
                    </Text>
                    <HStack gap={1} vAlign="center" wrap="wrap">
                      {variantName ? (
                        <Token size="sm" label={variantName} />
                      ) : null}
                      {line.note ? <Token size="sm" label={line.note} /> : null}
                      <LineQty
                        label={line.label}
                        qty={line.qty}
                        onDecrease={() => onDecrease(line.key)}
                        onIncrease={() => onIncrease(line.key)}
                        onSetQty={(qty) => onSetQty(line.key, qty)}
                      />
                    </HStack>
                  </VStack>
                  {priced?.pre_tax_paise !== undefined ? (
                    <Text
                      weight="semibold"
                      hasTabularNumbers
                      className="pos-line-price"
                    >
                      {formatRupees(priced.pre_tax_paise)}
                    </Text>
                  ) : null}
                  <Button
                    label={`Remove ${line.label}`}
                    tooltip={`Remove ${line.label}`}
                    isIconOnly
                    size="sm"
                    variant="secondary"
                    className="pos-remove"
                    icon={<AppIcon name="delete" />}
                    onClick={() => onRemove(line.key)}
                  />
                </HStack>
              );
            })
          )}
        </VStack>
        {cartCount > 0 ? (
          <Text type="supporting" className="pos-count">
            {cartCount} {cartCount === 1 ? "item" : "items"}
          </Text>
        ) : null}
      </VStack>
      <VStack gap={1} className="pos-bill-foot">
        {lines.length === 0 && !showingSaved ? (
          <Text type="supporting">Add an item to see the total.</Text>
        ) : lines.length > 0 && !showingSaved ? (
          quote && !quoteLoading ? (
            <VStack gap={1} className="pos-summary">
              <HStack hAlign="between" width="100%" className="pos-row">
                <Text>Subtotal</Text>
                <Text hasTabularNumbers>
                  {formatRupees(quote.subtotal_paise)}
                </Text>
              </HStack>
              {quote.discount_paise > 0 ? (
                <HStack hAlign="between" width="100%" className="pos-row">
                  <Text>Discount</Text>
                  <Text hasTabularNumbers>
                    −{formatRupees(quote.discount_paise)}
                  </Text>
                </HStack>
              ) : null}
              {quote.tax_breakup.cgst_paise !== 0 ? (
                <HStack hAlign="between" width="100%" className="pos-row">
                  <Text>CGST</Text>
                  <Text hasTabularNumbers>
                    {formatRupees(quote.tax_breakup.cgst_paise)}
                  </Text>
                </HStack>
              ) : null}
              {quote.tax_breakup.sgst_paise !== 0 ? (
                <HStack hAlign="between" width="100%" className="pos-row">
                  <Text>SGST</Text>
                  <Text hasTabularNumbers>
                    {formatRupees(quote.tax_breakup.sgst_paise)}
                  </Text>
                </HStack>
              ) : null}
              {quote.tax_breakup.igst_paise !== 0 ? (
                <HStack hAlign="between" width="100%" className="pos-row">
                  <Text>IGST</Text>
                  <Text hasTabularNumbers>
                    {formatRupees(quote.tax_breakup.igst_paise)}
                  </Text>
                </HStack>
              ) : null}
              <HStack
                hAlign="between"
                vAlign="center"
                width="100%"
                className="pos-row pos-total"
              >
                <Text weight="bold">Payable amount</Text>
                <Text
                  weight="bold"
                  className="pos-total-amount"
                  hasTabularNumbers
                >
                  {formatRupees(quote.total_paise)}
                </Text>
              </HStack>
            </VStack>
          ) : (
            <Text type="supporting">
              {quoteLoading
                ? "Updating order total..."
                : "The total is not available."}
            </Text>
          )
        ) : showingSaved ? (
          <HStack
            hAlign="between"
            vAlign="center"
            width="100%"
            className="pos-row pos-total"
          >
            <Text weight="bold">Payable amount</Text>
            <Text weight="bold" className="pos-total-amount" hasTabularNumbers>
              {formatRupees(savedBill.totalPaise)}
            </Text>
          </HStack>
        ) : null}
        <HStack gap={2} width="100%" className="pos-actions">
          <Button
            label="Continue (Enter)"
            size="lg"
            className="pos-continue"
            icon={<Icon icon="chevronRight" size="sm" />}
            isDisabled={!canPay}
            onClick={onContinue}
          />
        </HStack>
      </VStack>
    </VStack>
  );
}

/** Minus, a typed quantity, and plus. Typing sets the count; the buttons still step it. */
function LineQty({
  label,
  qty,
  onDecrease,
  onIncrease,
  onSetQty,
}: {
  label: string;
  qty: number;
  onDecrease: () => void;
  onIncrease: () => void;
  onSetQty: (qty: number) => void;
}) {
  const [text, setText] = useState(String(qty));
  const editing = useRef(false);

  useEffect(() => {
    if (!editing.current) {
      setText(String(qty));
    }
  }, [qty]);

  function apply(raw: string) {
    const next = parseLineQty(raw);
    if (next === null) {
      setText(String(qty));
      return;
    }
    setText(String(next));
    if (next !== qty) {
      onSetQty(next);
    }
  }

  return (
    <HStack gap={1} vAlign="center" className="pos-stepper">
      <Button
        label={`Decrease ${label}`}
        tooltip={`Decrease ${label}`}
        isIconOnly
        variant="secondary"
        size="sm"
        className="pos-icon"
        icon={<AppIcon name="remove" />}
        onClick={onDecrease}
      />
      <TextInput
        label={`Quantity for ${label}`}
        isLabelHidden
        size="sm"
        inputMode="numeric"
        enterKeyHint="done"
        value={text}
        width="4rem"
        containerClassName="pos-qty-field"
        controlClassName="pos-qty-input"
        onFocus={() => {
          editing.current = true;
        }}
        onBlur={() => {
          editing.current = false;
          apply(text);
        }}
        onChange={(value) => {
          const digits = value.replace(/\D/g, "").slice(0, 3);
          setText(digits);
          const next = parseLineQty(digits);
          if (next !== null && next !== qty) {
            onSetQty(next);
          }
        }}
      />
      <Button
        label={`Increase ${label}`}
        tooltip={`Increase ${label}`}
        isIconOnly
        variant="secondary"
        size="sm"
        className="pos-icon"
        icon={<AppIcon name="add" />}
        onClick={onIncrease}
      />
    </HStack>
  );
}
