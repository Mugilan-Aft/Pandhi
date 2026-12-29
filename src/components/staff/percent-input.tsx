"use client";

import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";

export function PercentInput({
  label,
  value,
  onChange,
  description,
  isOptional,
}: {
  label: string;
  value: string;
  onChange: (value: string) => void;
  description?: string;
  isOptional?: boolean;
}) {
  return (
    <TextInput
      label={label}
      value={value}
      onChange={onChange}
      inputMode="decimal"
      placeholder="0.00"
      description={description}
      isOptional={isOptional}
      startIcon={<Text>%</Text>}
    />
  );
}
