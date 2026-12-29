"use client";

import type { ISODateString } from "@astryxdesign/core/Calendar";
import { DateInput } from "@astryxdesign/core/DateInput";
import { InternationalizationProvider } from "@astryxdesign/core/i18n";

import { displayDate } from "@/lib/reports/date-range";

function isoDate(value: string | undefined): ISODateString | undefined {
  return value && /^\d{4}-\d{2}-\d{2}$/.test(value)
    ? (value as ISODateString)
    : undefined;
}

/**
 * A date picker that shows and takes dates as DD/MM/YYYY. The value stays
 * YYYY-MM-DD ("" for none), as the database stores it.
 */
export function DateField({
  label,
  value,
  onChange,
  description,
  isOptional,
  isRequired,
  min,
  max,
}: {
  label: string;
  value: string;
  onChange: (value: string) => void;
  description?: string;
  isOptional?: boolean;
  isRequired?: boolean;
  min?: string;
  max?: string;
}) {
  return (
    <InternationalizationProvider locale="en-IN">
      <DateInput
        label={label}
        value={isoDate(value)}
        onChange={(next) => onChange(next ?? "")}
        format={(iso) => displayDate(iso)}
        placeholder="DD/MM/YYYY"
        description={description}
        isOptional={isOptional}
        isRequired={isRequired}
        hasClear={isOptional}
        min={isoDate(min)}
        max={isoDate(max)}
        weekStartsOn="mon"
      />
    </InternationalizationProvider>
  );
}
