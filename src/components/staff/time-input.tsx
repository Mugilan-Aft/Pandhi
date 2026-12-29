"use client";

import { TextInput } from "@astryxdesign/core/TextInput";

export function TimeInput({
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
      placeholder="HH:MM"
      description={description}
      isOptional={isOptional}
    />
  );
}
