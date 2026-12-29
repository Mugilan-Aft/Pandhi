"use client";

import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";

export function MoneyInput({
  label,
  value,
  onChange,
  description,
  isOptional,
  placeholder = "0.00",
}: {
  label: string;
  value: string;
  onChange: (value: string) => void;
  description?: string;
  isOptional?: boolean;
  placeholder?: string;
}) {
  return (
    <TextInput
      label={label}
      value={value}
      onChange={onChange}
      inputMode="decimal"
      placeholder={placeholder}
      description={description}
      isOptional={isOptional}
      startIcon={<Text>₹</Text>}
    />
  );
}
