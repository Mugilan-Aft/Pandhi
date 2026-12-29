/**
 * Report date ranges. Dates are restaurant business dates, stored and sent
 * as YYYY-MM-DD and shown as DD/MM/YYYY.
 */

/** YYYY-MM-DD, the same shape the Astryx date inputs use. */
export type IsoDate =
  `${number}${number}${number}${number}-${number}${number}-${number}${number}`;
export type ReportRange = { start: IsoDate; end: IsoDate };

export const REPORT_PRESETS = [
  "today",
  "yesterday",
  "last7",
  "thisMonth",
] as const;
export type ReportPreset = (typeof REPORT_PRESETS)[number];

export const reportPresetLabel: Record<ReportPreset, string> = {
  today: "Today",
  yesterday: "Yesterday",
  last7: "Last 7 days",
  thisMonth: "This month",
};

function parse(iso: string): Date {
  const [year, month, day] = iso.split("-").map(Number);
  return new Date(Date.UTC(year ?? 1970, (month ?? 1) - 1, day ?? 1));
}

function iso(date: Date): IsoDate {
  return date.toISOString().slice(0, 10) as IsoDate;
}

function addDays(value: string, days: number): IsoDate {
  const date = parse(value);
  date.setUTCDate(date.getUTCDate() + days);
  return iso(date);
}

/** The range a preset covers, counted from the restaurant's business date. */
export function presetRange(preset: ReportPreset, today: string): ReportRange {
  const day = today as IsoDate;
  switch (preset) {
    case "today":
      return { start: day, end: day };
    case "yesterday": {
      const yesterday = addDays(today, -1);
      return { start: yesterday, end: yesterday };
    }
    case "last7":
      return { start: addDays(today, -6), end: day };
    case "thisMonth":
      return { start: `${today.slice(0, 8)}01` as IsoDate, end: day };
  }
}

/** YYYY-MM-DD as DD/MM/YYYY. */
export function displayDate(value: string): string {
  const [year, month, day] = value.split("-");
  return year && month && day ? `${day}/${month}/${year}` : value;
}

export function displayRange(range: ReportRange): string {
  return range.start === range.end
    ? displayDate(range.start)
    : `${displayDate(range.start)} to ${displayDate(range.end)}`;
}
