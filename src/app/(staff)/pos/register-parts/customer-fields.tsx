"use client";

import { Button } from "@astryxdesign/core/Button";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useEffect, useState } from "react";

import {
  cleanPhoneInput,
  customerFieldState,
  customerSearchQuery,
} from "@/lib/customers/checkout-customer";
import type { CustomerCard } from "@/lib/customers/schema";
import { searchCustomers } from "@/lib/pos/actions";

/**
 * "Customer name" and "Customer phone" in the checkout popup. Typing
 * searches saved customers (debounced, read-only); picking a match fills
 * both fields. Nothing is created here: a new customer is saved only when
 * the payment completes.
 */
export function CustomerFields({
  name,
  phone,
  selected,
  onNameChange,
  onPhoneChange,
  onSelect,
}: {
  name: string;
  phone: string;
  selected: CustomerCard | null;
  onNameChange: (value: string) => void;
  onPhoneChange: (value: string) => void;
  onSelect: (customer: CustomerCard | null) => void;
}) {
  const [matches, setMatches] = useState<CustomerCard[]>([]);
  const query = selected ? null : customerSearchQuery(name, phone);

  useEffect(() => {
    if (!query) {
      return;
    }
    let cancelled = false;
    const timer = window.setTimeout(() => {
      void searchCustomers(query).then((result) => {
        if (!cancelled) {
          setMatches(result.error ? [] : result.customers);
        }
      });
    }, 300);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [query]);

  const shown = query ? matches : [];
  const state = customerFieldState({
    name,
    phone,
    selected,
    matches: shown.length,
  });

  return (
    <VStack gap={1} className="pos-customer-fields">
      <HStack gap={2} vAlign="start" className="pos-customer-row">
        <TextInput
          label="Customer name"
          value={name}
          autoComplete="off"
          onChange={(value) => {
            onNameChange(value);
            if (selected) {
              onSelect(null);
            }
          }}
        />
        <TextInput
          label="Customer phone"
          type="tel"
          inputMode="numeric"
          value={phone}
          autoComplete="off"
          status={
            state.kind === "invalid" && state.message
              ? { type: "error", message: state.message }
              : undefined
          }
          onChange={(value) => {
            onPhoneChange(cleanPhoneInput(value));
            if (selected) {
              onSelect(null);
            }
          }}
        />
      </HStack>
      {selected ? (
        <HStack gap={2} vAlign="center" hAlign="between" width="100%">
          <Text type="supporting" className="pos-customer-status">
            {state.message}
          </Text>
          <Button
            label="Clear customer"
            variant="ghost"
            size="sm"
            onClick={() => {
              onSelect(null);
              onNameChange("");
              onPhoneChange("");
            }}
          />
        </HStack>
      ) : state.kind !== "invalid" && state.message ? (
        <Text type="supporting" className="pos-customer-status">
          {state.message}
        </Text>
      ) : null}
      {!selected && shown.length > 0 ? (
        <VStack gap={1} aria-label="Customer matches" className="pos-matches">
          {shown.slice(0, 4).map((match) => (
            <Button
              key={match.id}
              label={[
                match.name,
                match.phone ?? "No phone",
                match.tierName ?? "No tier",
              ].join(" · ")}
              variant="secondary"
              size="sm"
              width="100%"
              onClick={() => {
                onSelect(match);
                onNameChange(match.name);
                onPhoneChange(match.phone ?? "");
              }}
            />
          ))}
        </VStack>
      ) : null}
    </VStack>
  );
}
